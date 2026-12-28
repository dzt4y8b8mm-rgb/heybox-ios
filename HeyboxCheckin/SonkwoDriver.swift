import Foundation

/// 杉果（SONKWO）协议层：照上游 `SonkwoClient.kt` 搬。
///
/// 网页登录后凭据落在 `.sonkwo.cn` 的 Cookie 里：`access_token`（Bearer）、`id`（账号标识）、
/// `refresh_token`（过期换新用，不用重新登录）。签到现在走任务中心的 `activity/clockIn`。
struct SonkwoDriver: PlatformDriver {

    static let platform: PlatformKind = .sonkwo

    static let api = "https://api.sonkwo.cn"
    static let accept = "application/vnd.sonkwo.v2+json"
    static let refreshURL = "https://api.sonkwo.cn/auth/session/login/refresh"

    /// 上游同款移动端 UA：接口按客户端身份返回，桌面 UA 会拿到别的形状。
    static let ua = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"
    static let form = "sonkwo_version=1&sonkwo_client=web"

    enum SonkwoError: LocalizedError {
        case sessionExpired
        case already
        case message(String)

        var errorDescription: String? {
            switch self {
            case .sessionExpired: return "杉果登录已过期，请重新登录"
            case .already: return "杉果 今日已签到"
            case .message(let text): return text
            }
        }
    }

    // MARK: - 登录能力

    func generateQR() async throws -> (url: String, key: String) {
        throw PlatformError.message("杉果只支持网页登录")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw PlatformError.message("杉果只支持网页登录")
    }

    /// 账号标识：Cookie 里的 `id`；取不到就用 access_token 的哈希兜底（同样是稳定值）。
    static func accountId(for cookies: [String: String]) -> String? {
        if let id = cookies["id"], !id.isEmpty { return id }
        return cookies["access_token"].map { AccountHash.short($0) }
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        var jar = account.cookies
        var refreshed: [String: String]?

        guard jar["access_token"]?.isEmpty == false else {
            return PlatformRunResult(success: false, summary: "", tasks: ["clock_in": .waiting],
                                     rewards: [:], labels: [:], balance: nil,
                                     error: "杉果登录已过期，请重新登录", errorKind: .sessionExpired)
        }

        func failure(_ message: String, kind: FailureKind = .unknown) -> PlatformRunResult {
            PlatformRunResult(success: false, summary: "", tasks: ["clock_in": .waiting],
                              rewards: [:], labels: [:], balance: nil,
                              error: message, errorKind: kind,
                              refreshedCookies: refreshed)
        }
        func expired() -> PlatformRunResult {
            PlatformRunResult(success: false, summary: "", tasks: ["clock_in": .waiting],
                              rewards: [:], labels: [:], balance: nil,
                              error: "杉果登录已过期，请重新登录", errorKind: .sessionExpired,
                              refreshedCookies: refreshed)
        }

        onStep?("clock_in", .running)
        LogStore.info("sonkwo", "开始执行签到")

        // access_token 快到期就先换，省一次注定 401 的请求。
        if Self.accessExpiring(jar) {
            switch await Self.refresh(jar) {
            case .ok(let next):
                jar = next
                refreshed = next
                LogStore.info("sonkwo", "到期前主动刷新令牌成功")
            case .rejected:
                break
            case .unreachable(let message):
                onStep?("clock_in", .failed)
                return failure("刷新登录凭据失败：\(message)", kind: .serverChanged)
            }
        }

        var info: [String: Any]
        do {
            info = try await Self.clockInfo(jar)
        } catch SonkwoError.sessionExpired {
            switch await Self.refresh(jar) {
            case .ok(let next):
                jar = next
                refreshed = next
                LogStore.info("sonkwo", "401 后刷新令牌成功")
                do {
                    info = try await Self.clockInfo(jar)
                } catch SonkwoError.sessionExpired {
                    onStep?("clock_in", .failed)
                    return expired()
                } catch {
                    onStep?("clock_in", .failed)
                    return failure("检查签到状态失败：\(error.localizedDescription)", kind: Self.failureKind(error))
                }
            case .rejected:
                onStep?("clock_in", .failed)
                return expired()
            case .unreachable(let message):
                onStep?("clock_in", .failed)
                return failure("刷新登录凭据失败：\(message)", kind: .serverChanged)
            }
        } catch {
            onStep?("clock_in", .failed)
            return failure("检查签到状态失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }

        if Self.signedToday(info) {
            LogStore.info("sonkwo", "lastClockInAt 是今天，直接算已签")
            onStep?("clock_in", .done)
            return PlatformRunResult(success: true, summary: "杉果 今日已签到",
                                     tasks: ["clock_in": .finish],
                                     rewards: ["signed": 1], labels: [:], balance: nil,
                                     error: nil, refreshedCookies: refreshed)
        }

        var score: Int64 = 0
        do {
            score = try await Self.doClockIn(jar)
        } catch SonkwoError.already {
            onStep?("clock_in", .done)
            return PlatformRunResult(success: true, summary: "杉果 今日已签到",
                                     tasks: ["clock_in": .finish],
                                     rewards: ["signed": 1], labels: [:], balance: nil,
                                     error: nil, refreshedCookies: refreshed)
        } catch SonkwoError.sessionExpired {
            switch await Self.refresh(jar) {
            case .ok(let next):
                jar = next
                refreshed = next
                do {
                    score = try await Self.doClockIn(jar)
                } catch SonkwoError.already {
                    onStep?("clock_in", .done)
                    return PlatformRunResult(success: true, summary: "杉果 今日已签到",
                                             tasks: ["clock_in": .finish],
                                             rewards: ["signed": 1], labels: [:], balance: nil,
                                             error: nil, refreshedCookies: refreshed)
                } catch {
                    onStep?("clock_in", .failed)
                    return failure("签到失败：\(error.localizedDescription)", kind: Self.failureKind(error))
                }
            case .rejected:
                onStep?("clock_in", .failed)
                return expired()
            case .unreachable(let message):
                onStep?("clock_in", .failed)
                return failure("刷新登录凭据失败：\(message)", kind: .serverChanged)
            }
        } catch {
            onStep?("clock_in", .failed)
            return failure("签到失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }

        onStep?("clock_in", .done)
        var rewards: [String: Int64] = ["signed": 1]
        if score > 0 { rewards["beans"] = score }
        LogStore.info("sonkwo", "签到成功 果豆 +\(score)")
        return PlatformRunResult(success: true,
                                 summary: score > 0 ? "杉果 果豆 +\(score)" : "杉果 签到成功",
                                 tasks: ["clock_in": .finish],
                                 rewards: rewards, labels: [:], balance: nil,
                                 error: nil, refreshedCookies: refreshed)
    }

    // MARK: - 探测

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        await probeOutcome(cookies).status
    }

    /// 探测并把这一步换出来的新凭据带回去。
    ///
    /// 上游 `SessionHealth.rememberRefreshed` 的注释说的就是这个坑：自检以前只拿结论
    /// 不写回，杉果刷新出来的新 `refresh_token` 被丢掉，旧的那张已经作废，
    /// 下一趟就被判登录过期——表现就是「隔一天就失效」。
    static func probeOutcome(_ cookies: [String: String]) async -> ProbeOutcome {
        guard cookies["access_token"]?.isEmpty == false else { return ProbeOutcome(.expired) }
        var jar = cookies
        var refreshed: [String: String]?

        // 快到期就先换，省掉一次注定 401 的请求
        if accessExpiring(jar) {
            switch await refresh(jar) {
            case .ok(let next):
                jar = next
                refreshed = next
            case .rejected:
                break
            case .unreachable(let message):
                return ProbeOutcome(.failed("刷新登录凭据失败：\(message)"))
            }
        }

        do {
            _ = try await clockInfo(jar)
            return ProbeOutcome(.ok, refreshed: refreshed)
        } catch SonkwoError.already {
            return ProbeOutcome(.ok, refreshed: refreshed)
        } catch SonkwoError.sessionExpired {
            switch await refresh(jar) {
            case .ok(let next):
                if (try? await clockInfo(next)) != nil {
                    return ProbeOutcome(.ok, refreshed: next)
                }
                return ProbeOutcome(.expired, refreshed: next)
            case .rejected:
                return ProbeOutcome(.expired, refreshed: refreshed)
            case .unreachable(let message):
                return ProbeOutcome(.failed(message), refreshed: refreshed)
            }
        } catch {
            return ProbeOutcome(.failed(error.localizedDescription), refreshed: refreshed)
        }
    }

    // MARK: - 接口

    private static func headers(_ cookies: [String: String]) -> [String: String] {
        [
            "Accept": accept,
            "Authorization": "Bearer \(cookies["access_token"] ?? "")",
            "User-Agent": ua,
            "Origin": "https://www.sonkwo.cn",
            "Referer": "https://www.sonkwo.cn/points",
            "X-STAGING-REGION": "cn",
        ]
    }

    /// access_token 是否已到期或 5 分钟内到期（Cookie 里是绝对毫秒时间戳）。
    static func accessExpiring(_ cookies: [String: String]) -> Bool {
        guard let raw = cookies["access_token_expires_in"], let at = Int64(raw) else { return false }
        guard at > 1_000_000_000_000 else { return false }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return at - now <= 5 * 60_000
    }

    private static func clockInfo(_ cookies: [String: String]) async throws -> [String: Any] {
        let response = try await PlatformHTTP.get(
            "\(api)/activity/clockIn/clockInfo?\(form)",
            cookies: cookies,
            headers: headers(cookies)
        )
        return try parse(response, ensureOk: true)
    }

    private static func doClockIn(_ cookies: [String: String]) async throws -> Int64 {
        let response = try await PlatformHTTP.postForm(
            "\(api)/activity/clockIn/doClockIn",
            form: ["sonkwo_version": "1", "sonkwo_client": "web"],
            cookies: cookies,
            headers: headers(cookies)
        )
        let json = try parse(response, ensureOk: true)
        let data = json["data"] as? [String: Any] ?? [:]
        return (data["score"] as? NSNumber)?.int64Value ?? 0
    }

    /// 统一把 HTTP 错误翻成三类：登录失效、今天已签、普通失败。
    private static func parse(_ response: PlatformHTTP.Response, ensureOk: Bool) throws -> [String: Any] {
        let json = response.json ?? [:]
        let errorCode = (json["errorCode"] as? NSNumber)?.intValue ?? 0
        if errorCode == 1000 || errorCode == 401 || response.status == 401 || response.status == 403 {
            throw SonkwoError.sessionExpired
        }
        if json.isEmpty {
            throw SonkwoError.message("杉果返回了无法解析的内容")
        }
        if alreadyChecked(json) { throw SonkwoError.already }
        if response.status >= 400 {
            let msg = json["errorMsg"] as? String ?? "HTTP \(response.status)"
            throw SonkwoError.message(msg)
        }
        if ensureOk {
            let ok = (json["success"] as? Bool) ?? true
            if !ok {
                let msg = json["errorMsg"] as? String ?? "杉果签到失败"
                throw SonkwoError.message(msg)
            }
        }
        return json
    }

    private static func alreadyChecked(_ json: [String: Any]) -> Bool {
        guard let messages = json["messages"] as? [String: Any] else { return false }
        return String(describing: messages["operation"] ?? "").contains("greater_than")
    }

    /// 今天签没签：网页端同样读 `lastClockInAt`，可能给毫秒/秒时间戳，也可能给日期字符串。
    static func signedToday(_ json: [String: Any]) -> Bool {
        let data = json["data"] as? [String: Any] ?? [:]
        guard let raw = data["lastClockInAt"] else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let now = Date()
        if let number = raw as? NSNumber {
            var value = number.doubleValue
            if value < 1_000_000_000_000 { value *= 1000 }
            let date = Date(timeIntervalSince1970: value / 1000)
            return calendar.isDate(date, inSameDayAs: now)
        }
        if let text = raw as? String, text.count >= 10 {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.timeZone = calendar.timeZone
            if let date = formatter.date(from: String(text.prefix(10))) {
                return calendar.isDate(date, inSameDayAs: now)
            }
        }
        return false
    }

    // MARK: - 刷新令牌

    enum RefreshResult {
        case ok([String: String])
        case rejected
        case unreachable(String)
    }

    /// 用 `refresh_token` 换新的 `access_token`。
    /// 请求体字段是驼峰的 `refreshToken`：发下划线服务端会当成没带令牌，回「未登录」。
    static func refresh(_ cookies: [String: String]) async -> RefreshResult {
        guard let token = cookies["refresh_token"], !token.isEmpty else { return .rejected }
        let escaped = token
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let body = "{\"refreshToken\":\"\(escaped)\"}"
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postJSON(
                refreshURL,
                body: body,
                cookies: cookies,
                headers: [
                    "Accept": accept,
                    "User-Agent": ua,
                    "Origin": "https://www.sonkwo.cn",
                    "Referer": "https://www.sonkwo.cn/points",
                    "X-STAGING-REGION": "cn",
                ]
            )
        } catch {
            return .unreachable(error.localizedDescription)
        }
        // 5xx / 429 是服务端或限流，不是掉登录；400/401 才是这枚 refresh_token 换不了。
        if (500...599).contains(response.status) { return .unreachable("HTTP \(response.status)") }
        if response.status == 429 { return .unreachable("请求太频繁") }
        if response.status == 400 || response.status == 401 { return .rejected }
        guard let json = response.json, let data = json["data"] as? [String: Any] else {
            return .rejected
        }
        let newToken = (data["token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (data["access_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let token2 = newToken else { return .rejected }
        var next = cookies
        next["access_token"] = token2
        if let rotated = data["refreshToken"] as? String, !rotated.isEmpty { next["refresh_token"] = rotated }
        if let rotated = data["refresh_token"] as? String, !rotated.isEmpty { next["refresh_token"] = rotated }
        let createdAt = (data["createdAt"] as? NSNumber)?.int64Value
            ?? (data["created_at"] as? NSNumber)?.int64Value ?? 0
        let expiresIn = (data["expiresIn"] as? NSNumber)?.int64Value
            ?? (data["expires_in"] as? NSNumber)?.int64Value ?? 0
        if createdAt > 0, expiresIn > 0 {
            next["access_token_expires_in"] = String(createdAt + expiresIn * 1000)
        } else {
            next.removeValue(forKey: "access_token_expires_in")
        }
        return .ok(next)
    }
}

// MARK: - 失败分类

extension SonkwoDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。断网只能落到 `.network`，绝不判过期。
    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? SonkwoError {
            switch e {
            case .sessionExpired: return .sessionExpired
            case .already: return .notApplicable
            case .message: return .unknown
            }
        }
        return FailureKind.from(error)
    }
}
