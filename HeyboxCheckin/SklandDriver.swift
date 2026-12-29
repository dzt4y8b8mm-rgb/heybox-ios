import Foundation
import CryptoKit

/// 森空岛协议层：照上游 `SklandClient.kt` 搬。
///
/// 登录走森空岛 App 扫码：scanCode → OAuth token → grant code → cred + signToken。
/// 签到按绑定角色进行：明日方舟走 `/api/v1/game/attendance`，终末地走
/// `/web/v1/game/endfield/attendance`，接口带 HMAC-SHA256 + MD5 的 `sign` 头。
struct SklandDriver: PlatformDriver {

    static let platform: PlatformKind = .skland

    static let appCode = "4ca99fa6b56cc2ba"
    static let hypergryph = "https://as.hypergryph.com"
    static let zonai = "https://zonai.skland.com"
    static let scanCreate = "https://as.hypergryph.com/general/v1/gen_scan/login"
    static let scanStatus = "https://as.hypergryph.com/general/v1/scan_status"
    static let scanToken = "https://as.hypergryph.com/user/auth/v1/token_by_scan_code"
    static let grantURL = "https://as.hypergryph.com/user/oauth2/v2/grant"
    static let credURL = "https://zonai.skland.com/web/v1/user/auth/generate_cred_by_code"
    static let bindingURL = "https://zonai.skland.com/api/v1/game/player/binding"
    static let arknightsSign = "https://zonai.skland.com/api/v1/game/attendance"
    static let endfieldSign = "https://zonai.skland.com/web/v1/game/endfield/attendance"

    static let sklandUA = "Skland/1.21.0 (com.hypergryph.skland; build:102100065; iOS 17.6.0; ) Alamofire/5.7.1"
    static let hypergryphUA = "Mozilla/5.0 (Linux; Android 12; SM-A5560 Build/V417IR; wv) "
        + "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 "
        + "Chrome/101.0.4951.61 Safari/537.36; SKLand/1.52.1"
    static let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36"

    static let alreadySigned = 10001

    /// 两个游戏各占一个开关，和上游 `options.games` 一致。
    enum Game: String, CaseIterable {
        case arknights
        case endfield

        var label: String {
            switch self {
            case .arknights: return "明日方舟"
            case .endfield: return "终末地"
            }
        }

        var appCode: String { rawValue }
    }

    struct Role {
        var game: Game
        var uid: String
        var gameId: String
        var nickname: String
        var roleId: String = ""
        var serverId: String = ""
    }

    enum SklandError: LocalizedError {
        case sessionExpired
        case message(String)

        var errorDescription: String? {
            switch self {
            case .sessionExpired: return "森空岛登录已过期，请重新扫码"
            case .message(let text): return text
            }
        }
    }

    enum SignState {
        case signed
        case already
        case failed
    }

    struct SignOutcome {
        var state: SignState
        var award: String = ""
    }

    // MARK: - 设备号

    /// 稳定设备号：森空岛按 `dId` 认设备，换一次等于换一台手机，所以存本地固定一份。
    static var deviceId: String {
        let key = "skland.device.id"
        if let stored = UserDefaults.standard.string(forKey: key), !stored.isEmpty { return stored }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }

    // MARK: - 扫码登录

    func generateQR() async throws -> (url: String, key: String) {
        let response = try await PlatformHTTP.postJSON(
            Self.scanCreate,
            body: "{}",
            headers: Self.hypergryphHeaders()
        )
        guard let json = response.json else { throw PlatformError.message("二维码接口返回异常") }
        guard JsonText.int(json, "status") == 0 else {
            throw PlatformError.message(JsonText.string(json, "msg") ?? "生成森空岛二维码失败")
        }
        let data = json["data"] as? [String: Any] ?? [:]
        guard let scanId = JsonText.string(data, "scanId"), let scanURL = JsonText.string(data, "scanUrl") else {
            throw PlatformError.message("二维码接口返回不完整")
        }
        LogStore.info("skland", "二维码已生成 \(scanId)")
        return (scanURL, scanId)
    }

    func pollQR(key: String) async throws -> QrPoll {
        let response = try await PlatformHTTP.get(
            "\(Self.scanStatus)?scanId=\(key)",
            headers: Self.hypergryphHeaders()
        )
        guard let json = response.json else { return .failed("扫码状态查询失败") }
        if JsonText.int(json, "status") == 0 {
            let scanCode = JsonText.string(json["data"] as? [String: Any] ?? [:], "scanCode") ?? ""
            guard !scanCode.isEmpty else { return .failed("扫码已确认，但没有拿到 scanCode") }
            return await Self.finishLogin(scanCode: scanCode)
        }
        let message = JsonText.string(json, "msg") ?? JsonText.string(json, "message") ?? ""
        if message.contains("未扫码") { return .waiting }
        if message.contains("待确认") || message.contains("已扫码") { return .scanned }
        if message.contains("失效") || message.contains("过期") { return .expired }
        if message.contains("取消") || message.contains("拒绝") { return .failed(message) }
        return .waiting
    }

    /// scanCode → OAuth token → grant code → cred / signToken。
    static func finishLogin(scanCode: String) async -> QrPoll {
        do {
            let tokenResponse = try await PlatformHTTP.postJSON(
                scanToken,
                body: "{\"scanCode\":\"\(scanCode)\"}",
                headers: hypergryphHeaders()
            )
            guard let tokenJson = tokenResponse.json, JsonText.int(tokenJson, "status") == 0 else {
                let msg = tokenResponse.json.flatMap { JsonText.string($0, "msg") } ?? "扫码凭证已失效"
                return .failed(msg)
            }
            let oauth = JsonText.string(tokenJson["data"] as? [String: Any] ?? [:], "token") ?? ""
            guard !oauth.isEmpty else { return .failed("森空岛没有返回 OAuth Token") }
            let cred: Cred
            switch await exchangeCred(oauth: oauth) {
            case .ok(let fresh):
                cred = fresh
            case .rejected:
                return .failed("获取森空岛凭据失败")
            case .unreachable(let reason):
                return .failed("获取森空岛凭据失败：\(reason)")
            }
            let cookies = ["cred": cred.cred, "token": cred.signToken, "oauth_token": oauth]
            let roles = (try? await fetchBindings(cred: cred.cred, token: cred.signToken)) ?? []
            let accountId = cred.userId?.isEmpty == false ? cred.userId!
                : (roles.first?.uid.isEmpty == false ? roles.first!.uid : String(md5(cred.cred).prefix(16)))
            LogStore.info("skland", "登录成功 角色 \(roles.count) 个")
            return .success(cookies: cookies, accountId: accountId, displayName: roles.first?.nickname)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    struct Cred {
        var cred: String
        var signToken: String
        var userId: String?
    }

    /// 换证结果。网络问不到和服务端明确拒绝必须分开：前者只是这一趟没成功，
    /// 账号还是好的；后者才是真的掉登录（照上游 `SklandClient` 的 FailureKind 口径）。
    enum CredResult {
        case ok(Cred)
        /// 服务端明确拒绝：这张 oauth 换不出东西，需要重新扫码。
        case rejected
        /// 暂时问不到（网络不通、5xx、429），过一会儿还能再试。
        case unreachable(String)
    }

    /// OAuth token → 授权码 → cred + 签名 token。扫码登录和 cred 过期后自动续期走同一条链路。
    static func exchangeCred(oauth: String) async -> CredResult {
        let grantResponse: PlatformHTTP.Response
        do {
            grantResponse = try await PlatformHTTP.postJSON(
                grantURL,
                body: "{\"appCode\":\"\(appCode)\",\"token\":\"\(oauth)\",\"type\":0}",
                headers: hypergryphHeaders()
            )
        } catch {
            LogStore.warn("skland", "换证请求失败（网络）：\(error.localizedDescription)")
            return .unreachable(error.localizedDescription)
        }
        if grantResponse.status == 429 || (500..<600).contains(grantResponse.status) {
            return .unreachable("HTTP \(grantResponse.status)")
        }
        guard let grantJson = grantResponse.json, JsonText.int(grantJson, "status") == 0,
              let code = JsonText.string(grantJson["data"] as? [String: Any] ?? [:], "code"), !code.isEmpty else {
            return .rejected
        }

        let credResponse: PlatformHTTP.Response
        do {
            credResponse = try await PlatformHTTP.postJSON(
                credURL,
                body: "{\"code\":\"\(code)\",\"kind\":1}",
                headers: credHeaders()
            )
        } catch {
            LogStore.warn("skland", "换 cred 请求失败（网络）：\(error.localizedDescription)")
            return .unreachable(error.localizedDescription)
        }
        if credResponse.status == 429 || (500..<600).contains(credResponse.status) {
            return .unreachable("HTTP \(credResponse.status)")
        }
        guard let credJson = credResponse.json, JsonText.int(credJson, "code") == 0,
              let data = credJson["data"] as? [String: Any],
              let cred = JsonText.string(data, "cred"), let signToken = JsonText.string(data, "token") else {
            return .rejected
        }
        return .ok(Cred(cred: cred, signToken: signToken, userId: JsonText.string(data, "userId")))
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        let first = await Self.runOnce(account.cookies, options: options, onStep: onStep)
        // cred 只活约两小时：过期就用长期 OAuth token 换一张，别让用户每天重扫。
        guard first.sessionExpired, let oauth = account.cookies["oauth_token"], !oauth.isEmpty else {
            return first
        }
        let fresh: Cred
        switch await Self.exchangeCred(oauth: oauth) {
        case .ok(let cred):
            fresh = cred
        case .rejected:
            return first
        case .unreachable(let reason):
            // 只是这一趟没换到（网络 / 服务端），别标成登录过期逼用户重扫
            return PlatformRunResult.failure("刷新森空岛凭据失败：\(reason)", kind: .serverChanged)
        }
        LogStore.info("skland", "cred 过期，用 OAuth token 换到新凭据")
        var cookies = account.cookies
        cookies["cred"] = fresh.cred
        cookies["token"] = fresh.signToken
        var second = await Self.runOnce(cookies, options: options, onStep: onStep)
        second.refreshedCookies = cookies
        return second
    }

    /// 有长期 OAuth 票据时别说「请重新扫码」——那是另一种情况，用户会白扫一次。
    private static func expiredNote(_ cookies: [String: String]) -> String {
        let hasOauth = !(cookies["oauth_token"] ?? "").isEmpty
        return hasOauth
            ? "森空岛登录凭据已失效，自动续期没成功，请稍后重试；一直不行再重新扫码"
            : "森空岛登录已过期，请重新扫码"
    }

    private static func runOnce(
        _ cookies: [String: String],
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        let cred = cookies["cred"] ?? ""
        let token = cookies["token"] ?? ""
        guard !cred.isEmpty, !token.isEmpty else {
            return PlatformRunResult.failure(Self.expiredNote(cookies), kind: .sessionExpired)
        }
        let games = Game.allCases.filter { options.contains($0.rawValue) }
        guard !games.isEmpty else {
            return PlatformRunResult.failure("没有选择要签到的游戏", kind: .notApplicable)
        }

        var allRoles: [Role]
        do {
            allRoles = try await fetchBindings(cred: cred, token: token)
        } catch SklandError.sessionExpired {
            return PlatformRunResult.failure(Self.expiredNote(cookies), kind: .sessionExpired)
        } catch {
            return PlatformRunResult.failure("读取森空岛角色失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }

        var total = 0
        var done = 0
        var anySuccess = false
        var states: [String: PlatformTaskState] = [:]
        var parts: [String] = []
        var labels: [String: String] = [:]

        for game in games {
            let roles = allRoles.filter { $0.game == game }
            guard !roles.isEmpty else {
                states[game.rawValue] = .skip
                parts.append("\(game.label) 无角色")
                onStep?(game.rawValue, .skipped)
                continue
            }
            total += roles.count
            var gameDone = 0
            var award = ""
            for role in roles {
                onStep?(game.rawValue, .running)
                do {
                    let outcome = try await sign(role: role, cred: cred, token: token)
                    switch outcome.state {
                    case .signed:
                        gameDone += 1
                        if award.isEmpty { award = outcome.award }
                    case .already:
                        gameDone += 1
                    case .failed:
                        break
                    }
                } catch SklandError.sessionExpired {
                    return PlatformRunResult.failure("森空岛登录已过期，请重新扫码", kind: .sessionExpired)
                } catch {
                    LogStore.warn("skland", "\(game.label) 签到失败：\(error.localizedDescription)")
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            done += gameDone
            states[game.rawValue] = gameDone > 0 ? .finish : .executed
            // 每个游戏跑完立刻收尾：不然后一个游戏会一直停在「转圈」，
            // 今天页/详情页看着像还在跑。
            onStep?(game.rawValue, .done)
            if gameDone > 0 {
                anySuccess = true
                var text = "\(game.label) \(gameDone)/\(roles.count)"
                if !award.isEmpty {
                    text += "（\(award)）"
                    labels["award_\(game.rawValue)"] = award
                }
                parts.append(text)
            } else {
                parts.append("\(game.label) 失败")
            }
        }

        // 全 skip（选中的游戏都没绑角色）不是失败：保留 tasks 让分母剔掉，别把整次记成失败。
        guard total > 0 else {
            return PlatformRunResult(success: true,
                                     summary: String(parts.joined(separator: " · ").prefix(200)),
                                     tasks: states,
                                     rewards: ["signed": 0, "roles": 0],
                                     labels: labels,
                                     balance: nil,
                                     error: nil,
                                     refreshedCookies: nil)
        }
        guard anySuccess else {
            return PlatformRunResult.failure("签到失败：" + parts.joined(separator: " · "), kind: .unknown)
        }
        return PlatformRunResult(success: true,
                                 summary: String(parts.joined(separator: " · ").prefix(200)),
                                 tasks: states,
                                 rewards: ["signed": Int64(done), "roles": Int64(total)],
                                 labels: labels,
                                 balance: nil,
                                 error: nil,
                                 refreshedCookies: nil)
    }

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        await probeOutcome(cookies).status
    }

    /// 探测并把续出来的 cred 带回去：cred 两小时过期，不写回就会一直拿旧的问。
    static func probeOutcome(_ cookies: [String: String]) async -> ProbeOutcome {
        let cred = cookies["cred"] ?? ""
        let token = cookies["token"] ?? ""
        guard !cred.isEmpty, !token.isEmpty else { return ProbeOutcome(.expired) }
        do {
            _ = try await fetchBindings(cred: cred, token: token)
            return ProbeOutcome(.ok)
        } catch SklandError.sessionExpired {
            guard let oauth = cookies["oauth_token"], !oauth.isEmpty else {
                return ProbeOutcome(.expired)
            }
            let fresh: Cred
            switch await exchangeCred(oauth: oauth) {
            case .ok(let cred):
                fresh = cred
            case .rejected:
                return ProbeOutcome(.expired)
            case .unreachable(let reason):
                return ProbeOutcome(.failed("刷新失败：\(reason)"))
            }
            var next = cookies
            next["cred"] = fresh.cred
            next["token"] = fresh.signToken
            if (try? await fetchBindings(cred: fresh.cred, token: fresh.signToken)) != nil {
                return ProbeOutcome(.ok, refreshed: next)
            }
            return ProbeOutcome(.expired, refreshed: next)
        } catch {
            return ProbeOutcome(.failed(error.localizedDescription))
        }
    }

    // MARK: - 角色与签到

    /// 读绑定角色：方舟是 bindingList，终末地是 characters[].roles。
    static func fetchBindings(cred: String, token: String) async throws -> [Role] {
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.get(
                bindingURL,
                headers: signedHeaders(path: "/api/v1/game/player/binding", bodyOrQuery: "", cred: cred, signToken: token)
            )
        } catch {
            throw SklandError.message("读取角色失败：\(error.localizedDescription)")
        }
        if response.status == 401 { throw SklandError.sessionExpired }
        guard let json = response.json else {
            throw SklandError.message("森空岛返回了无法解析的内容")
        }
        let code = JsonText.int(json, "code") ?? -1
        if code != 0 {
            let message = JsonText.string(json, "message") ?? ""
            if message.contains("未登录") || code == 401 { throw SklandError.sessionExpired }
            throw SklandError.message(message.isEmpty ? "读取角色失败" : message)
        }
        let data = json["data"] as? [String: Any] ?? [:]
        let groups = data["list"] as? [[String: Any]] ?? []
        var out: [Role] = []
        for group in groups {
            guard let appCode = JsonText.string(group, "appCode"),
                  let game = Game(rawValue: appCode) else { continue }
            if game == .arknights {
                let list = group["bindingList"] as? [[String: Any]] ?? []
                for role in list {
                    guard let uid = JsonText.string(role, "uid"),
                          let gameId = JsonText.string(role, "channelMasterId") else { continue }
                    let nickname = JsonText.string(role, "nickName") ?? JsonText.string(role, "channelName") ?? ""
                    out.append(Role(game: game, uid: uid, gameId: gameId, nickname: nickname))
                }
            } else {
                let list = (group["bindingList"] as? [[String: Any]])
                    ?? (group["characters"] as? [[String: Any]]) ?? []
                for character in list {
                    let uid = JsonText.string(character, "uid") ?? ""
                    let gameId = JsonText.string(character, "gameId") ?? "3"
                    let roles = character["roles"] as? [[String: Any]] ?? []
                    for role in roles {
                        guard let roleId = JsonText.string(role, "roleId"),
                              let serverId = JsonText.string(role, "serverId") else { continue }
                        let nickname = JsonText.string(role, "nickname")
                            ?? JsonText.string(character, "gameName") ?? ""
                        out.append(Role(game: game, uid: uid, gameId: gameId, nickname: nickname,
                                        roleId: roleId, serverId: serverId))
                    }
                }
            }
        }
        return out
    }

    /// 角色绑定检测：给账号详情页「重新检测」用。
    /// 两个游戏都列出来，没绑的那个 `bound = false`——它今天的槽位不进分母，行上标「不适用」。
    struct BindingReport {
        var game: Game
        var bound: Bool
        var detail: String
    }

    static func roleBindings(_ cookies: [String: String]) async throws -> [BindingReport] {
        func reports(_ roles: [Role]) -> [BindingReport] {
            Game.allCases.map { game in
                let gameRoles = roles.filter { $0.game == game }
                let names = gameRoles.map(\.nickname).filter { !$0.isEmpty }
                let detail: String
                if gameRoles.isEmpty {
                    detail = "这个号没绑角色，今天这一项不参与"
                } else if names.isEmpty {
                    detail = "已绑定角色"
                } else {
                    detail = names.joined(separator: "、")
                }
                return BindingReport(game: game, bound: !gameRoles.isEmpty, detail: detail)
            }
        }
        let cred = cookies["cred"] ?? ""
        let token = cookies["token"] ?? ""
        guard !cred.isEmpty, !token.isEmpty else { throw SklandError.sessionExpired }
        do {
            return reports(try await fetchBindings(cred: cred, token: token))
        } catch SklandError.sessionExpired {
            // cred 两小时就过期：拿 oauth_token 换一张再读一次
            if let oauth = cookies["oauth_token"], !oauth.isEmpty,
               case .ok(let fresh) = await exchangeCred(oauth: oauth) {
                return reports(try await fetchBindings(cred: fresh.cred, token: fresh.signToken))
            }
            throw SklandError.sessionExpired
        }
    }

    static func sign(role: Role, cred: String, token: String) async throws -> SignOutcome {
        switch role.game {
        case .arknights: return try await signArknights(role: role, cred: cred, token: token)
        case .endfield: return try await signEndfield(role: role, cred: cred, token: token)
        }
    }

    private static func signArknights(role: Role, cred: String, token: String) async throws -> SignOutcome {
        let query = "uid=\(role.uid)&gameId=\(role.gameId)"
        let infoResponse = try await PlatformHTTP.get(
            "\(arknightsSign)?\(query)",
            headers: signedHeaders(path: "/api/v1/game/attendance", bodyOrQuery: query, cred: cred, signToken: token)
        )
        let info = infoResponse.json ?? [:]
        let infoCode = JsonText.int(info, "code") ?? -1
        if infoCode == 401 || (JsonText.string(info, "message") ?? "").contains("未登录") {
            throw SklandError.sessionExpired
        }
        if infoCode == alreadySigned { return SignOutcome(state: .already) }
        if infoCode == 0 {
            // 只认今天的记录：历史记录不能当成今天已签。
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
            let todayStart = calendar.startOfDay(for: Date()).timeIntervalSince1970
            let records = (info["data"] as? [String: Any])?["records"] as? [[String: Any]] ?? []
            for record in records {
                let ts = (JsonText.int(record, "ts") ?? 0)
                if Double(ts) >= todayStart { return SignOutcome(state: .already) }
            }
        } else {
            let message = JsonText.string(info, "message") ?? "读取签到状态失败"
            throw SklandError.message(message)
        }

        // 和参考实现保持 Python json.dumps 的默认分隔符，签名才对得上。
        let body = "{\"gameId\": \"\(role.gameId)\", \"uid\": \"\(role.uid)\"}"
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postJSON(
                arknightsSign,
                body: body,
                headers: signedHeaders(path: "/api/v1/game/attendance", bodyOrQuery: body,
                                       cred: cred, signToken: token)
            )
        } catch {
            throw SklandError.message(error.localizedDescription)
        }
        if response.status == 401 { throw SklandError.sessionExpired }
        if response.status == 403, response.body.contains("10001") { return SignOutcome(state: .already) }
        let json = response.json ?? [:]
        let code = JsonText.int(json, "code") ?? -1
        if code == 0 { return SignOutcome(state: .signed, award: arknightsAward(json)) }
        if code == alreadySigned { return SignOutcome(state: .already) }
        if (JsonText.string(json, "message") ?? "").contains("未登录") || code == 401 {
            throw SklandError.sessionExpired
        }
        return SignOutcome(state: .failed)
    }

    private static func signEndfield(role: Role, cred: String, token: String) async throws -> SignOutcome {
        var headers = signedHeaders(path: "/web/v1/game/endfield/attendance", bodyOrQuery: "",
                                    cred: cred, signToken: token)
        headers["sk-game-role"] = "3_\(role.roleId)_\(role.serverId)"
        headers["referer"] = "https://game.skland.com/"
        headers["origin"] = "https://game.skland.com/"
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postJSON(endfieldSign, body: "", headers: headers)
        } catch {
            throw SklandError.message(error.localizedDescription)
        }
        if response.status == 401 { throw SklandError.sessionExpired }
        if response.status == 403, response.body.contains("10001") { return SignOutcome(state: .already) }
        let json = response.json ?? [:]
        let code = JsonText.int(json, "code") ?? -1
        if code == 0 { return SignOutcome(state: .signed, award: endfieldAward(json)) }
        if code == alreadySigned { return SignOutcome(state: .already) }
        if (JsonText.string(json, "message") ?? "").contains("未登录") || code == 401 {
            throw SklandError.sessionExpired
        }
        return SignOutcome(state: .failed)
    }

    private static func arknightsAward(_ response: [String: Any]) -> String {
        let data = response["data"] as? [String: Any] ?? [:]
        guard let awards = data["awards"] as? [[String: Any]], let first = awards.first else { return "" }
        let resource = first["resource"] as? [String: Any] ?? [:]
        let name = JsonText.string(resource, "name") ?? ""
        let count = JsonText.int(first, "count") ?? 0
        return name.isEmpty ? "" : "\(name)×\(count)"
    }

    private static func endfieldAward(_ response: [String: Any]) -> String {
        let data = response["data"] as? [String: Any] ?? [:]
        guard let awardIds = data["awardIds"] as? [[String: Any]],
              let id = JsonText.string(awardIds.first ?? [:], "id"),
              let resourceMap = data["resourceInfoMap"] as? [String: Any],
              let resource = resourceMap[id] as? [String: Any] else { return "" }
        let name = JsonText.string(resource, "name") ?? ""
        let count = JsonText.int(resource, "count") ?? 0
        return name.isEmpty ? "" : "\(name)×\(count)"
    }

    // MARK: - 请求头

    private static func hypergryphHeaders() -> [String: String] {
        [
            "Content-Type": "application/json",
            "User-Agent": hypergryphUA,
            "dId": deviceId,
            "x-requested-with": "com.hypergryph.skland",
        ]
    }

    private static func credHeaders() -> [String: String] {
        [
            "content-type": "application/json",
            "user-agent": webUA,
            "referer": "https://www.skland.com/",
            "origin": "https://www.skland.com",
            "dId": deviceId,
            "platform": "3",
            "timestamp": String(Int(Date().timeIntervalSince1970)),
            "vName": "1.0.0",
        ]
    }

    /// `sign = md5(hex(hmac_sha256(signToken, path + bodyOrQuery + timestamp + headersJson)))`
    static func signedHeaders(path: String, bodyOrQuery: String, cred: String, signToken: String) -> [String: String] {
        let timestamp = String(Int(Date().timeIntervalSince1970) - 2)
        let headersJSON = "{\"platform\":\"1\",\"timestamp\":\"\(timestamp)\",\"dId\":\"\(deviceId)\",\"vName\":\"1.21.0\"}"
        let text = path + bodyOrQuery + timestamp + headersJSON
        let key = SymmetricKey(data: Data(signToken.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key)
        let hmacHex = mac.map { String(format: "%02x", $0) }.joined()
        return [
            "cred": cred,
            "User-Agent": sklandUA,
            "Connection": "keep-alive",
            "Content-Type": "application/json",
            "platform": "1",
            "timestamp": timestamp,
            "dId": deviceId,
            "vName": "1.21.0",
            "sign": md5(hmacHex),
        ]
    }

    static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 失败分类

extension SklandDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。断网只能落到 `.network`，绝不判过期。
    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? SklandError {
            switch e {
            case .sessionExpired: return .sessionExpired
            case .message: return .unknown
            }
        }
        return FailureKind.from(error)
    }
}
