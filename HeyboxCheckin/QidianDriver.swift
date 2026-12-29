import Foundation
import CryptoKit
import CommonCrypto

/// 起点读书协议层：照上游 `QidianClient.kt` / `QidianCredentials.kt` 1:1 搬。
///
/// 起点没有可用的网页签到入口，签到只在 App 的福利中心里，接口是
/// `h5.if.qidian.com/argus/api`，请求必须带 `SDKSign` 请求头，Cookie 里要有
/// `QDInfo`、`ywkey`、`ywguid`。四项都从起点 App 抓一次包得到：
/// `QDInfo` / `SDKSign` 是 3DES-CBC 加密的 `|` 分段串，每次请求只需在本地刷新
/// 「时间戳 + Hash(URL)」重新加密，不用重复抓包；`ywkey` 会过期，过期后要重新抓。
///
/// 只做每日签到与签到详情，不碰宝箱、广告、游戏中心等福利任务。
/// 上游 2026-12-27 按公开实现整理，**尚未用真实账号验证**；首次真机执行以日志里的
/// `Result` / `Message` 为准，未验证前不宣称已支持。
struct QidianDriver: PlatformDriver {

    static let platform: PlatformKind = .qidian

    static let api = "https://h5.if.qidian.com/argus/api"

    /// QDInfo 的 DES-EDE3-CBC 密钥与 IV（固定协议常量）。
    static let qdInfoPass = "0821CAAD409B84020821CAAD"
    static let qdInfoIV = "00000000"
    /// SDKSign 的 DES-EDE3-CBC 密钥与 IV。
    static let sdkSignPass = "8YV#U2Butm,VutR2B_W[*}6t"
    static let sdkSignIV = "01234567"

    /// 签名证书串的 MD5，SDKSign 第 9 段固定放它（本实现只替换时间戳与 Hash(URL)，这一段原样保留）。
    static let signaturesHash = "f189adc92b816b3e9da29ea304d4a7e4"

    /// QDInfo 解密后的分段下标（0 起）。
    static let qdInfoAppVersion = 1
    static let qdInfoAndroid = 5
    static let qdInfoDevice = 7
    static let qdInfoVersionCode = 8
    static let qdInfoSource = 9
    static let qdInfoTimestamp = 12
    /// SDKSign 解密后的分段下标（0 起）。
    static let sdkSignTimestamp = 1
    static let sdkSignHashURL = 7

    static let sessionWords = [
        "未登录", "请先登录", "登录已过期", "登录过期", "登录失效", "重新登录", "token失效",
    ]

    // MARK: - 凭据解析（三种粘贴形态）

    /// 支持：抓包工具导出的 cURL（`-H 'Cookie: …'`、`-H 'SDKSign: …'`、`-b '…'`）、
    /// 纯请求头文本（每行 `Name: Value`）、直接一行 Cookie。
    /// 起点的 `SDKSign` 是请求头、不在 Cookie 里，所以不能只复用通用 Cookie 解析。
    static func parseCredentials(_ raw: String) -> [String: String] {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [:] }

        var headers: [String: String] = [:]
        for match in headerArgs(in: text) {
            addHeader(match, into: &headers)
        }
        for line in text.components(separatedBy: .newlines) {
            addHeader(line, into: &headers)
        }

        var cookies: [String: String] = [:]
        if let cookie = headers["cookie"] {
            parseCookieString(cookie, into: &cookies)
        }
        for match in cookieArgs(in: text) {
            parseCookieString(match, into: &cookies)
        }
        if cookies["QDInfo"] == nil {
            // 没有 `QDInfo=` 这个名字，就当用户直接粘了一整行 Cookie。
            parseCookieString(text, into: &cookies)
        }
        if let sign = headers["sdksign"]?.trimmingCharacters(in: .whitespaces), !sign.isEmpty {
            cookies["SDKSign"] = sign
        }
        return cookies.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// `-H 'X: y'` / `--header "X: y"`（兼容大写 -H 与单双引号）。
    private static func headerArgs(in text: String) -> [String] {
        matches(pattern: #"(?:-H|--header)\s+(['\"])(.*?)\1"#, in: text)
    }

    /// `-b 'k=v; k=v'` / `--cookie "…"`。
    private static func cookieArgs(in text: String) -> [String] {
        matches(pattern: #"(?:-b|--cookie)\s+(['\"])(.*?)\1"#, in: text)
    }

    private static func matches(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 2, let r = Range(match.range(at: 2), in: text) else { return nil }
            return String(text[r])
        }
    }

    private static func addHeader(_ line: String, into out: inout [String: String]) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let colon = trimmed.firstIndex(of: ":") else { return }
        let name = trimmed[trimmed.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        var value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !value.isEmpty else { return }
        // 头名只能是字母数字下划线横线，避免把整行 Cookie 误当请求头。
        guard name.range(of: #"^[a-z0-9_-]+$"#, options: .regularExpression) != nil else { return }
        if value.hasPrefix("\"") || value.hasPrefix("'") { value = String(value.dropFirst()) }
        if value.hasSuffix("\"") || value.hasSuffix("'") { value = String(value.dropLast()) }
        guard name == "cookie" || name == "sdksign" else { return }
        if name == "cookie", let existing = out["cookie"], !existing.isEmpty {
            out["cookie"] = existing + "; " + value
        } else {
            out[name] = value
        }
    }

    private static func parseCookieString(_ raw: String, into out: inout [String: String]) {
        for part in raw.components(separatedBy: ";") {
            let item = part.trimmingCharacters(in: .whitespaces)
            guard let eq = item.firstIndex(of: "=") else { continue }
            let name = item[item.startIndex..<eq].trimmingCharacters(in: .whitespaces)
            var value = item[item.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") { value = String(value.dropFirst()) }
            if value.hasSuffix("\"") { value = String(value.dropLast()) }
            guard !name.isEmpty, !value.isEmpty else { continue }
            out[name] = value
        }
    }

    // MARK: - 登录信息

    struct LoginInfo {
        var qdInfo: String
        var sdkSign: String
        var ywkey: String
        var ywguid: String
    }

    /// 校验并解析四项凭据：先把 QDInfo / SDKSign 各解密一次，
    /// 粘贴少了、粘错了、复制截断了都在这里直接判无效，不必等签到请求才报「签名错误」。
    static func loginInfo(_ cookies: [String: String]) -> LoginInfo? {
        guard let qd = cookies["QDInfo"]?.trimmingCharacters(in: .whitespaces), !qd.isEmpty,
              let sdk = cookies["SDKSign"]?.trimmingCharacters(in: .whitespaces), !sdk.isEmpty,
              let ywkey = cookies["ywkey"]?.trimmingCharacters(in: .whitespaces), !ywkey.isEmpty,
              let ywguid = cookies["ywguid"]?.trimmingCharacters(in: .whitespaces), !ywguid.isEmpty
        else { return nil }
        let info = LoginInfo(qdInfo: qd, sdkSign: sdk, ywkey: ywkey, ywguid: ywguid)
        return SignContext(info) == nil ? nil : info
    }

    // MARK: - 签名

    /// 一次签名的上下文。QDInfo / SDKSign 解密出来都是 `|` 分段，每次请求只改两处：
    /// 两段里的时间戳换成当前毫秒、SDKSign 的 Hash(URL) 换成请求 query 的 MD5，
    /// 然后按 3DES-CBC 重新加密：QDInfo 直接 Base64，SDKSign 每 60 个字符插一个空格。
    struct SignContext {

        private var qdInfo: [String]
        private var sdkSign: [String]

        init?(_ info: LoginInfo) {
            let sdkCleaned = info.sdkSign.components(separatedBy: .whitespaces).joined()
            guard let qdPlain = QidianDriver.decrypt(info.qdInfo, key: QidianDriver.qdInfoPass, iv: QidianDriver.qdInfoIV),
                  let sdkPlain = QidianDriver.decrypt(sdkCleaned, key: QidianDriver.sdkSignPass, iv: QidianDriver.sdkSignIV)
            else { return nil }
            let qd = qdPlain.components(separatedBy: "|")
            let sdk = sdkPlain.components(separatedBy: "|")
            guard qd.count > QidianDriver.qdInfoTimestamp, sdk.count > QidianDriver.sdkSignHashURL else { return nil }
            self.qdInfo = qd
            self.sdkSign = sdk
        }

        mutating func sign(_ url: String) -> (qdInfo: String, sdkSign: String)? {
            let timestamp = String(Int64(Date().timeIntervalSince1970 * 1000))
            qdInfo[QidianDriver.qdInfoTimestamp] = timestamp
            sdkSign[QidianDriver.sdkSignTimestamp] = timestamp
            sdkSign[QidianDriver.sdkSignHashURL] = QidianDriver.md5(QidianDriver.normParams(url))
            guard let qd = QidianDriver.encrypt(qdInfo.joined(separator: "|"), key: QidianDriver.qdInfoPass, iv: QidianDriver.qdInfoIV),
                  let sdk = QidianDriver.encrypt(sdkSign.joined(separator: "|"), key: QidianDriver.sdkSignPass, iv: QidianDriver.sdkSignIV)
            else { return nil }
            // 每 60 个字符插一个空格，服务端按空格拆开再解码。
            let spaced = stride(from: 0, to: sdk.count, by: 60).map { offset -> String in
                let start = sdk.index(sdk.startIndex, offsetBy: offset)
                let end = sdk.index(start, offsetBy: min(60, sdk.distance(from: start, to: sdk.endIndex)))
                return String(sdk[start..<end])
            }.joined(separator: " ")
            return (qd, spaced)
        }

        var userAgent: String {
            func segment(_ index: Int, _ fallback: String) -> String {
                guard index < qdInfo.count else { return fallback }
                let value = qdInfo[index].trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? fallback : value
            }
            let version = segment(QidianDriver.qdInfoAppVersion, "7.9.486")
            let android = segment(QidianDriver.qdInfoAndroid, "13")
            let device = segment(QidianDriver.qdInfoDevice, "2106118C")
            let code = segment(QidianDriver.qdInfoVersionCode, "1656")
            let source = segment(QidianDriver.qdInfoSource, "1002140")
            return "Mozilla/5.0 (Linux; Android \(android); \(device) Build/UKQ1.231207.002; wv) "
                + "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/129.0.6668.100 "
                + "Mobile Safari/537.36 QDJSSDK/1.0  QDNightStyle_1  "
                + "QDReaderAndroid/\(version)/\(code)/\(source)/Xiaomi/QDShowNativeLoading"
        }
    }

    /// 与 qdapi 的 normParams 一致：只取 query，key 小写、value 再编码，排序后拼回去。
    static func normParams(_ url: String) -> String {
        guard let question = url.firstIndex(of: "?") else { return "" }
        let query = String(url[url.index(after: question)...])
        guard !query.isEmpty else { return "" }
        return query.components(separatedBy: "&").map { part -> String in
            guard let eq = part.firstIndex(of: "=") else { return part.lowercased() + "=" }
            let key = part[part.startIndex..<eq].lowercased()
            let raw = String(part[part.index(after: eq)...])
            let value = raw.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? raw
            return "\(key)=\(value)"
        }.sorted().joined(separator: "&")
    }

    static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 3DES

    static func encrypt(_ plain: String, key: String, iv: String) -> String? {
        guard let out = des3(Data(plain.utf8), key: key, iv: iv, decrypt: false) else { return nil }
        return out.base64EncodedString()
    }

    static func decrypt(_ encoded: String, key: String, iv: String) -> String? {
        let cleaned = encoded.components(separatedBy: .whitespacesAndNewlines).joined()
        guard let data = Data(base64Encoded: cleaned) else { return nil }
        guard let out = des3(data, key: key, iv: iv, decrypt: true) else { return nil }
        return String(data: out, encoding: .utf8)
    }

    private static func des3(_ input: Data, key: String, iv: String, decrypt: Bool) -> Data? {
        let keyData = Data(key.utf8)
        let ivData = Data(iv.utf8)
        guard keyData.count == kCCKeySize3DES, ivData.count == kCCBlockSize3DES else { return nil }
        let capacity = input.count + kCCBlockSize3DES
        var output = Data(count: capacity)
        var moved = 0
        let status = output.withUnsafeMutableBytes { (outPtr: UnsafeMutableRawBufferPointer) -> CCCryptorStatus in
            keyData.withUnsafeBytes { keyPtr in
                ivData.withUnsafeBytes { ivPtr in
                    input.withUnsafeBytes { inPtr in
                        CCCrypt(
                            CCOperation(decrypt ? kCCDecrypt : kCCEncrypt),
                            CCAlgorithm(kCCAlgorithm3DES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, keyData.count,
                            ivPtr.baseAddress,
                            inPtr.baseAddress, input.count,
                            outPtr.baseAddress, capacity,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.prefix(moved)
    }

    // MARK: - 请求

    static func headers(_ info: LoginInfo, context: SignContext, qdInfo: String, sdkSign: String) -> [String: String] {
        [
            "SDKSign": sdkSign,
            "User-Agent": context.userAgent,
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "zh-CN,zh;q=0.9",
            "Cookie": "ywkey=\(info.ywkey);ywguid=\(info.ywguid);QDInfo=\(qdInfo)",
        ]
    }

    private static func signedRequest(_ info: LoginInfo, url: String, post: Bool) async throws -> [String: Any] {
        guard var context = SignContext(info), let (qdInfo, sdkSign) = context.sign(url) else {
            throw PlatformError.message("起点签名失败：凭据里的 QDInfo / SDKSign 解不开")
        }
        let headers = headers(info, context: context, qdInfo: qdInfo, sdkSign: sdkSign)
        let response: PlatformHTTP.Response
        if post {
            response = try await PlatformHTTP.postForm(url, form: [:], cookies: [:], headers: headers)
        } else {
            response = try await PlatformHTTP.get(url, cookies: [:], headers: headers)
        }
        switch response.status {
        case 200...299:
            break
        case 401, 403:
            throw QidianError.session
        case 429:
            throw QidianError.limited
        case 500...:
            throw QidianError.server
        default:
            throw QidianError.server
        }
        guard let json = response.json else { throw QidianError.server }
        return json
    }

    enum QidianError: LocalizedError {
        case session
        case limited
        case server
        case message(String)

        var errorDescription: String? {
            switch self {
            case .session: return "起点读书登录已过期，请重新粘贴四项凭据"
            case .limited: return "起点请求太频繁，过会儿再试"
            case .server: return "起点返回的不是预期内容（接口可能改版）"
            case .message(let text): return text
            }
        }
    }

    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? QidianError {
            switch e {
            case .session: return .sessionExpired
            case .limited: return .rateLimited
            case .server: return .serverChanged
            case .message: return .unknown
            }
        }
        return FailureKind.from(error)
    }

    // MARK: - 报文解析

    static func result(_ json: [String: Any]) -> Int? {
        for key in ["Result", "result"] {
            if let value = json[key] as? NSNumber { return value.intValue }
            if let value = json[key] as? String, let n = Int(value.trimmingCharacters(in: .whitespaces)) { return n }
        }
        return nil
    }

    static func message(_ json: [String: Any]) -> String {
        for key in ["Message", "message"] {
            if let value = json[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return ""
    }

    static func data(_ json: [String: Any]) -> [String: Any]? {
        (json["Data"] as? [String: Any]) ?? (json["data"] as? [String: Any])
    }

    static func isSessionMessage(_ json: [String: Any]) -> Bool {
        let text = message(json)
        return sessionWords.contains { text.contains($0) }
    }

    static func intValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func longValue(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    static func stringValue(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }
        return trimmed
    }

    // MARK: - 账号资料

    /// 主页面拿昵称（`Guid`），`getlogininfo` 拿稳定账号 id（`UserId`）。
    static func profile(_ cookies: [String: String]) async -> (accountId: String, name: String?)? {
        guard let info = loginInfo(cookies) else { return nil }
        var nickname: String?
        var guid: String?
        if let page = try? await signedRequest(info, url: "\(api)/v2/video/adv/mainPage", post: false) {
            let data = data(page)
            nickname = stringValue(data?["NickName"]) ?? stringValue(data?["nickName"])
            guid = stringValue(data?["Guid"]) ?? stringValue(data?["guid"])
        }
        var userId: String?
        var loginName: String?
        if let login = try? await signedRequest(info, url: "\(api)/v1/user/getlogininfo", post: false),
           result(login) == 0, let data = data(login) {
            userId = stringValue(data["UserId"]) ?? stringValue(data["userId"])
            loginName = stringValue(data["NickName"]) ?? stringValue(data["nickName"])
        }
        let accountId = [userId, guid].compactMap { $0 }.first { !$0.isEmpty && $0 != "0" }
        guard let accountId else { return nil }
        return (accountId, nickname ?? loginName)
    }

    // MARK: - 探测

    static func probeOutcome(_ cookies: [String: String]) async -> ProbeOutcome {
        guard let info = loginInfo(cookies) else {
            return ProbeOutcome(.expired)
        }
        do {
            let json = try await signedRequest(info, url: "\(api)/v2/video/adv/mainPage", post: false)
            if isSessionMessage(json) { return ProbeOutcome(.expired) }
            if result(json) == 0 { return ProbeOutcome(.ok) }
            return ProbeOutcome(.failed(message(json).isEmpty ? "读取福利中心失败" : message(json)))
        } catch {
            if failureKind(error) == .sessionExpired { return ProbeOutcome(.expired) }
            return ProbeOutcome(.failed(error.localizedDescription))
        }
    }

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        await probeOutcome(cookies).status
    }

    // MARK: - 签到

    struct Detail {
        var result: Int?
        var message: String
        var sessionMessage: Bool
        var todayStatus: Int?
        var weekSigned: Int?
        var balance: Int64?
        var fragments: Int64?
    }

    static func checkinDetail(_ info: LoginInfo) async throws -> Detail {
        let json = try await signedRequest(info, url: "\(api)/v2/checkin/detail", post: false)
        let data = data(json)
        let week = (data?["CheckInInfoOfCurrentWeek"] as? [[String: Any]])
            ?? (data?["checkInInfoOfCurrentWeek"] as? [[String: Any]])
        let weekSigned: Int? = week.map { items in
            items.reduce(0) { partial, item in
                let status = intValue(item["CheckInStatus"]) ?? intValue(item["checkInStatus"]) ?? 0
                return partial + (status != 0 ? 1 : 0)
            }
        }
        return Detail(
            result: result(json),
            message: message(json),
            sessionMessage: isSessionMessage(json),
            todayStatus: intValue(data?["TodayCheckInStatus"]) ?? intValue(data?["todayCheckInStatus"]),
            weekSigned: weekSigned,
            balance: longValue(data?["Balance"]) ?? longValue(data?["balance"]),
            fragments: longValue(data?["ChapterFragmentBalance"]) ?? longValue(data?["chapterFragmentBalance"])
        )
    }

    struct SignResult {
        var result: Int?
        var message: String
        var sessionMessage: Bool
        var days: Int64?
        var rewardNames: [String]
        var risk: Bool
    }

    static func checkIn(_ info: LoginInfo) async throws -> SignResult {
        let json = try await signedRequest(info, url: "\(api)/v2/checkin/checkin", post: true)
        let data = data(json)
        let risk = (data?["RiskConf"] as? [String: Any]) ?? (data?["riskConf"] as? [String: Any])
        let riskTriggered: Bool = {
            guard let risk else { return false }
            let ban = intValue(risk["BanId"]) ?? 0
            let captcha = intValue(risk["CaptchaType"]) ?? 0
            let gt = stringValue(risk["Gt"]) ?? ""
            return ban != 0 || captcha != 0 || !gt.isEmpty
        }()
        var rewards: [String] = []
        for item in (data?["Rewards"] as? [[String: Any]]) ?? (data?["rewards"] as? [[String: Any]]) ?? [] {
            if let name = stringValue(item["RewardName"]) ?? stringValue(item["RewardSimpleName"]) {
                rewards.append(name)
            }
        }
        return SignResult(
            result: result(json),
            message: message(json),
            sessionMessage: isSessionMessage(json),
            days: longValue(data?["NoBrokenTime"]) ?? longValue(data?["noBrokenTime"]),
            rewardNames: rewards,
            risk: riskTriggered
        )
    }

    // MARK: - 日常

    func generateQR() async throws -> (url: String, key: String) {
        throw PlatformError.message("起点读书只能粘贴抓包凭据，不出二维码")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw PlatformError.message("起点读书只能粘贴抓包凭据，不出二维码")
    }

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        guard let info = Self.loginInfo(account.cookies) else {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("起点读书凭据不完整，请重新粘贴四项凭据", kind: .sessionExpired)
        }
        LogStore.info("qidian", "开始执行：\(LogStore.maskId(account.accountId))")

        onStep?("checkin", .running)
        let before: Self.Detail
        do {
            before = try await Self.checkinDetail(info)
        } catch {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure(
                "读取签到状态失败：\(error.localizedDescription)",
                kind: Self.failureKind(error)
            )
        }
        if before.sessionMessage {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("起点读书登录已过期，请重新粘贴四项凭据", kind: .sessionExpired)
        }
        if before.result != 0 {
            onStep?("checkin", .failed)
            let text = before.message.isEmpty ? "读取签到状态失败（Result \(before.result.map(String.init) ?? "?")）" : before.message
            return PlatformRunResult.failure(text, kind: .unknown)
        }

        let already = (before.todayStatus ?? 0) != 0
        var sign: Self.SignResult?
        if !already {
            do {
                sign = try await Self.checkIn(info)
            } catch {
                onStep?("checkin", .failed)
                return PlatformRunResult.failure("签到失败：\(error.localizedDescription)", kind: Self.failureKind(error))
            }
            guard let sign else {
                onStep?("checkin", .failed)
                return PlatformRunResult.failure("签到失败", kind: .unknown)
            }
            if sign.sessionMessage {
                onStep?("checkin", .failed)
                return PlatformRunResult.failure("起点读书登录已过期，请重新粘贴四项凭据", kind: .sessionExpired)
            }
            if sign.risk {
                onStep?("checkin", .failed)
                LogStore.warn("qidian", "签到被风控拦截")
                TaskPauseStore.pauseUntilEndOfDay(
                    account: account.id, slot: "checkin",
                    reason: "被风控拦截",
                    guidance: "需要在起点 App 里手动过一次验证码；手动点「执行」仍可试一次"
                )
                let message = "起点读书 签到被风控拦截：需要在起点 App 里手动过一次验证码"
                // 保留 .paused 让详情页标「暂停中」、开关置灰、不与已完成混淆；errorKind 仍走 .riskBlocked
                // 让 notePause 同时记 RiskGuard 账号级暂停。
                return PlatformRunResult(
                    success: false,
                    summary: message,
                    tasks: ["checkin": .paused],
                    error: message,
                    errorKind: .riskBlocked
                )
            }
            if sign.result != 0 {
                onStep?("checkin", .failed)
                let text = sign.message.isEmpty ? "签到失败（Result \(sign.result.map(String.init) ?? "?"))" : sign.message
                return PlatformRunResult.failure("起点读书 \(text)", kind: .unknown)
            }
        }

        // 签到已成功；详情只是补充信息，读不到不把整次记成失败。
        var after: Self.Detail?
        var detailIncomplete = false
        do {
            let detail = try await Self.checkinDetail(info)
            if detail.sessionMessage {
                // 刚签成功就掉登录的可能性极低，按详情缺失处理，不翻成功为失败。
                detailIncomplete = true
            } else if detail.result != 0 {
                detailIncomplete = true
            } else {
                after = detail
            }
        } catch {
            detailIncomplete = true
        }

        let days = sign?.days
        let week = after?.weekSigned ?? before.weekSigned
        let balance = after?.balance ?? before.balance
        let fragments = after?.fragments ?? before.fragments
        let rewardText = sign?.rewardNames.prefix(2).joined(separator: " · ")

        var bits: [String] = []
        if already { bits.append("今日已签到") } else { bits.append("签到成功") }
        if let days, days > 0 { bits.append("连签 \(days) 天") }
        if !already, let rewardText, !rewardText.isEmpty { bits.append(rewardText) }
        if let week { bits.append("本周 \(week)/7 天") }
        if detailIncomplete { bits.append("（签到详情暂未读到）") }

        var rewards: [String: Int64] = ["signed": 1]
        if let days { rewards["days"] = days }
        if let week { rewards["week"] = Int64(week) }
        if let fragments { rewards["fragments"] = fragments }

        onStep?("checkin", .done)
        TaskPauseStore.clear(account: account.id, slot: "checkin")
        return PlatformRunResult(
            success: true,
            summary: bits.joined(separator: " · "),
            tasks: ["checkin": .finish],
            rewards: rewards,
            labels: [:],
            // 起点余额「点币」的单位上游也没写清，0.25.0 不展示（豆沙包拍板）。
            balance: nil
        )
    }
}
