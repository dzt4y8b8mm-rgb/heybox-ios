import Foundation
import CryptoKit

/// 微博协议层：照上游 `WeiboClient.kt` 逐项搬。
///
/// 登录走网页版 `weibo.com`，Cookie 里的 `SUB` 就是登录态（等价于密码，加密保存）。
/// 每天的任务是签到自己关注的**超话**：
/// 1. `ajax/profile/topicContent?tabid=231093_-_chaohua` 分页拉关注列表，`oid` 形如 `1022:<超话 id>`；
/// 2. 逐个 `ajax_proxy/chaohua/page/checkin` 签到，两个超话之间停 1.2 秒。
///
/// 接口都是网页端内部 AJAX，没有公开文档。`code=100003` / `ok=-100` 表示登录失效；
/// 未登录时微博有时直接回访客页 HTML（200 而不是 302），这种也按登录失效处理。
struct WeiboDriver: PlatformDriver {

    static let platform: PlatformKind = .weibo

    static let web = "https://weibo.com"
    static let topicTab = "231093_-_chaohua"

    /// 微博网页接口是按桌面浏览器写的：手机 UA 请求 `weibo.com/` 会被 302 到 m.weibo.cn，
    /// 拿不到带 `$CONFIG` 的桌面 HTML。上游同款 UA。
    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    static let accept = "application/json, text/plain, */*"

    /// 单次最多翻这么多页，防止接口异常时无限翻。
    static let maxPages = 20

    /// 两个超话之间停一下：连续打接口容易被 432。上游同值（1.2 秒）。
    static let topicGap: UInt64 = 1_200_000_000
    static let pageGap: UInt64 = 800_000_000

    /// 超话 container id 的前缀，列表里 `1022:100808…` 才算超话。
    static let topicPrefix = "1022:"

    static let codeLogin = 100003
    static let codeAlready = 382004
    static let successCodes: Set<Int> = [100_000, codeAlready, 382_010]

    // MARK: - 错误

    enum WeiboError: LocalizedError {
        case sessionExpired
        case message(String)
        case rateLimited(String)
        case server(String)

        var errorDescription: String? {
            switch self {
            case .sessionExpired: return "登录已过期，请在微博网页重新登录"
            case .message(let text): return text
            case .rateLimited(let text): return text
            case .server(let text): return text
            }
        }
    }

    struct Topic {
        let id: String
        let name: String
    }

    // MARK: - 扫码（微博用网页登录，没有这条通道）

    func generateQR() async throws -> (url: String, key: String) {
        throw WeiboError.message("微信用网页登录，没有扫码通道")
    }

    func pollQR(key: String) async throws -> QrPoll {
        .failed("微博没有扫码登录")
    }

    // MARK: - 请求头与解析

    private static func ajaxHeaders(_ cookies: [String: String], referer: String = web + "/") -> [String: String] {
        var headers = [
            "Accept": accept,
            "User-Agent": ua,
            "Referer": referer,
            "X-Requested-With": "XMLHttpRequest",
        ]
        // 网页端会带这张令牌；不同版本写法不一样（XSRF-TOKEN / X-CSRF-TOKEN），有就带上。
        if let token = cookies["XSRF-TOKEN"] ?? cookies["X-CSRF-TOKEN"], !token.isEmpty {
            headers["X-Xsrf-Token"] = token
        }
        return headers
    }

    private static var pageHeaders: [String: String] {
        ["Accept": "text/html,application/xhtml+xml", "User-Agent": ua, "Referer": web + "/"]
    }

    /// 解析 JSON；拿到登录页 / 访客页 HTML 说明会话已经失效（微博有时 200 直接回访客页）。
    private static func jsonObject(_ response: PlatformHTTP.Response, label: String) throws -> [String: Any] {
        if let json = response.json { return json }
        let text = response.body
        if text.contains("passport.weibo.com")
            || text.contains("visitor/visitor")
            || text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
            if response.status == 200 || (300...399).contains(response.status) {
                LogStore.info("weibo", "\(label) 返回访客页，按登录失效处理")
                throw WeiboError.sessionExpired
            }
        }
        throw WeiboError.message("微博返回了无法解析的内容")
    }

    private static func int(_ json: [String: Any], _ key: String) -> Int {
        (json[key] as? NSNumber)?.intValue ?? 0
    }

    private static func text(_ value: Any?) -> String {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        default: return ""
        }
    }

    // MARK: - 登录态

    /// 真实调一个需登录的私有接口验证登录态；不认识的响应当作有效，避免误报过期。
    static func verifyLogin(_ cookies: [String: String]) async throws {
        guard !(cookies["SUB"] ?? "").isEmpty else { throw WeiboError.sessionExpired }
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.get(
                "\(web)/ajax/setting/getPrivacy",
                cookies: cookies,
                headers: ajaxHeaders(cookies)
            )
        } catch {
            // 302 到 passport / 401 / 403 也算过期；其它网络 / 未知错误原样抛出，不能当校验通过。
            if let http = (error as? URLError), http.code == .userAuthenticationRequired {
                throw WeiboError.sessionExpired
            }
            throw error
        }
        try validateVerifyLogin(status: response.status, json: response.json)
    }

    /// 验证登录态的响应判定（纯逻辑，单测覆盖）：
    /// 3xx/401/403 或业务 ok=-100 才算过期；429/5xx 是服务端问题，必须抛出而不是当作登录有效或过期。
    static func validateVerifyLogin(status: Int, json: [String: Any]?) throws {
        if (300...399).contains(status) || status == 401 || status == 403 {
            throw WeiboError.sessionExpired
        }
        if status == 429 {
            throw WeiboError.rateLimited("请求太频繁，稍后再试")
        }
        if status >= 500 {
            throw WeiboError.server("微博服务异常（HTTP \(status)）")
        }
        if let json, int(json, "ok") == -100 { throw WeiboError.sessionExpired }
    }

    /// 只读探测登录态，账号列表上的绿点靠它。
    /// 不能只看 `getPrivacy`：微博给「访客」也会发一张 SUB，访客调 privacy 一样 200，
    /// 必须问 `/ajax/profile/info` 要到自己 uid 才算真登录（访客那边回 400「缺少必要参数」）。
    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        guard !(cookies["SUB"] ?? "").isEmpty else { return .expired }
        if await hasSession(cookies) { return .ok }
        do {
            try await verifyLogin(cookies)
            return .expired
        } catch WeiboError.sessionExpired {
            return .expired
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// 服务端认不认这张 SUB：拿到自己的 uid 才算登录，游客态一律 false。
    static func hasSession(_ cookies: [String: String]) async -> Bool {
        guard !(cookies["SUB"] ?? "").isEmpty else { return false }
        return await uidFromProfileAPI(cookies) != nil
    }

    // MARK: - 账号标识

    /// 账号资料：uid 藏在首页内嵌的 `$CONFIG['uid']` 里，昵称走 `ajax/profile/info`。
    /// 必须真读到昵称才算登录——游客态也可能带 SUB。
    static func profile(_ cookies: [String: String]) async -> (uid: String, name: String)? {
        guard !(cookies["SUB"] ?? "").isEmpty else { return nil }
        var uid: String?
        if let response = try? await PlatformHTTP.get("\(web)/", cookies: cookies, headers: pageHeaders) {
            uid = uidOf(response.body)
        }
        if uid == nil || uid == "0" {
            uid = await uidFromProfileAPI(cookies)
        }
        guard let resolved = uid, resolved != "0", resolved.count >= 5 else { return nil }
        guard let name = await displayName(cookies, uid: resolved), !name.isEmpty else { return nil }
        return (resolved, name)
    }

    /// 账号 id：优先用真实 uid；拿不到就用 SUB 的哈希，绝不把 SUB 原文落进账号列表。
    static func accountId(for cookies: [String: String]) -> String? {
        guard let sub = cookies["SUB"], !sub.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(sub.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// 用 uid 当账号 id（登录成功时调用）；uid 不可用再退回哈希。
    static func accountId(cookies: [String: String], uid: String?) -> String {
        if let uid, uid.count >= 5, uid != "0" { return uid }
        return accountId(for: cookies) ?? ""
    }

    private static func uidFromProfileAPI(_ cookies: [String: String]) async -> String? {
        guard let response = try? await PlatformHTTP.get(
            "\(web)/ajax/profile/info",
            cookies: cookies,
            headers: ajaxHeaders(cookies)
        ), let json = response.json else { return nil }
        let user = (json["data"] as? [String: Any])?["user"] as? [String: Any]
        let uid = text(user?["id"])
        return uid.count >= 5 ? uid : nil
    }

    /// 从首页 HTML 里找当前登录的 uid；两种写法都认。
    static func uidOf(_ html: String) -> String? {
        let patterns = [
            #"\$CONFIG\['uid'\]\s*=\s*['"]?(\d+)"#,
            #"\$CONFIG\s*=\s*\{[\s\S]{0,200000}?"uid"\s*:\s*"?(\d+)"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(html.startIndex..., in: html)
            if let match = regex.firstMatch(in: html, range: range),
               let captured = Range(match.range(at: 1), in: html) {
                let uid = String(html[captured])
                if !uid.isEmpty { return uid }
            }
        }
        return nil
    }

    private static func displayName(_ cookies: [String: String], uid: String) async -> String? {
        guard let response = try? await PlatformHTTP.get(
            "\(web)/ajax/profile/info?uid=\(uid)",
            cookies: cookies,
            headers: ajaxHeaders(cookies)
        ), let json = response.json else { return nil }
        guard int(json, "ok") == 1 else { return nil }
        let user = (json["data"] as? [String: Any])?["user"] as? [String: Any]
        let name = text(user?["screen_name"])
        return name.isEmpty ? nil : name
    }

    // MARK: - 关注超话

    /// 关注列表：`data.list[].oid` 形如 `1022:<超话 id>`，按 `max_page` 翻页。
    static func topics(_ cookies: [String: String]) async throws -> [Topic] {
        var seen: [String: String] = [:]
        var order: [String] = []
        var page = 1
        while page <= maxPages {
            if page > 1 { try? await Task.sleep(nanoseconds: pageGap) }
            let response: PlatformHTTP.Response
            do {
                response = try await PlatformHTTP.get(
                    "\(web)/ajax/profile/topicContent?tabid=\(topicTab)&page=\(page)",
                    cookies: cookies,
                    headers: ajaxHeaders(cookies)
                )
            } catch {
                throw WeiboError.message("读取超话列表失败：\(error.localizedDescription)")
            }
            // 未登录时微博会 302 到 passport 访客页。
            if (300...399).contains(response.status) || response.status == 401 || response.status == 403 {
                throw WeiboError.sessionExpired
            }
            let json = try jsonObject(response, label: "topicContent p\(page)")
            if int(json, "ok") == -100 { throw WeiboError.sessionExpired }
            guard let data = json["data"] as? [String: Any],
                  let list = data["list"] as? [[String: Any]] else { break }
            for item in list {
                let oid = text(item["oid"]).trimmingCharacters(in: .whitespaces)
                let name = text(item["topic_name"]).trimmingCharacters(in: .whitespaces)
                guard oid.hasPrefix(topicPrefix), !name.isEmpty else { continue }
                let id = String(oid.dropFirst(topicPrefix.count))
                if seen[id] == nil {
                    seen[id] = name
                    order.append(id)
                }
            }
            let maxPage = (data["max_page"] as? NSNumber)?.intValue ?? page
            if page >= maxPage { break }
            page += 1
        }
        LogStore.info("weibo", "关注超话 \(order.count) 个")
        return order.compactMap { id in seen[id].map { Topic(id: id, name: $0) } }
    }

    /// 单个超话签到：返回 true 表示这次新签上，false 表示今天已经签过。
    private static func checkin(_ topic: Topic, cookies: [String: String]) async throws -> Bool {
        let form = [
            "scene_id": "pc_checkin",
            "page_id": topic.id,
            "timezone": "Asia/Shanghai",
            "lang": "zh-cn",
            "plat": "",
            "ua": ua,
        ]
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postForm(
                "\(web)/ajax_proxy/chaohua/page/checkin",
                form: form,
                cookies: cookies,
                headers: ajaxHeaders(cookies, referer: "\(web)/p/\(topic.id)/super_index")
            )
        } catch {
            throw WeiboError.message("签到请求失败：\(error.localizedDescription)")
        }
        if (300...399).contains(response.status) || response.status == 401 || response.status == 403 {
            throw WeiboError.sessionExpired
        }
        if response.status == 432 { throw WeiboError.message("请求太频繁，稍后重试") }
        let json: [String: Any]
        do {
            json = try jsonObject(response, label: "checkin \(topic.name)")
        } catch {
            if response.status >= 500 { throw WeiboError.message("微博服务器错误（HTTP \(response.status)）") }
            throw error
        }
        let code = int(json, "code")
        if code == codeLogin || int(json, "ok") == -100 { throw WeiboError.sessionExpired }
        if successCodes.contains(code) { return code != codeAlready }
        if int(json, "ok") == 1 { return true }
        let message = text(json["msg"])
        throw WeiboError.message(message.isEmpty ? "签到失败（code \(code)）" : message)
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        let cookies = account.cookies
        guard !(cookies["SUB"] ?? "").isEmpty else {
            return .failure("缺少微博登录凭据，请重新登录", kind: .sessionExpired)
        }

        onStep?("topics", .running)
        let list: [Topic]
        do {
            list = try await Self.topics(cookies)
        } catch WeiboError.sessionExpired {
            onStep?("topics", .failed)
            return .failure("登录已过期，请重新登录微博", kind: .sessionExpired)
        } catch {
            onStep?("topics", .failed)
            return .failure("读取超话列表失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }

        if list.isEmpty {
            // 空列表可能真没关注，也可能是游客态：再确认一次登录态，别把掉登录说成「没关注」。
            do {
                try await Self.verifyLogin(cookies)
            } catch WeiboError.sessionExpired {
                onStep?("topics", .failed)
                return .failure("登录已过期，请重新登录微博", kind: .sessionExpired)
            } catch {
                onStep?("topics", .failed)
                return .failure("校验登录态失败：\(error.localizedDescription)", kind: Self.failureKind(error))
            }
            // 没有关注超话 = 今天没有可签的超话：不是完成，更不能记 finish（会占分母）。
            onStep?("topics", .skipped)
            return PlatformRunResult(
                success: true,
                summary: "微博 没有关注的超话",
                tasks: ["topics": .skip],
                rewards: ["topics": 0]
            )
        }

        var signed = 0
        var already = 0
        var failed: [String] = []
        var expired = false

        for (index, topic) in list.enumerated() {
            if index > 0 { try? await Task.sleep(nanoseconds: Self.topicGap) }
            do {
                if try await Self.checkin(topic, cookies: cookies) { signed += 1 } else { already += 1 }
            } catch WeiboError.sessionExpired {
                expired = true
                failed.append(topic.name)
                break
            } catch {
                failed.append(topic.name)
            }
            LogStore.info(
                "weibo",
                "超话签到 \(index + 1)/\(list.count) 新签 \(signed) 已签 \(already) 失败 \(failed.count)"
            )
        }

        if expired {
            onStep?("topics", .failed)
            return .failure("登录已过期，请重新登录微博", kind: .sessionExpired)
        }

        let done = signed + already
        guard done > 0 else {
            onStep?("topics", .failed)
            return .failure(failed.isEmpty ? "超话签到失败" : "超话签到失败：\(failed.prefix(3).joined(separator: "、"))", kind: .unknown)
        }

        var notes: [String] = []
        if failed.isEmpty {
            notes.append(signed == 0 ? "超话已全部签过" : "超话签到 \(done) 个")
        } else {
            notes.append("超话 \(done)/\(list.count)，\(failed.count) 个失败")
            notes.append("失败：\(failed.prefix(3).joined(separator: "、"))\(failed.count > 3 ? " 等" : "")")
        }

        // 部分超话失败不算整次失败：签上了就算今天完成，避免整天显示失败反复重试。
        onStep?("topics", .done)
        return PlatformRunResult(
            success: true,
            summary: "微博 " + notes.joined(separator: " · "),
            tasks: ["topics": .finish],
            rewards: ["topics": Int64(list.count), "signed": Int64(done)]
        )
    }
}

// MARK: - 失败分类

extension WeiboDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。断网只能落到 `.network`，绝不判过期。
    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? WeiboError {
            switch e {
            case .sessionExpired: return .sessionExpired
            case .message: return .unknown
            case .rateLimited: return .rateLimited
            case .server: return .serverChanged
            }
        }
        return FailureKind.from(error)
    }
}
