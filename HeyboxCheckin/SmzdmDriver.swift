import Foundation
import CryptoKit
import CommonCrypto

/// 什么值得买协议层：照上游 `SmzdmClient.kt` 搬。
///
/// 网页登录只拿一枚 `sess`；签到走 App 原生接口，表单按字母序 + 固定盐做 MD5 大写签名，
/// `sk` 是 `DES-ECB(userId + deviceId)` 的 Base64。设备串按账号确定性派生，跨运行固定。
struct SmzdmDriver: PlatformDriver {

    static let platform: PlatformKind = .smzdm

    static let api = "https://user-api.smzdm.com"
    static let web = "https://zhiyou.smzdm.com"
    static let serverTimeURL = "https://app-api.smzdm.com/get_server_time"

    static let appVersion = "11.1.98"
    static let appVersionRev = "1198"
    static let signKey = "apr1$AwP!wRRT$gJ/q.X24poeBInlUJC"
    static let skKey = "geZm53XAspb02exN"

    static let appUA = "smzdm_android_V11.1.98 rv:1198 (Redmi Note 3;Android10.0;zh)smzdmapp"
    static let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static let deviceAlphabet = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
    static let deviceSalt = "smzdm_script_device_v1"

    static let alreadyWords = ["已签到", "今日已签", "已经签到", "请勿重复"]
    /// 只认明确的登录失效文案：「登录」两个字单独出现不算（风控提示里也会出现）。
    static let sessionWords = ["请先登录", "请登录", "登录已过期", "登录已失效", "登录失效", "未登录", "重新登录"]

    struct Profile {
        var userId: String
        var name: String?
        var cookies: [String: String]
    }

    enum ProfileState {
        case ok(Profile)
        case invalid
        case unavailable(String)
    }

    // MARK: - 登录能力

    func generateQR() async throws -> (url: String, key: String) {
        throw PlatformError.message("什么值得买只支持网页登录")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw PlatformError.message("什么值得买只支持网页登录")
    }

    // MARK: - 标识

    /// 账号 id：Cookie 里的 `smzdm_id`，或网页 `user` 里那串数字；两者都没有就退回 sess 哈希。
    static func accountId(for cookies: [String: String]) -> String? {
        if let id = knownUserId(cookies) { return id }
        if let sess = cookies["sess"], !sess.isEmpty {
            return AccountHash.short("smzdm:\(sess)")
        }
        return nil
    }

    static func validUserId(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        guard text.count >= 3, text != "0", text.allSatisfy({ $0.isNumber }) else { return nil }
        return text
    }

    /// 网页 Cookie 里的 `user` 有时是「数字|…」，可能还经过 URL 编码。
    static func userId(fromUserCookie cookies: [String: String]) -> String? {
        guard let raw = cookies["user"], !raw.isEmpty else { return nil }
        let decoded = raw.removingPercentEncoding ?? raw
        if let range = decoded.range(of: "[0-9]{3,}", options: .regularExpression) {
            return validUserId(String(decoded[range]))
        }
        return nil
    }

    static func knownUserId(_ cookies: [String: String]) -> String? {
        validUserId(cookies["smzdm_id"]) ?? userId(fromUserCookie: cookies)
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        guard account.cookies["sess"]?.isEmpty == false else {
            return PlatformRunResult.failure("什么值得买登录已过期，请重新登录", kind: .sessionExpired)
        }
        onStep?("checkin", .running)
        // 签名里的 time 要跟服务器对上，先问一次服务器时间（取不到就退回本机）。
        await Self.refreshServerClock()

        var baseCookies = account.cookies
        let userId: String
        if let known = Self.knownUserId(account.cookies) {
            userId = known
        } else {
            switch await Self.profileState(account.cookies) {
            case .ok(let profile):
                userId = profile.userId
                baseCookies = profile.cookies
            case .invalid:
                onStep?("checkin", .failed)
                return PlatformRunResult.failure("什么值得买登录已过期，请重新登录", kind: .sessionExpired)
            case .unavailable(let message):
                onStep?("checkin", .failed)
                return PlatformRunResult.failure("读取账号失败：\(message.isEmpty ? "请稍后重试" : message)", kind: .serverChanged)
            }
        }

        let deviceId = Self.deviceId(userId: userId)
        let sk = Self.makeSk(userId: userId, deviceId: deviceId)
        let jar = Self.appCookies(baseCookies, userId: userId)

        let response: PlatformHTTP.Response
        do {
            response = try await Self.post(
                "/checkin",
                jar: jar,
                extra: ["sk": sk, "captcha": "", "touchstone_event": ""]
            )
        } catch {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("签到失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }
        LogStore.info("smzdm", "/checkin → HTTP \(response.status)")

        if response.status == 401 || response.status == 403
            || Self.isSession(JsonText.string(response.json ?? [:], "error_msg")) {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("什么值得买登录已过期，请重新登录", kind: .sessionExpired)
        }
        if response.status == 429 {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("请求太频繁，稍后自动重试", kind: .rateLimited)
        }
        guard let json = response.json else {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("什么值得买返回了无法解析的内容", kind: .serverChanged)
        }

        let code = JsonText.string(json, "error_code") ?? ""
        let message = JsonText.string(json, "error_msg") ?? ""
        let already = Self.alreadyWords.contains { message.contains($0) }
        if code != "0", !already {
            onStep?("checkin", .failed)
            if Self.isSession(message) {
                return PlatformRunResult.failure("什么值得买登录已过期，请重新登录", kind: .sessionExpired)
            }
            return PlatformRunResult.failure(message.isEmpty ? "签到失败（code \(code)）" : message, kind: .serverChanged)
        }

        let data = json["data"] as? [String: Any] ?? [:]
        let days = JsonText.int(data, "daily_num")
        let add = JsonText.int(data, "cpadd") ?? JsonText.int(data, "add_point") ?? 0
        let points = JsonText.int(data, "cpoints")
        let hasGold = data["cgold"] != nil || data["gold"] != nil
        let gold = JsonText.int(data, "cgold") ?? JsonText.int(data, "gold") ?? 0
        let silver = JsonText.int(data, "pre_re_silver")
        let cards = JsonText.int(data, "cards")

        var summary = "什么值得买 今日已签到"
        if !already {
            summary = "什么值得买 签到成功"
            var bits: [String] = []
            if add > 0 { bits.append("积分 +\(add)") }
            if let days, days > 0 { bits.append("连签 \(days) 天") }
            if !bits.isEmpty { summary += " · " + bits.joined(separator: " · ") }
        }

        var rewards: [String: Int64] = ["signed": 1]
        if let days, days > 0 { rewards["days"] = days }
        if add > 0 { rewards["points_add"] = add }
        if let points, points >= 0 { rewards["points"] = points }
        if hasGold { rewards["gold"] = gold }
        if let silver, silver >= 0 { rewards["silver"] = silver }
        if let cards, cards >= 0 { rewards["cards"] = cards }

        var refreshed: [String: String]?
        if !response.cookies.isEmpty {
            var merged = baseCookies
            for (key, value) in response.cookies { merged[key] = value }
            merged["smzdm_id"] = userId
            refreshed = merged
        }

        onStep?("checkin", .done)
        LogStore.info("smzdm", "签到结果：\(summary)")
        return PlatformRunResult(success: true,
                                 summary: summary,
                                 tasks: ["checkin": .finish],
                                 rewards: rewards,
                                 labels: [:],
                                 balance: hasGold ? gold : nil,
                                 error: nil,
                                 refreshedCookies: refreshed)
    }

    // MARK: - 探测

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        switch await profileState(cookies) {
        case .ok: return .ok
        case .invalid: return .expired
        case .unavailable(let message): return .failed(message)
        }
    }

    /// 登录态三态：凭据有效 / 凭据无效 / 暂时问不到（断网、5xx 都不算掉登录）。
    static func profileState(_ cookies: [String: String]) async -> ProfileState {
        guard cookies["sess"]?.isEmpty == false else { return .invalid }
        var jar = cookies.filter { !$0.value.isEmpty }
        var userId: String?
        var name: String?
        var vipMessage: String?
        var failure: String?

        do {
            let vip = try await post("/vip", jar: appCookies(jar, userId: ""), extra: [:])
            if !vip.cookies.isEmpty { for (key, value) in vip.cookies { jar[key] = value } }
            if let json = vip.json, (JsonText.rawString(json, "error_code") ?? "") == "0" {
                let base = (json["data"] as? [String: Any])?["base"] as? [String: Any] ?? [:]
                userId = validUserId(JsonText.rawString(json, "smzdm_id"))
                    ?? validUserId(JsonText.rawString(base, "user_smzdm_id"))
                name = JsonText.string(base, "display_name")
            } else if let json = vip.json {
                vipMessage = JsonText.string(json, "error_msg")
                if isSession(vipMessage) { return .invalid }
            }
        } catch {
            failure = error.localizedDescription
        }

        if userId == nil || name == nil {
            do {
                let timestamp = Int(Date().timeIntervalSince1970 * 1000)
                let response = try await PlatformHTTP.get(
                    "\(web)/user/info/jsonp_get_current?_=\(timestamp)",
                    cookies: jar,
                    headers: ["User-Agent": webUA, "Referer": "\(web)/user/", "Accept": "*/*"]
                )
                if let json = parseJsonp(response.body) {
                    let data = json["data"] as? [String: Any] ?? [:]
                    if userId == nil { userId = validUserId(JsonText.rawString(data, "smzdm_id")) }
                    if name == nil { name = JsonText.string(data, "nickname") }
                }
            } catch {
                if failure == nil { failure = error.localizedDescription }
            }
        }

        guard let id = userId else {
            if isSession(failure) { return .invalid }
            if let failure { return .unavailable(failure) }
            if let vipMessage, !vipMessage.isEmpty { return .unavailable(vipMessage) }
            return .invalid
        }
        jar["smzdm_id"] = id
        return .ok(Profile(userId: id, name: name, cookies: jar))
    }

    // MARK: - 请求

    /// App 接口统一带签名、`request_key` 与 App Cookie。
    /// `device_type` 在 App 里是空值但必须出现在 Cookie 里，所以这里手写 Cookie 头。
    static func post(
        _ endpoint: String,
        jar: [String: String],
        extra: [String: String]
    ) async throws -> PlatformHTTP.Response {
        var fields: [(String, String)] = [
            ("basic_v", "0"),
            ("f", "android"),
            ("time", String(signTimeMillis())),
            ("v", appVersion),
            ("weixin", "1"),
            ("token", jar["sess"] ?? ""),
        ]
        for key in extra.keys.sorted() {
            fields.append((key, extra[key] ?? ""))
        }
        var dict: [String: String] = [:]
        for (key, value) in fields { dict[key] = value }
        dict["sign"] = sign(dict)

        var header = jar.filter { !$0.value.isEmpty }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
        if !header.isEmpty { header += "; " }
        header += "device_type="

        var headers: [String: String] = [
            "User-Agent": appUA,
            "Accept": "*/*",
            "request_key": requestKey(),
        ]
        if !header.isEmpty { headers["Cookie"] = header }
        return try await PlatformHTTP.postForm(
            api + endpoint,
            form: dict,
            cookies: [:],
            headers: headers
        )
    }

    /// App 的 sign：字段按字母序、去掉空值、值里去掉空格，拼上固定盐取 MD5 大写。
    static func sign(_ fields: [String: String], key: String = signKey) -> String {
        let payload = fields.keys.sorted().compactMap { field -> String? in
            let value = (fields[field] ?? "").replacingOccurrences(of: " ", with: "")
            return value.isEmpty ? nil : "\(field)=\(value)"
        }.joined(separator: "&") + "&key=\(key)"
        return md5Hex(payload).uppercased()
    }

    /// 签名时间：优先用服务器 `Date` 头（缓存 5 分钟），过期或取不到退回本机时间，都对齐到秒。
    static func signTimeMillis() -> Int64 {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        clockLock.lock()
        let cached = serverClock
        clockLock.unlock()
        if let cached {
            let age = now - cached.local
            if age >= 0, age <= 5 * 60 * 1000 {
                return (cached.server + age) / 1000 * 1000
            }
        }
        return now / 1000 * 1000
    }

    /// 服务器时间只缓存一份 (server, local) 偏移：一次执行里所有请求共用一个时钟。
    private static let clockLock = NSLock()
    nonisolated(unsafe) private static var serverClock: (server: Int64, local: Int64)?
    nonisolated(unsafe) private static var clockRefreshing = false

    /// 主动问一次服务端时间（首次签名前调用）；缓存仍有效时不重复请求。
    static func refreshServerClock() async {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        clockLock.lock()
        if let cached = serverClock, now - cached.local >= 0, now - cached.local <= 5 * 60 * 1000 {
            clockLock.unlock()
            return
        }
        if clockRefreshing {
            clockLock.unlock()
            return
        }
        clockRefreshing = true
        clockLock.unlock()

        defer {
            clockLock.lock()
            clockRefreshing = false
            clockLock.unlock()
        }

        do {
            let response = try await PlatformHTTP.get(
                serverTimeURL,
                headers: ["User-Agent": appUA, "Accept": "*/*"]
            )
            let dateText = (response.headers["Date"] as? String)
                ?? (response.headers["date"] as? String)
            if let dateText, let date = httpDate(dateText) {
                let server = Int64(date.timeIntervalSince1970 * 1000)
                let local = Int64(Date().timeIntervalSince1970 * 1000)
                clockLock.lock()
                serverClock = (server, local)
                clockLock.unlock()
                LogStore.info("smzdm", "取到服务器时间 \(dateText)")
            }
        } catch {
            LogStore.warn("smzdm", "取服务器时间失败，退回本机时间：\(error.localizedDescription)")
        }
    }

    private static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }

    /// 8 位随机数 + 秒级时间戳，和 App 的 request_key 形状一致。
    static func requestKey() -> String {
        "\(Int.random(in: 10_000_000...99_999_999))\(signTimeMillis() / 1000)"
    }

    /// App 每次请求会重建一条 Cookie：缺的字段补上、过时的字段删掉，并把 `device_rid` 对齐到 `sk` 的设备段。
    static func appCookies(_ cookies: [String: String], userId: String) -> [String: String] {
        var jar: [String: String] = [:]
        for (name, value) in cookies where !value.isEmpty {
            jar[name] = value
                .replacingOccurrences(of: "iphone", with: "android")
                .replacingOccurrences(of: "iPhone", with: "Android")
        }
        jar["v"] = appVersion
        jar["device_smzdm_version_code"] = appVersionRev
        jar["device_system_version"] = "10.0"
        jar["apk_partner_name"] = "smzdm_download"
        jar["partner_name"] = "smzdm_download"
        jar["device_smzdm"] = "android"
        jar["f"] = "android"
        jar["basic_v"] = "0"
        jar.removeValue(forKey: "smzdm_version")
        jar.removeValue(forKey: "device_smzdm_version")
        jar.removeValue(forKey: "device_name")
        if !userId.isEmpty {
            jar["smzdm_id"] = userId
            jar["device_rid"] = md5Hex(deviceId(userId: userId))
        }
        return jar
    }

    // MARK: - 加密

    /// 32 位设备串：按账号确定性派生，跨运行固定。
    static func deviceId(userId: String) -> String {
        let digest = Array(SHA256.hash(data: Data("\(deviceSalt):\(userId)".utf8)))
        let alphabet = Array(deviceAlphabet)
        return String((0..<32).map { alphabet[Int(digest[$0]) % alphabet.count] })
    }

    /// `sk` = Base64(DES-ECB-PKCS7(userId + deviceId))。
    static func makeSk(userId: String, deviceId: String) -> String {
        let keyBytes = Array(skKey.utf8.prefix(8))
        let data = Array("\(userId)\(deviceId)".utf8)
        var out = [UInt8](repeating: 0, count: data.count + kCCBlockSizeDES)
        var moved = 0
        let status = keyBytes.withUnsafeBufferPointer { keyPtr -> CCCryptorStatus in
            data.withUnsafeBufferPointer { dataPtr in
                CCCrypt(CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmDES),
                        CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
                        keyPtr.baseAddress, kCCKeySizeDES,
                        nil,
                        dataPtr.baseAddress, data.count,
                        &out, out.count,
                        &moved)
            }
        }
        guard status == kCCSuccess else {
            LogStore.error("smzdm", "DES 加密失败 status=\(status)")
            return ""
        }
        return Data(out.prefix(moved)).base64EncodedString()
    }

    static func md5Hex(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    // MARK: - 杂项

    static func isSession(_ message: String?) -> Bool {
        guard let message, !message.isEmpty else { return false }
        return sessionWords.contains { message.contains($0) }
    }

    static func parseJsonp(_ text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else {
            return nil
        }
        let json = String(text[start...end])
        guard let data = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

/// 上游 `stringOrNull` 的口径：JSON null 不能变成字符串 "null"。
enum JsonText {
    static func rawString(_ json: [String: Any], _ key: String) -> String? {
        guard let raw = json[key], !(raw is NSNull) else { return nil }
        let text = String(describing: raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.lowercased() != "null" else { return nil }
        return text
    }

    static func string(_ json: [String: Any], _ key: String) -> String? {
        rawString(json, key)
    }

    static func int(_ json: [String: Any], _ key: String) -> Int64? {
        guard let raw = json[key], !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber { return number.int64Value }
        if let text = raw as? String { return Int64(text) }
        return nil
    }
}

// MARK: - 失败分类

extension SmzdmDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。只有 URL 层异常会被归成网络，其余不猜。
    static func failureKind(_ error: Error) -> FailureKind {
        FailureKind.from(error)
    }
}
