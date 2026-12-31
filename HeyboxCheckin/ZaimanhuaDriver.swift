import Foundation

/// 再漫画（`zaimanhua.com`）每日签到。
///
/// 移植自上游 `huututu939/heybox-checkin` 的 `core/platform/zaimanhua/ZaimanhuaClient.kt`
/// （接入 `0b54f6d`、登录页改手机版 `1045d7f`）：
/// 手机版网页登录后，登录态在 Cookie 的 `lginfo` / `addinfo` / `token` 里，里面是一枚 Bearer JWT；
/// 签到、任务列表、领签到积分都在 `/lpi/v1/task` 系列接口，无签名、无设备指纹，
/// 验证码由网页登录页自己处理。只做每日签到 + 领签到任务（id=8）的积分，
/// 评论、阅读、抽奖、活动页与 VIP 福利都不碰（与上游一致）。
///
/// 上游在 `0b54f6d` 的注释里写明「按公开实现整理协议，尚未用真实账号验证」，
/// 我们这边同样**未做真机验证**——首次真机执行时以日志里的 `errno` / `errmsg` 为准。
/// 未验证前不要在 README / Release 里宣称「已实测可用」。
struct ZaimanhuaDriver: PlatformDriver {

    static let platform: PlatformKind = .zaimanhua

    // MARK: - 常量

    /// 官方 App 形态：与 Android 客户端同一套请求，优先走这里。
    static let appAPI = "https://m.zaimanhua.com/lpi/v1"
    static let appOrigin = "https://m.zaimanhua.com"
    static let appReferer = "https://m.zaimanhua.com/"

    /// Web 兜底：网页登录的同一套接口在 i 域也有一份，App 域回 404/405 时转过来。
    static let webAPI = "https://i.zaimanhua.com/lpi/v1"
    static let webOrigin = "https://i.zaimanhua.com"
    static let webReferer = "https://i.zaimanhua.com/"

    /// 账号信息（昵称 / uid）走账号域。
    static let accountAPI = "https://account-api.zaimanhua.com/v1"

    /// 手机版登录页：账号密码 / 手机验证码都在这一页完成（上游 `1045d7f` 从 PC 页改过来的）。
    static let loginURL = "https://m.zaimanhua.com/pages/user/user-login"

    /// 接口版本参数，与官方 Android 客户端一致。
    static let version = "15"
    /// 签到任务在任务列表里的 id，领的就是它的积分。
    static let checkinTaskId: Int64 = 8
    /// 服务端明确表示「没登录」的 errno。
    static let errnoSession = 99

    /// 签到接口回这几句时，说明今天已经签过（errno 通常不是 0）。
    static let alreadyWords = ["已签到", "今日已签到", "已经签到", "请勿重复"]
    /// 领奖接口回这几句时，说明积分已经领过。
    static let claimedWords = ["已领取", "已完成", "已经领取", "重复领取"]
    /// 只认明确的登录失效文案；不能只匹配「登录」两个字，风控提示也可能带它。
    static let sessionWords = [
        "请先登录", "未登录", "登录已过期", "登录失效", "登录已失效", "重新登录",
    ]

    /// 凭据在 Cookie 里可能叫这几个名字；`token` 是手机版登录页直接写下的那枚。
    static let credentialKeys = ["lginfo", "addinfo", "token", "access_token"]

    enum ZaimanhuaError: LocalizedError {
        case message(String)

        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            }
        }
    }

    // MARK: - 凭据解析（纯逻辑，单测覆盖）

    /// 从网页登录态里解析出的账号信息。
    struct LoginInfo: Equatable {
        var uid: String?
        var token: String
        var nickname: String?
        var username: String?
    }

    /// `addinfo` 拆开后的字段。
    struct AddInfo: Equatable {
        var uid: String?
        var username: String?
        var nickname: String?
        var token: String?
    }

    /// 接口信封：`errno` / `errmsg`，以及「这是不是登录失效」。
    struct Envelope {
        var errno: Int?
        var message: String
        var session: Bool
        var json: [String: Any]?

        var ok: Bool { errno == 0 }

        static let empty = Envelope(errno: nil, message: "", session: false, json: nil)
    }

    /// 签到接口的结论。
    struct SignOutcome {
        var errno: Int?
        var message: String
        var session: Bool
        var already: Bool
        var points: Int64?
        var days: Int64?
    }

    /// 任务列表里的一条任务。
    struct TaskInfo: Equatable {
        var id: Int64?
        var title: String
        var status: Int?
        var credits: Int64?
    }

    /// 任务列表的解析结果。
    struct TaskList {
        var errno: Int?
        var message: String
        var session: Bool
        var tasks: [TaskInfo]
        var days: Int64?

        var checkTask: TaskInfo? { tasks.first { $0.id == ZaimanhuaDriver.checkinTaskId } }
    }

    /// Cookie 里到底有没有可用的登录凭据。
    static func hasCredential(_ cookies: [String: String]) -> Bool {
        loginInfo(cookies) != nil
    }

    /// 解析 `lginfo` / `addinfo` / 单独 token Cookie。
    ///
    /// `lginfo` 是 URL 编码再 Base64 的 JSON（也兼容未编码的 JSON）；
    /// `addinfo` 是竖线分隔：`uid|username|nickname|phone|...|token`（token 在索引 6）。
    /// 官方网页登录后两种都可能出现，不能只认一种（上游 `1045d7f` 补上了裸 `token`）。
    static func loginInfo(_ cookies: [String: String]) -> LoginInfo? {
        let lginfo = cookies["lginfo"].flatMap(decodeLoginCookie)
        let addinfo = cookies["addinfo"].flatMap(parseAddInfo)

        let token = firstNonEmpty([
            lginfo?.rawString("token"),
            addinfo?.token,
            cookies["token"],
            cookies["access_token"],
            // 兜底：任意 Cookie 值里出现 JWT 就当 token（登录页有时塞在别的名字里）。
            cookies.values.compactMap { firstJWT(in: $0) }.first,
        ])
        guard let token else { return nil }

        let uid = firstNonEmpty([
            lginfo?.rawString("uid"),
            lginfo?.rawString("user_id"),
            addinfo?.uid,
            cookies["uid"],
        ])
        let nickname = firstNonEmpty([
            lginfo?.rawString("nickname"),
            lginfo?.rawString("name"),
            addinfo?.nickname,
            cookies["nickname"],
        ])
        let username = firstNonEmpty([
            lginfo?.rawString("username"),
            lginfo?.rawString("user_name"),
            addinfo?.username,
        ])
        return LoginInfo(uid: uid, token: token, nickname: nickname, username: username)
    }

    /// 把 `lginfo` 解成 JSON：最多三轮「URL 解码 → Base64 解码」，中途一解出 JSON 就停。
    static func decodeLoginCookie(_ raw: String) -> [String: Any]? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<3 {
            if value.hasPrefix("{"), let json = dictionary(from: value) { return json }
            if let text = base64Text(value),
               text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{"),
               let json = dictionary(from: text) {
                return json
            }
            guard let decoded = value.removingPercentEncoding, decoded != value else { return nil }
            value = decoded
        }
        return nil
    }

    /// `addinfo` → 四个字段。少于 4 段直接判为无效。
    static func parseAddInfo(_ raw: String) -> AddInfo? {
        let decoded = raw.removingPercentEncoding ?? raw
        let parts = decoded.split(separator: "|", omittingEmptySubsequences: false).map { String($0) }
        guard parts.count >= 4 else { return nil }
        let token = firstNonEmpty([parts.count > 6 ? parts[6] : nil, firstJWT(in: decoded)])
        return AddInfo(
            uid: firstNonEmpty([parts.count > 0 ? parts[0] : nil]),
            username: firstNonEmpty([parts.count > 1 ? parts[1] : nil]),
            nickname: firstNonEmpty([parts.count > 2 ? parts[2] : nil]),
            token: token
        )
    }

    /// 解析接口信封。`errno` 与 `code` 两种键都认（Web 域回的是 `code`）。
    static func envelope(from body: String?) -> Envelope {
        guard let body, let json = dictionary(from: body) else { return .empty }
        // intValue 返回 Int64，信封里的 errno 用 Int 存（与其它 driver 口径一致）。
        let errno = (intValue(json["errno"]) ?? intValue(json["code"])).map { Int($0) }
        let message = (rawText(json["errmsg"]) ?? rawText(json["message"]) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let session = errno == errnoSession || isSessionMessage(message)
        return Envelope(errno: errno, message: message, session: session, json: json)
    }

    /// 签到结果的成败判断：errno 0 成功、1 已签、其余看文案。
    static func signOutcome(_ env: Envelope) -> SignOutcome {
        let data = env.json?["data"] as? [String: Any]
        let alreadyByMessage = alreadyWords.contains { env.message.contains($0) }
        let already = env.errno == 1 || alreadyByMessage
        let points = intValue(data?["jifen"]) ?? intValue(data?["points"]) ?? intValue(data?["credits"])
        let days = intValue(data?["continuousSignDays"]) ?? intValue(data?["signDays"])
        return SignOutcome(
            errno: env.errno,
            message: env.message,
            session: env.session,
            already: already,
            points: (points ?? 0) > 0 ? points : nil,
            days: (days ?? 0) > 0 ? days : nil
        )
    }

    /// 任务列表解析：`data.task.dayTask` / `newUserTask` / `data.tasks` / `data.list` 四处都扫。
    static func taskList(_ env: Envelope) -> TaskList {
        guard let json = env.json else {
            return TaskList(errno: env.errno, message: env.message, session: env.session, tasks: [], days: nil)
        }
        let data = json["data"] as? [String: Any]
        let task = data?["task"] as? [String: Any]
        var list: [TaskInfo] = []

        func add(_ array: Any?) {
            guard let items = array as? [[String: Any]] else { return }
            for item in items {
                let id = intValue(item["id"]) ?? intValue(item["taskId"])
                let title = (rawText(item["title"]) ?? rawText(item["name"]) ?? rawText(item["taskName"]) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let status = intValue(item["status"]).map { Int($0) }
                let credits = intValue((item["currency"] as? [String: Any])?["credits"])
                    ?? intValue(item["credits"])
                list.append(TaskInfo(id: id, title: title, status: status, credits: credits))
            }
        }
        add(task?["dayTask"])
        add(task?["newUserTask"])
        add(data?["tasks"])
        add(data?["list"])

        let sum = (task?["sumSignTask"] as? [String: Any]) ?? (data?["sumSignTask"] as? [String: Any])
        let days = intValue(sum?["continuousSignDays"])
            ?? intValue(sum?["sumSignDays"])
            ?? intValue(data?["continuousSignDays"])
        return TaskList(
            errno: env.errno,
            message: env.message,
            session: env.session,
            tasks: list,
            days: (days ?? 0) > 0 ? days : nil
        )
    }

    static func isSessionMessage(_ message: String) -> Bool {
        guard !message.isEmpty else { return false }
        return sessionWords.contains { message.contains($0) }
    }

    // MARK: - 请求

    static func apiHeaders(token: String, origin: String, referer: String) -> [String: String] {
        [
            "Authorization": "Bearer \(token)",
            "Accept": "application/json",
            "Platform": "h5",
            "Origin": origin,
            "Referer": referer,
        ]
    }

    /// 签到：App 域 form `_v=15`；App 域 404/405 时转 Web 域（空体 POST，与上游一致）。
    static func signIn(token: String) async throws -> Envelope {
        var envelope: Envelope?
        do {
            let response = try await PlatformHTTP.postForm(
                "\(appAPI)/task/sign_in",
                form: ["_v": version],
                headers: apiHeaders(token: token, origin: appOrigin, referer: appReferer)
            )
            if response.status != 404 && response.status != 405 {
                envelope = Self.envelope(from: response.body)
            }
        } catch {
            throw error
        }
        if let envelope { return envelope }
        let response = try await PlatformHTTP.postJSON(
            "\(webAPI)/task/sign_in",
            body: "",
            headers: apiHeaders(token: token, origin: webOrigin, referer: webReferer)
        )
        return Self.envelope(from: response.body)
    }

    /// 任务列表：只走 App 域（上游同）。
    static func fetchTaskList(token: String) async throws -> TaskList {
        let response = try await PlatformHTTP.get(
            "\(appAPI)/task/list?_v=\(version)",
            headers: apiHeaders(token: token, origin: appOrigin, referer: appReferer)
        )
        return taskList(Self.envelope(from: response.body))
    }

    /// 领签到积分：三个参数名一起带上，服务端认哪个都行（上游同）。
    static func claimReward(token: String, taskId: Int64) async throws -> Envelope {
        let query = "task_id=\(taskId)&taskId=\(taskId)&id=\(taskId)&_v=\(version)"
        do {
            let response = try await PlatformHTTP.get(
                "\(appAPI)/task/get_reward?\(query)",
                headers: apiHeaders(token: token, origin: appOrigin, referer: appReferer)
            )
            if response.status != 404 && response.status != 405 {
                return Self.envelope(from: response.body)
            }
        }
        let fallback = try await PlatformHTTP.get(
            "\(webAPI)/task/get_reward?\(query)",
            headers: apiHeaders(token: token, origin: webOrigin, referer: webReferer)
        )
        return Self.envelope(from: fallback.body)
    }

    /// 账号信息：uid 与昵称。
    static func userInfo(token: String) async throws -> (uid: String, name: String?)? {
        let response = try await PlatformHTTP.get(
            "\(accountAPI)/userInfo/get",
            headers: apiHeaders(token: token, origin: webOrigin, referer: webReferer)
        )
        let env = Self.envelope(from: response.body)
        if env.session || env.errno != 0 { return nil }
        guard let data = env.json?["data"] as? [String: Any] else { return nil }
        let user = (data["user"] as? [String: Any])
            ?? (data["userInfo"] as? [String: Any])
            ?? data
        let uid = firstNonEmpty([
            user.rawString("uid"), user.rawString("user_id"),
            user.rawString("id"), user.rawString("userId"),
        ])
        guard let uid else { return nil }
        let name = firstNonEmpty([
            user.rawString("nickname"), user.rawString("username"), user.rawString("name"),
        ])
        return (uid, name)
    }

    // MARK: - 登录态

    /// 给网页登录用：cookie 齐了之后解析账号 id 与昵称，解析不到返回 nil（继续等页面跳完）。
    ///
    /// 先用 token 调 `/userInfo/get` 校验，失败时退回 Cookie 里自带的信息——
    /// 刚在网页里登录成功时，Cookie 比接口更可靠（上游同）。
    static func resolveProfile(_ cookies: [String: String]) async -> (accountId: String, name: String?)? {
        guard let info = loginInfo(cookies) else { return nil }
        let remote = try? await userInfo(token: info.token)
        guard let uid = remote?.uid ?? info.uid, !uid.isEmpty else { return nil }
        let name = remote?.name ?? info.nickname ?? info.username
        return (uid, name)
    }

    /// 只读登录态探测：任务列表回 errno=99 视为登录过期，断网 / 5xx 不判失效。
    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        switch await probeOutcome(cookies) {
        case .ok: return .ok
        case .expired: return .expired
        case .unavailable(let message): return .failed(message)
        }
    }

    enum ProbeResult {
        case ok
        case expired
        case unavailable(String)
    }

    static func probeOutcome(_ cookies: [String: String]) async -> ProbeResult {
        guard let info = loginInfo(cookies) else { return .expired }
        do {
            let list = try await fetchTaskList(token: info.token)
            if list.session || list.errno == errnoSession { return .expired }
            if let errno = list.errno, errno != 0 {
                let text = list.message.isEmpty ? "读取任务失败（errno \(errno)）" : list.message
                return .unavailable(text)
            }
            return .ok
        } catch let error as URLError {
            return .unavailable(error.localizedDescription)
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    // MARK: - 扫码（再漫画只有网页登录，这两个方法不会被用到）

    func generateQR() async throws -> (url: String, key: String) {
        throw ZaimanhuaError.message("再漫画只支持网页登录，没有扫码")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw ZaimanhuaError.message("再漫画只支持网页登录，没有扫码")
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        guard let info = Self.loginInfo(account.cookies) else {
            return PlatformRunResult.failure("登录已过期，请重新登录", kind: .sessionExpired)
        }
        onStep?("checkin", .running)

        let signEnv: Self.Envelope
        do {
            signEnv = try await Self.signIn(token: info.token)
        } catch {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("签到失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }
        if signEnv.session || signEnv.errno == Self.errnoSession {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("登录已过期，请重新登录", kind: .sessionExpired)
        }
        let sign = Self.signOutcome(signEnv)
        if sign.errno != 0 && sign.errno != 1 && !sign.already {
            onStep?("checkin", .failed)
            let code = sign.errno.map { String($0) } ?? "?"
            let text = sign.message.isEmpty ? "签到失败（errno \(code)）" : sign.message
            return PlatformRunResult.failure(text, kind: .serverChanged)
        }

        // 签到了之后才去领签到积分。任务列表读不到不影响「签到成功」这个结论。
        onStep?("checkin", .running)
        var fetchFailed = false
        var tasks: Self.TaskList?
        do {
            tasks = try await Self.fetchTaskList(token: info.token)
        } catch {
            fetchFailed = true
        }
        var claimIncomplete = Self.claimIncomplete(tasks: tasks, fetchFailed: fetchFailed)

        var claimed: Int64?
        if let list = tasks, list.errno == 0, let task = list.checkTask, task.status == 2 {
            do {
                let claim = try await Self.claimReward(token: info.token, taskId: Self.checkinTaskId)
                if claim.session || claim.errno == Self.errnoSession {
                    onStep?("checkin", .failed)
                    return PlatformRunResult.failure("登录已过期，请重新登录", kind: .sessionExpired)
                }
                if claim.ok || Self.claimedWords.contains(where: { claim.message.contains($0) }) {
                    claimed = task.credits
                } else {
                    // 签到成功但积分没领到：不算整次失败，摘要里说明，下次执行会再试。
                    claimIncomplete = true
                }
            } catch {
                claimIncomplete = true
            }
        }

        let points = claimed ?? sign.points
        let days = sign.days ?? tasks?.days
        let rewards = Self.rewards(points: points, days: days)
        let summary = Self.summary(sign: sign, points: points, days: days, claimIncomplete: claimIncomplete)

        onStep?("checkin", .done)
        LogStore.info("zaimanhua", summary)
        return PlatformRunResult(
            success: true,
            summary: summary,
            tasks: ["checkin": .finish],
            rewards: rewards,
            labels: [:],
            balance: nil,
            error: nil,
            refreshedCookies: nil,
            // 积分没领到只是「待核对」，签到本身是成功的，归 `verify` 类，不报失败。
            verifyNotes: claimIncomplete ? ["签到积分"] : []
        )
    }

    /// 任务列表拉取失败，或接口 errno 非 0（包含「任务列表里没有可用任务」以外的服务端错误），
    /// 都不能当成「没有待领积分」而静默通过，要标成签到积分待重试。
    static func claimIncomplete(tasks: TaskList?, fetchFailed: Bool) -> Bool {
        if fetchFailed { return true }
        guard let tasks else { return false }
        guard let errno = tasks.errno else { return true }
        return errno != 0
    }

    /// 摘要文案：`再漫画 签到成功 · 积分 +5 · 连签 3 天`（纯逻辑，单测覆盖）。
    static func summary(sign: SignOutcome, points: Int64?, days: Int64?, claimIncomplete: Bool) -> String {
        var summary = "再漫画 " + (sign.already ? "今日已签到" : "签到成功")
        var bits: [String] = []
        if let points { bits.append("积分 +\(points)") }
        if let days { bits.append("连签 \(days) 天") }
        if claimIncomplete { bits.append("积分领取待重试") }
        if !bits.isEmpty { summary += " · " + bits.joined(separator: " · ") }
        return summary
    }

    /// 记进当天记录的奖励：签到本身记 1，积分与连签天数有才算。
    static func rewards(points: Int64?, days: Int64?) -> [String: Int64] {
        var rewards: [String: Int64] = ["signed": 1]
        if let points { rewards["points"] = points }
        if let days { rewards["days"] = days }
        return rewards
    }

    // MARK: - 小工具

    /// 取第一个非空、非 "null" 的字符串。
    static func firstNonEmpty(_ candidates: [String?]) -> String? {
        for candidate in candidates {
            guard let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, text.lowercased() != "null" else { continue }
            return text
        }
        return nil
    }

    static func firstJWT(in text: String) -> String? {
        let pattern = #"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let found = Range(match.range, in: text) else { return nil }
        return String(text[found])
    }

    /// Base64 解码文本；标准表与 URL 安全表都试，缺 padding 时先补齐。
    static func base64Text(_ raw: String) -> String? {
        var text = raw.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = text.count % 4
        if remainder > 0 { text += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: text, options: [.ignoreUnknownCharacters]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func dictionary(from text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// 数字字段：NSNumber 与字符串数字都认，`null` 返回 nil。
    static func intValue(_ raw: Any?) -> Int64? {
        guard let raw, !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber { return number.int64Value }
        if let text = raw as? String {
            return Int64(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    /// 字符串字段：`null`、空串、字面 "null" 都当没有。
    static func rawText(_ raw: Any?) -> String? {
        guard let raw, !(raw is NSNull) else { return nil }
        let text = String(describing: raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.lowercased() != "null" else { return nil }
        return text
    }
}

private extension Dictionary where Key == String, Value == Any {
    func rawString(_ key: String) -> String? {
        ZaimanhuaDriver.rawText(self[key])
    }
}

// MARK: - 失败分类

extension ZaimanhuaDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。
    /// 再漫画的过期只认 `errno 99` 与失效文案；断网 / 5xx 一律不判过期。
    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? ZaimanhuaError {
            switch e {
            case .message: return .unknown
            }
        }
        return FailureKind.from(error)
    }
}
