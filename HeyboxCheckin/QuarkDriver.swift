import Foundation
import CryptoKit

/// 夸克网盘：扫码登录 + 每日签到领空间。
///
/// 照上游 `huututu939/heybox-checkin` 的 `quark/QuarkAuth.kt` + `QuarkClient.kt` 移植：
/// 扫码走夸克账号中心（CAS），扫完换一张 `service_ticket`；签到时用这张票据 + uid + 昵称
/// **本地现算**一组 wg 三元组（见 `QuarkCrypto`），不抓包、不存网页 Cookie。
///
/// 票据过期先尝试用 UOP 通道换新票，换不到才让用户重扫。
struct QuarkDriver: PlatformDriver {

    static let platform: PlatformKind = .quark

    // MARK: - 常量

    static let uopBase = "https://uop.quark.cn/cas"
    static let accessURL = "https://access-open.quark.cn/wsg_access"
    static let clientId = "533"
    static let clientVersion = "7.6.0.1089"
    static let driveHost = "https://drive-m.quark.cn"
    static let growthInfoPath = "/1/clouddrive/capacity/growth/info"
    static let growthSignPath = "/1/clouddrive/capacity/growth/sign"

    static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36"
    static let mobileUA = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"

    // MARK: - 账号里存的字段

    static let keyTicket = "service_ticket"
    static let keyUid = "uid"
    static let keyNickname = "nickname"
    static let keyUtdid = "utdid"

    /// 31001：凭据解不开，等于没登录。
    static let codeGuest = 31001
    /// 31006：能解开，但这个 uid 网盘不认。
    static let codeUidUnknown = 31006
    /// 44210：今天已经签过了（夸克用 HTTP 400 回这个码）。
    static let codeAlreadySigned = 44210

    enum QuarkError: LocalizedError, Equatable {
        case message(String)
        case expired
        case rateLimited(String)
        case server(String)

        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            case .expired: return "登录已过期，请重新登录"
            case .rateLimited(let text): return text
            case .server(let text): return text
            }
        }
    }

    // MARK: - 数据结构

    struct Info {
        let signedToday: Bool
        let dailyRewardBytes: Int64
        let totalCapacityBytes: Int64
        let usedBytes: Int64
        let signDays: Int
        let signTarget: Int
    }

    struct Credentials {
        let ticket: String
        let uid: String
        let nickname: String
        let utdid: String
    }

    /// 设备 id：每台机器一个，签到时不用变。
    static func newUtdId() -> String {
        "axT79" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(19))
    }

    static func credentials(from cookies: [String: String]) -> Credentials? {
        let ticket = cookies[keyTicket] ?? ""
        let uid = cookies[keyUid] ?? ""
        guard !ticket.isEmpty, !uid.isEmpty else { return nil }
        let utdid: String
        if let stored = cookies[keyUtdid], !stored.isEmpty {
            utdid = stored
        } else {
            utdid = newUtdId()
        }
        return Credentials(ticket: ticket, uid: uid, nickname: cookies[keyNickname] ?? "", utdid: utdid)
    }

    static func cookieBag(_ creds: Credentials) -> [String: String] {
        [
            keyTicket: creds.ticket,
            keyUid: creds.uid,
            keyNickname: creds.nickname,
            keyUtdid: creds.utdid,
        ]
    }

    // MARK: - 扫码登录

    func generateQR() async throws -> (url: String, key: String) {
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.get(
                "\(Self.uopBase)/ajax/getTokenForQrcodeLogin?client_id=\(Self.clientId)",
                headers: ["user-agent": Self.desktopUA]
            )
        } catch {
            throw QuarkError.message("连不上夸克：\(error.localizedDescription)")
        }
        let json = response.json
        let data = json?["data"] as? [String: Any]
        let members = data?["members"] as? [String: Any]
        guard let token = members.flatMap({ JsonText.string($0, "token") }), !token.isEmpty else {
            let message = json.flatMap { JsonText.string($0, "message") } ?? ""
            throw QuarkError.message(message.isEmpty ? "夸克没有返回二维码" : message)
        }
        // CAS 要认这一步下发的 Cookie，轮询要带上
        let jar = response.cookies.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
        let tid = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16))
        var parts: [String] = ["uc_param_str="]
        parts.append("token=\(PlatformHTTP.formEncode(token))")
        parts.append("tid=\(tid)")
        parts.append("client_id=\(Self.clientId)")
        parts.append("uc_biz_str=" + PlatformHTTP.formEncode("S:custom|OPT:SAREA@0|OPT:IMMERSIVE@1|OPT:BACK_BTN_STYLE@0"))
        parts.append("platform=win")
        let qr = "https://su.quark.cn/8_iWD15?" + parts.joined(separator: "&")
        let key = "{\"token\":\"\(token)\",\"jar\":\"\(jar)\"}"
        LogStore.info("quark", "二维码已生成")
        return (qr, key)
    }

    func pollQR(key: String) async throws -> QrPoll {
        guard let raw = key.data(using: .utf8),
              let state = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any],
              let token = JsonText.string(state, "token"), !token.isEmpty else {
            return .failed("二维码已失效，重新生成一个")
        }
        let jar = JsonText.string(state, "jar") ?? ""
        var cookies: [String: String] = [:]
        for part in jar.split(separator: ";") {
            let item = part.trimmingCharacters(in: .whitespaces)
            guard let index = item.firstIndex(of: "=") else { continue }
            cookies[String(item[item.startIndex..<index])] = String(item[item.index(after: index)...])
        }

        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.get(
                "\(Self.uopBase)/ajax/getServiceTicketByQrcodeToken?token=\(PlatformHTTP.formEncode(token))&client_id=\(Self.clientId)",
                cookies: cookies,
                headers: ["user-agent": Self.desktopUA]
            )
        } catch {
            throw QuarkError.message("网络异常：\(error.localizedDescription)")
        }
        guard let json = response.json else { return .failed("夸克的响应看不懂") }
        let status = Int(JsonText.int(json, "status") ?? 0)
        switch status {
        case 50004001:
            return .waiting
        case 50004002:
            return .expired
        case 2000000:
            let members = ((json["data"] as? [String: Any])?["members"]) as? [String: Any] ?? [:]
            guard let ticket = JsonText.string(members, "service_ticket"), !ticket.isEmpty else {
                return .failed("夸克没有返回登录票据")
            }
            let utdid = Self.newUtdId()
            let info: AccountInfo
            do {
                info = try await Self.basicInfo(ticket: ticket, utdid: utdid)
            } catch {
                return .failed("没能读到账号信息：\(error.localizedDescription)")
            }
            let creds = Credentials(ticket: info.ticket, uid: info.uid, nickname: info.nickname, utdid: utdid)
            LogStore.info("quark", "扫码登录成功 uid=\(LogStore.maskId(info.uid))")
            return .success(cookies: Self.cookieBag(creds),
                            accountId: info.uid,
                            displayName: info.nickname.isEmpty ? nil : info.nickname)
        default:
            let message = JsonText.string(json, "message") ?? "扫码失败（\(status)）"
            return .failed(message)
        }
    }

    struct AccountInfo {
        let uid: String
        let nickname: String
        /// 服务端可能顺手给一张新票据（sta 开头），有就用它续命。
        let ticket: String
    }

    /// 用 UOP 通道问账号信息，顺手拿一张续期票据。
    static func basicInfo(ticket: String, utdid: String) async throws -> AccountInfo {
        let json = try await uopCall(
            method: "cas.getUserBasicInfoByServiceTicket",
            params: ["service_ticket": ticket],
            utdid: utdid
        )
        guard let body = json["data"] as? [String: Any] else {
            throw QuarkError.message("夸克没有返回账号信息")
        }
        let uid = JsonText.string(body, "uid") ?? JsonText.string(body, "uid_string") ?? ""
        guard !uid.isEmpty else { throw QuarkError.message("夸克没有返回账号 uid") }
        let nickname = JsonText.string(body, "nickname") ?? ""
        let renewed = [JsonText.string(body, "service_ticket"),
                       JsonText.string(body, "st"),
                       JsonText.string(body, "ticket"),
                       JsonText.string(body, "new_service_ticket")]
            .compactMap { $0 }
            .first { $0.hasPrefix("sta") && $0 != ticket }
        return AccountInfo(uid: uid, nickname: nickname, ticket: renewed ?? ticket)
    }

    /// UOP 通道：body 是信封加密后的 query，响应体以 `Nx` 开头。
    private static func uopCall(method: String, params: [String: String], utdid: String) async throws -> [String: Any] {
        var base: [String: String] = [
            "client_id": clientId,
            "client_info": clientInfo(utdid),
            "method": method,
            "request_id": UUID().uuidString,
            "v": "1.2",
        ]
        for (key, value) in params { base[key] = value }

        // 发出去的 query 按插入顺序，签名按字典序——两边不能混
        let ordered = base.keys + ["sign"]
        var signed = base
        signed["sign"] = QuarkCrypto.uopSign(base)
        let query = ordered.map { "\($0)=\(PlatformHTTP.formEncode(signed[$0] ?? ""))" }.joined(separator: "&")
        guard let body = QuarkCrypto.encrypt(query) else {
            throw QuarkError.message("夸克凭据生成失败")
        }
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postText(
                accessURL,
                body: body,
                headers: ["content-type": "text/plain", "user-agent": desktopUA]
            )
        } catch {
            throw QuarkError.message("连不上夸克：\(error.localizedDescription)")
        }
        guard let plain = QuarkCrypto.decryptAny(response.body) else {
            throw QuarkError.message("夸克的通道响应解不开")
        }
        guard let data = plain.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw QuarkError.message("夸克的通道响应看不懂")
        }
        return json
    }

    private static func clientInfo(_ utdid: String) -> String {
        let pairs: [(String, String)] = [
            ("app_name", "ucpro"), ("bssid", ""), ("client_identity", clientId), ("idfa", ""),
            ("imei", ""), ("imsi", ""), ("ip", ""), ("mac", ""), ("machine", ""), ("net_id", ""),
            ("net_type", ""), ("os", "Windows"), ("port", ""), ("sn", ""), ("ssid", ""),
            ("udid", ""), ("utdid", utdid), ("version", clientVersion),
        ]
        return pairs.map { "\($0.0):\($0.1)" }.joined(separator: "`")
    }

    // MARK: - 签到接口

    static func driveURL(_ path: String, creds: Credentials) throws -> String {
        let vcode = String(Int64(Date().timeIntervalSince1970 * 1000))
        guard let wg = QuarkCrypto.mint(ticket: creds.ticket, uid: creds.uid,
                                        nickname: creds.nickname, vcode: vcode) else {
            throw QuarkError.message("夸克凭据生成失败")
        }
        return "\(driveHost)\(path)?pr=ucpro&fr=android"
            + "&kps=\(PlatformHTTP.formEncode(wg.kps))"
            + "&sign=\(PlatformHTTP.formEncode(wg.sign))"
            + "&vcode=\(wg.vcode)"
    }

    static func driveHeaders() -> [String: String] {
        ["user-agent": mobileUA, "accept": "application/json, text/plain, */*"]
    }

    /// 查签到状态与容量。`data` 为空视为凭据失效（网页 Cookie 那条路就是这样假成功的）。
    static func fetchInfo(_ creds: Credentials) async throws -> Info {
        let url = try driveURL(growthInfoPath, creds: creds)
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.get(url, headers: driveHeaders())
        } catch {
            throw QuarkError.message("连不上夸克：\(error.localizedDescription)")
        }
        if response.status == 401 || response.status == 403 { throw QuarkError.expired }
        guard let json = response.json else {
            throw failureFor(status: response.status, code: nil, message: "夸克的响应看不懂")
        }
        let code = Int(JsonText.int(json, "code") ?? -1)
        if code != 0 {
            throw failureFor(status: response.status, code: code, message: JsonText.string(json, "message") ?? "")
        }
        if response.status == 429 || response.status >= 500 {
            throw failureFor(status: response.status, code: code, message: JsonText.string(json, "message") ?? "")
        }
        guard let data = json["data"] as? [String: Any] else { throw QuarkError.expired }
        let capSign = data["cap_sign"] as? [String: Any] ?? [:]
        let growth = data["cap_growth"] as? [String: Any] ?? [:]
        return Info(
            signedToday: (JsonText.int(capSign, "sign_daily") ?? 0) == 1,
            dailyRewardBytes: JsonText.int(capSign, "sign_daily_reward") ?? 0,
            totalCapacityBytes: JsonText.int(data, "total_capacity") ?? 0,
            usedBytes: JsonText.int(data, "use_capacity") ?? 0,
            signDays: Int(JsonText.int(growth, "cur_total_sign_day") ?? 0),
            signTarget: Int(JsonText.int(capSign, "sign_target") ?? 0)
        )
    }

    /// 签到。`alreadySigned` 表示服务端说今天已经签过了。
    static func sign(_ creds: Credentials) async throws -> (rewardBytes: Int64, alreadySigned: Bool) {
        let url = try driveURL(growthSignPath, creds: creds)
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postJSON(url, body: "{\"sign_cyclic\":true}", headers: driveHeaders())
        } catch {
            throw QuarkError.message("连不上夸克：\(error.localizedDescription)")
        }
        // 「今天已经签过」夸克回的是 HTTP 400 + code 44210，所以 4xx 也要按业务码判
        if response.status == 401 || response.status == 403 { throw QuarkError.expired }
        if let json = response.json {
            let code = Int(JsonText.int(json, "code") ?? -1)
            if code == Self.codeAlreadySigned { return (0, true) }
            if code != 0 {
                throw failureFor(status: response.status, code: code, message: JsonText.string(json, "message") ?? "")
            }
            if response.status == 429 || response.status >= 500 {
                throw failureFor(status: response.status, code: code, message: JsonText.string(json, "message") ?? "")
            }
            let data = json["data"] as? [String: Any] ?? [:]
            return (JsonText.int(data, "sign_daily_reward") ?? 0, false)
        }
        throw failureFor(
            status: response.status,
            code: nil,
            message: "夸克返回了无法识别的签到结果（HTTP \(response.status)）"
        )
    }

    /// 失败分类：有业务码先按业务码，没有业务码再按 HTTP 状态兜底。
    /// 上游 `QuarkClient.failureOf` 2.14.0 口径：401/403→过期、429→限流、5xx→服务异常。
    static func failureFor(status: Int, code: Int?, message: String) -> QuarkError {
        if code == Self.codeGuest || code == Self.codeUidUnknown { return .expired }
        if let code, code != 0, code != -1 {
            return failureFor(code: code, message: message)
        }
        switch status {
        case 401, 403:
            return .expired
        case 429:
            return .rateLimited("请求太频繁，稍后再试")
        case 500...:
            return .server("夸克服务异常（HTTP \(status)）")
        default:
            return failureFor(code: code ?? -1, message: message)
        }
    }

    static func failureFor(code: Int, message: String) -> QuarkError {
        if code == Self.codeGuest || code == Self.codeUidUnknown { return .expired }
        return .server(message.isEmpty ? "夸克拒绝了这次请求（\(code)）" : message)
    }

    /// 票据续期：UOP 通道用老票换新票，换不到就要重扫。
    static func renew(_ creds: Credentials) async -> Credentials? {
        guard let info = try? await basicInfo(ticket: creds.ticket, utdid: creds.utdid) else { return nil }
        guard info.ticket != creds.ticket || info.uid != creds.uid else { return nil }
        return Credentials(
            ticket: info.ticket,
            uid: info.uid,
            nickname: info.nickname.isEmpty ? creds.nickname : info.nickname,
            utdid: creds.utdid
        )
    }

    // MARK: - 登录态

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        await probeOutcome(cookies).status
    }

    /// 探测并把续出来的票据带回去：续过票却不写回，下次还在用作废的那张。
    static func probeOutcome(_ cookies: [String: String]) async -> ProbeOutcome {
        guard let creds = credentials(from: cookies) else { return ProbeOutcome(.expired) }
        do {
            _ = try await fetchInfo(creds)
            return ProbeOutcome(.ok)
        } catch QuarkError.expired {
            guard let renewed = await renew(creds) else { return ProbeOutcome(.expired) }
            let next = cookieBag(renewed)
            if (try? await fetchInfo(renewed)) != nil {
                return ProbeOutcome(.ok, refreshed: next)
            }
            return ProbeOutcome(.expired, refreshed: next)
        } catch {
            return ProbeOutcome(.failed(error.localizedDescription))
        }
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        guard var creds = Self.credentials(from: account.cookies) else {
            return PlatformRunResult.failure("登录已过期，请重新登录", kind: .sessionExpired)
        }
        onStep?("sign", .running)

        func failed(_ message: String, kind: FailureKind) -> PlatformRunResult {
            PlatformRunResult(
                success: false,
                summary: message,
                error: message,
                errorKind: kind,
                refreshedCookies: Self.cookieBag(creds)
            )
        }

        // 第一轮：查状态；票据过期就先续一次再查
        var info: Info
        do {
            info = try await Self.fetchInfo(creds)
        } catch QuarkError.expired {
            guard let renewed = await Self.renew(creds) else {
                onStep?("sign", .failed)
                return PlatformRunResult.failure("登录已过期，请重新登录", kind: .sessionExpired)
            }
            creds = renewed
            do {
                info = try await Self.fetchInfo(creds)
            } catch {
                onStep?("sign", .failed)
                return failed("签到失败：\(error.localizedDescription)", kind: Self.failureKind(error))
            }
        } catch {
            onStep?("sign", .failed)
            return PlatformRunResult.failure("签到失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }

        if info.signedToday {
            onStep?("sign", .done)
            let summary = "夸克网盘 今日已签到" + (info.signDays > 0 ? " · 连续签到 \(info.signDays) 天" : "")
            var rewards: [String: Int64] = ["signed": 1]
            if info.signDays > 0 { rewards["days"] = Int64(info.signDays) }
            let capacityMb = info.totalCapacityBytes / 1024 / 1024
            if capacityMb > 0 { rewards["capacity"] = capacityMb }
            LogStore.info("quark", summary)
            return PlatformRunResult(success: true, summary: summary, tasks: ["sign": .finish],
                                     rewards: rewards, labels: [:],
                                     balance: capacityMb > 0 ? capacityMb : nil,
                                     error: nil,
                                     refreshedCookies: Self.cookieBag(creds))
        }

        let signed: (rewardBytes: Int64, alreadySigned: Bool)
        do {
            signed = try await Self.sign(creds)
        } catch QuarkError.expired {
            onStep?("sign", .failed)
            return failed("登录已过期，请重新登录", kind: .sessionExpired)
        } catch {
            onStep?("sign", .failed)
            return failed("签到失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }

        // 签到后再查一次：总容量这时才涨
        let after = try? await Self.fetchInfo(creds)
        let rewardMb = signed.rewardBytes / 1024 / 1024
        let capacityMb = (after?.totalCapacityBytes ?? 0) / 1024 / 1024
        let days = after?.signDays ?? (info.signDays + 1)

        var rewards: [String: Int64] = ["signed": 1]
        if rewardMb > 0 { rewards["bonus"] = rewardMb }
        if capacityMb > 0 { rewards["capacity"] = capacityMb }
        if days > 0 { rewards["days"] = Int64(days) }

        let summary: String
        if rewardMb > 0 {
            summary = "夸克网盘签到成功 +\(rewardMb) MB" + (days > 0 ? " · 连续签到 \(days) 天" : "")
        } else if signed.alreadySigned {
            summary = "夸克网盘 今日已签到" + (days > 0 ? " · 连续签到 \(days) 天" : "")
        } else {
            summary = "夸克网盘签到成功" + (days > 0 ? " · 连续签到 \(days) 天" : "")
        }
        onStep?("sign", .done)
        LogStore.info("quark", summary)
        return PlatformRunResult(success: true, summary: summary, tasks: ["sign": .finish],
                                 rewards: rewards, labels: [:],
                                 balance: capacityMb > 0 ? capacityMb : nil,
                                 error: nil,
                                 refreshedCookies: Self.cookieBag(creds))
    }
}

// MARK: - 失败分类

extension QuarkDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。断网只能落到 `.network`，绝不判过期。
    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? QuarkError {
            switch e {
            case .expired: return .sessionExpired
            case .rateLimited: return .rateLimited
            case .server: return .serverChanged
            case .message: return .unknown
            }
        }
        return FailureKind.from(error)
    }
}
