import Foundation
import UIKit

// MARK: - 配置

struct HeyboxDevice: Codable {
    var model: String
    var osVersion: String
    var widthDp: String = "360"
}

struct HeyboxSession: Codable {
    var heyboxId: String
    var pkey: String
    var deviceId: String
    var tokenId: String
}

struct HeyboxConfig: Codable {
    var session: HeyboxSession
    var device: HeyboxDevice
    var version: String = Sign.appVersion
    var build: String = Sign.appBuild
    var shaderVersion: String = Sign.shaderVersion

    /// 未登录阶段用的临时会话：heybox_id 为 -1、pkey 为空。
    /// osVersion 由调用方传入（UIDevice 只能在主线程访问）。
    static func pending(
        token: String,
        deviceId: String = UUID().uuidString,
        osVersion: String,
        model: String = "iPhone"
    ) -> HeyboxConfig {
        HeyboxConfig(
            session: HeyboxSession(heyboxId: "-1", pkey: "", deviceId: deviceId, tokenId: token),
            device: HeyboxDevice(model: model, osVersion: osVersion)
        )
    }
}

// MARK: - 错误

enum HeyboxError: LocalizedError {
    case http(Int, String)
    case api(endpoint: String, status: String, msg: String)
    case sessionExpired
    case deviceTokenInvalid
    case crypto(String)
    case input(String)
    case network(String)
    case response(String)

    var errorDescription: String? {
        switch self {
        case let .http(code, body):
            return "HTTP \(code)：\(body.prefix(120))"
        case let .api(_, status, msg):
            if status == "show_captcha" {
                return "小黑盒要求先做人机验证，这次短信没发出来。先用官方小黑盒 App 登录一次这个手机号，再回来点获取验证码；或过几分钟再试。"
            }
            if msg.contains("频繁") || msg.contains("次数") { return "请求过于频繁，稍后再试" }
            if msg.contains("验证码") && (msg.contains("过期") || msg.contains("失效")) {
                return "验证码已过期，请重新获取"
            }
            if msg.contains("验证码") { return "验证码不正确（\(msg)）" }
            return "接口错误（\(status)）：\(msg)"
        case .sessionExpired:
            return "登录已过期，请重新登录"
        case .deviceTokenInvalid:
            return "设备令牌失效，请重新登录"
        case let .crypto(m):
            return m
        case let .input(m):
            return m
        case let .network(m):
            return "网络错误：\(m)"
        case let .response(m):
            return "响应解析失败：\(m)"
        }
    }
}

// MARK: - 请求

struct PreparedRequest {
    let url: String
    let headers: [String: String]
    let body: String?
}

enum HTTPMethod: String {
    case get = "GET"
    case post = "POST"
}

// MARK: - 客户端

struct HeyboxClient {

    let config: HeyboxConfig

    static let nativeUA = "Mozilla/5.0 AppleWebKit/537.36 (KHTML, like Gecko) Chrome/41.0.2272.118 Safari/537.36 ApiMaxJia/1.0"

    /// 独立会话：不读写系统共享 Cookie 存储。之前用 URLSession.shared，服务端下发的
    /// Set-Cookie 会跨账号留在共享存储里，两个小黑盒账号可能串号。
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private func encode(_ pairs: [(String, String)]) -> String {
        pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: .heyboxQueryAllowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: .heyboxQueryAllowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    func prepareNative(
        endpoint: String,
        extra: [(String, String)] = [],
        body: [String: String]? = nil
    ) -> PreparedRequest {
        let now = Int64(Date().timeIntervalSince1970)
        let sign = Sign.nativeSignature(
            path: Sign.normalizePath(endpoint),
            timeSeconds: now,
            debugInfo: config.session.deviceId + config.session.heyboxId,
            osVersion: config.device.osVersion,
            version: config.version,
            shaderVersion: config.shaderVersion
        )

        var params: [(String, String)] = [
            ("heybox_id", config.session.heyboxId),
            ("imei", config.session.deviceId),
            ("device_info", config.device.model),
            ("os_type", "Android"),
            ("x_os_type", "Android"),
            ("x_client_type", "mobile"),
            ("os_version", config.device.osVersion),
            ("version", config.version),
            ("build", config.build),
            ("dw", config.device.widthDp),
            ("channel", "heybox"),
            ("x_app", "heybox"),
            ("time_zone", "Asia/Shanghai"),
        ]
        params.append(contentsOf: extra)
        params.append(("hkey", sign.hkey))
        params.append(("_time", sign.time))
        params.append(("nonce", sign.nonce))
        params.append(("_rnd", sign.rnd))

        var headers = [
            "User-Agent": Self.nativeUA,
            "Accept": "application/json",
            "Referer": "http://api.maxjia.com/",
            "Cookie": "pkey=\(config.session.pkey);x_xhh_tokenid=\(config.session.tokenId)",
        ]
        if body != nil {
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        }

        return PreparedRequest(
            url: "https://api.xiaoheihe.cn\(endpoint)?\(encode(params))",
            headers: headers,
            body: body.map { dict in encode(dict.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }) }
        )
    }

    func prepareWeb(
        endpoint: String,
        extra: [(String, String)] = [],
        host: String = "api.xiaoheihe.cn",
        body: [String: String]? = nil
    ) -> PreparedRequest {
        let sign = Sign.webSignature(path: endpoint)
        var params: [(String, String)] = [
            ("app", "heybox"),
            ("os_type", "web"),
            ("x_app", "heybox"),
            ("x_client_type", "web"),
            ("x_os_type", "Android"),
            ("x_client_version", config.version),
            ("version", "999.0.4"),
            ("heybox_id", config.session.heyboxId),
        ]
        params.append(contentsOf: extra)
        params.append(("hkey", sign.hkey))
        params.append(("_time", sign.time))
        params.append(("nonce", sign.nonce))

        var headers = [
            "User-Agent": "Mozilla/5.0 (Linux; Android \(config.device.osVersion); \(config.device.model); wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/143.0.7499.192 Mobile Safari/537.36",
            "Accept": "application/json, text/plain, */*",
            "Origin": "https://web.xiaoheihe.cn",
            "Referer": "https://web.xiaoheihe.cn/",
            "X-Requested-With": "com.max.xiaoheihe",
            "Cookie": "pkey=\(config.session.pkey);x_xhh_tokenid=\(config.session.tokenId);x_pkey=\(config.session.pkey);x_heybox_id=\(config.session.heyboxId)",
        ]
        if body != nil {
            headers["Content-Type"] = "application/x-www-form-urlencoded;charset=UTF-8"
        }

        return PreparedRequest(
            url: "https://\(host)\(endpoint)?\(encode(params))",
            headers: headers,
            body: body.map { dict in encode(dict.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }) }
        )
    }

    // MARK: 执行

    static func execute(_ request: PreparedRequest) async throws -> String {
        guard let url = URL(string: request.url) else {
            throw HeyboxError.network("URL 非法")
        }
        var req = URLRequest(url: url)
        req.httpMethod = request.body == nil ? "GET" : "POST"
        req.timeoutInterval = 12
        for (key, value) in request.headers {
            req.setValue(value, forHTTPHeaderField: key)
        }
        if let body = request.body {
            req.httpBody = body.data(using: .utf8)
        }

        // 日志只记路径，不记查询串（里面有 hkey/sign/nonce）。
        let path = URL(string: request.url)?.path ?? "-"
        let method = request.body == nil ? "GET" : "POST"
        let started = Date()

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            LogStore.error("http", "\(method) \(path) 网络失败：\(error.localizedDescription)")
            throw HeyboxError.network(error.localizedDescription)
        }

        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        if (200...299).contains(code) {
            LogStore.info("http", "\(method) \(path) → \(code) \(data.count)B \(ms)ms")
        } else {
            LogStore.error("http", "\(method) \(path) → \(code) \(ms)ms \(text.prefix(200))")
            throw HeyboxError.http(code, text)
        }
        return text
    }

    func native(endpoint: String, extra: [(String, String)] = [], body: [String: String]? = nil) async throws -> String {
        try await Self.execute(prepareNative(endpoint: endpoint, extra: extra, body: body))
    }

    func web(endpoint: String, extra: [(String, String)] = [], host: String = "api.xiaoheihe.cn", body: [String: String]? = nil) async throws -> String {
        try await Self.execute(prepareWeb(endpoint: endpoint, extra: extra, host: host, body: body))
    }

    // MARK: 响应解包

    /// 统一响应体 {status, result, msg}，status 非 ok 一律抛。
    static func unwrap(endpoint: String, raw: String) throws -> [String: Any] {
        guard let data = raw.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            LogStore.error("api", "\(endpoint) 返回不是 JSON：\(raw.prefix(200))")
            throw HeyboxError.response("不是合法 JSON")
        }
        let status = root["status"] as? String ?? "unknown"
        switch status {
        case "ok":
            return root["result"] as? [String: Any] ?? [:]
        case "relogin":
            throw HeyboxError.sessionExpired
        case "lack_token":
            throw HeyboxError.deviceTokenInvalid
        default:
            throw HeyboxError.api(
                endpoint: endpoint,
                status: status,
                msg: root["msg"] as? String ?? ""
            )
        }
    }

    func signState() async throws -> [String: Any] {
        try Self.unwrap(endpoint: "/task/sign_v4/get_sign_state", raw: try await native(endpoint: "/task/sign_v4/get_sign_state"))
    }

    func sign() async throws -> [String: Any] {
        try Self.unwrap(endpoint: "/task/sign_v3/sign", raw: try await native(endpoint: "/task/sign_v3/sign"))
    }

    func tasks() async throws -> [String: Any] {
        try Self.unwrap(endpoint: "/task/list_v2/", raw: try await web(endpoint: "/task/list_v2/"))
    }

    /// 服务端下发的 shader 版本，拿不到就用兜底值。
    func shaderFix() async -> String? {
        guard let raw = try? await native(endpoint: "/account/getui/fix"),
              let result = try? Self.unwrap(endpoint: "/account/getui/fix", raw: raw) else {
            return nil
        }
        for key in ["shader_version", "shaderVersion", "shader"] {
            if let value = result[key] as? String, !value.isEmpty { return value }
            if let value = result[key] as? Int { return String(value) }
        }
        return nil
    }
}

extension CharacterSet {
    /// 与 Java URLEncoder 对齐：除字母数字与 -_.* 外全部百分号编码（空格编码为 +）。
    static let heyboxQueryAllowed: CharacterSet = {
        var set = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.*")
        set.insert(charactersIn: "")
        return set
    }()
}

// MARK: - 失败分类

extension HeyboxError {
    /// 小黑盒的错误 → 统一失败分类。
    ///
    /// 这里**只看错误本身**（状态码 / 接口 status / 文案关键字），不看调用方拼好的 summary，
    /// 避免「靠中文猜原因」那套又回来。
    /// 与各平台 driver 统一的入口签名，方便逐平台测试时同一张表遍历。
    /// 名字带标签，避免和上面的实例属性 `failureKind` 撞名。
    static func failureKind(of error: Error) -> FailureKind {
        if let e = error as? HeyboxError { return e.failureKind }
        return FailureKind.from(error)
    }

    var failureKind: FailureKind {
        switch self {
        case .sessionExpired, .deviceTokenInvalid:
            return .sessionExpired
        case let .http(code, _):
            return FailureKind.fromHTTPStatus(code)
        case let .api(_, status, msg):
            if status == "show_captcha" { return .captcha }
            if msg.contains("验证码") { return .captcha }
            if msg.contains("频繁") || msg.contains("次数") { return .rateLimited }
            return .serverChanged
        case .network:
            return .network
        case .response:
            return .serverChanged
        case .crypto, .input:
            return .unknown
        }
    }
}
