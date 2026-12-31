import Foundation

/// OPPO 商城（欢太商城）每日签到。
///
/// 移植自上游 `huututu939/heybox-checkin` 的 `core/platform/oppo/OppoClient.kt`
/// （`81e1e548`，2026-12-29 接入）：网页登录（`id.oppo.com` 欢太账号）后拿到商城 Cookie；
/// 每日签到走 `cumulativeSignIn/signIn`，累计签到详情与领奖走 `getSignInDetail` /
/// `drawCumulativeAward`，积分余额走 `msec.opposhop.cn/users/web/member/infoDetail`。
/// 无签名、无设备指纹、无验证码（验证码只可能出现在网页登录页，由页面自己处理）。
///
/// 活动 id 每月轮换，不能写死：先由 `advert/300003` 找当前「积分商城」入口，
/// 再解析活动页 HTML 里的 `window.__DSL__`，取出 SignIn 组件的 activityId；
/// `window.__APP__` 里的 business / scoreId.creditsAddActionId 只在部分活动需要，有就带上。
/// 只做每日签到与累计签到奖励，不碰任务中心、抽奖、浏览商品。
///
/// 上游注释写明「2026-12-28 按公开协议整理，**尚未用真实账号验证**」，我们同样
/// **未真机验证**——首次真机执行时以日志里的 `code` / `message` 为准，
/// 未验证前不要在 README / Release 里宣称「已实测可用」。
struct OppoDriver: PlatformDriver {

    static let platform: PlatformKind = .oppo

    // MARK: - 常量

    static let web = "https://hd.opposhop.cn"
    static let msec = "https://msec.opposhop.cn"

    /// 商城首页的福利专区配置，用来动态发现「积分商城」入口。
    static let advert = "\(msec)/configs/web/advert/300003"

    /// 活动页兜底地址：配置拉不到时直接开这个。
    static let activityFallback = "\(web)/bp/b371ce270f7509f0"

    static let isLogin = "\(web)/api/cn/oapi/marketing/task/isLogin"
    static let memberCheck = "\(web)/api/cn/oapi/users/web/member/check?unpaid=0"
    static let memberInfo = "\(msec)/users/web/member/infoDetail"
    static let signIn = "\(web)/api/cn/oapi/marketing/cumulativeSignIn/signIn"
    static let signInDetail = "\(web)/api/cn/oapi/marketing/cumulativeSignIn/getSignInDetail"
    static let drawAward = "\(web)/api/cn/oapi/marketing/cumulativeSignIn/drawCumulativeAward"

    /// OPPO 商城网页登录：欢太账号登录页。callback 必须指回积分商城活动页，
    /// 登录成功后商城借这一跳把会话 Cookie 落到 `hd.opposhop.cn` / `msec.opposhop.cn` 上。
    static let loginURL = "https://id.oppo.com/v3/auth/login?callback=https%3A%2F%2Fhd.opposhop.cn%2Fbp%2Fb371ce270f7509f0"
    /// 登录域写欢太账号票据，商城域 / 会员域写业务会话，三处都要读。
    static let cookieDomains = ["hd.opposhop.cn", "id.oppo.com", "msec.opposhop.cn"]
    /// 判定「登录是不是到了」只看主域：`id.oppo.com` 未登录时也会下发匿名 Cookie，
    /// 拿它当登录态会在登录页刚打开就误报「凭据有了」（上游同口径）。
    static let credentialDomain = "hd.opposhop.cn"

    static let acceptAPI = "application/json, text/plain, */*"
    static let acceptHTML = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
    /// 与上游 `PlatformHttp.UA_MOBILE` 一致。
    static let uaMobile = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"

    /// 服务端回这几句说明登录态没了。
    static let sessionWords = ["未登录", "请先登录", "登录已过期", "登录失效", "登录已失效", "重新登录"]
    /// 有些活动「今天已经签过」也回 200，只在 message 里说明；不能当成新签到。
    static let alreadyWords = ["已签到", "今日已签到", "今天已签到", "已经签到", "请勿重复", "重复签到"]
    static let claimedWords = ["已领取", "已经领取", "重复领取", "已领过"]

    /// `cmps` 里三个签到组件按会员等级的固定顺序：普卡 / 银卡 / 金钻。
    static let levels = 3

    // MARK: - 类型

    /// 登录态对应的账号信息。
    struct Profile: Equatable {
        var uid: String
        var name: String?
    }

    /// 商城接口的信封：`code` / `message` 双形状（JSON 或 XML 的 `<code>` / `<message>`）。
    struct Common {
        var code: Int?
        var message: String
        var json: [String: Any]?

        var ok: Bool { code == 200 }
    }

    /// 登录态探测的三态（与上游 `SessionProbeResult` 对应）。
    enum ProbeResult {
        case ok
        case expired
        case unavailable(String)
    }

    enum OppoError: LocalizedError {
        case http(Int)
        case message(String)

        var errorDescription: String? {
            switch self {
            case .http(let status): return "HTTP \(status)"
            case .message(let text): return text
            }
        }
    }

    // MARK: - 解析（纯逻辑，单测覆盖）

    /// 取数字字段：NSNumber 与字符串数字都认，`null` 返回 nil（对齐上游 `longOrNull`）。
    static func longOrNull(_ json: [String: Any]?, _ key: String) -> Int64? {
        guard let raw = json?[key], !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber { return number.int64Value }
        if let text = raw as? String { return Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func intOrNull(_ json: [String: Any]?, _ key: String) -> Int? {
        guard let raw = json?[key], !(raw is NSNull) else { return nil }
        if let number = raw as? NSNumber { return number.intValue }
        if let text = raw as? String { return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    /// 取字符串字段：`null`、空串、字面 "null" 都当没有（对齐上游 `stringOrNull`）。
    static func stringOrNull(_ json: [String: Any], _ key: String) -> String? {
        guard let raw = json[key], !(raw is NSNull) else { return nil }
        let text = String(describing: raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.lowercased() != "null" else { return nil }
        return text
    }

    /// 商城接口偶尔回 XML 形状的 CommonResult（`<code>` / `<message>`），正常时是 JSON；
    /// 两种都认，避免把「未登录」误判成解析失败。
    static func parseCommon(_ raw: String) -> Common {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let json = dictionary(trimmed) {
            let message = firstNonNil([
                stringOrNull(json, "message"),
                stringOrNull(json, "msg"),
                stringOrNull(json, "errMsg"),
                stringOrNull(json, "errorMessage"),
            ]) ?? ""
            return Common(code: intOrNull(json, "code"), message: message, json: json)
        }
        let codeText = firstMatch(#"<code>(.*?)</code>"#, in: raw)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = firstMatch(#"<message>(.*?)</message>"#, in: raw)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? firstMatch(#"<errMsg>(.*?)</errMsg>"#, in: raw)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        return Common(code: codeText.flatMap { Int($0) }, message: message, json: nil)
    }

    static func isSessionMessage(_ message: String) -> Bool {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return sessionWords.contains { message.contains($0) }
    }

    /// 商城接口认渠道 Cookie：缺了就补上 H5 渠道标识。
    static func withChannel(_ cookies: [String: String]) -> [String: String] {
        var out = cookies
        if (out["source_type"] ?? "").trimmingCharacters(in: .whitespaces).isEmpty { out["source_type"] = "504" }
        if (out["s_channel"] ?? "").trimmingCharacters(in: .whitespaces).isEmpty { out["s_channel"] = "h5_m" }
        return out
    }

    /// 从福利专区配置里找「积分商城」入口。
    ///
    /// 返回结构是嵌套的模块 / 条目列表，不固定层级；遍历所有 JSON 节点，优先取链接里带
    /// 「积分商城」的，其次取标题含「积分商城 / 签到」的，再其次取任意 `hd.opposhop.cn/bp/` 链接。
    static func activityURL(fromAdvert json: [String: Any]) -> String? {
        var candidates: [(title: String, link: String)] = []
        collectLinks(json, inheritedTitle: nil, out: &candidates)
        let preferred = candidates.first { $0.link.contains("积分商城") }
            ?? candidates.first { $0.title.contains("积分商城") || $0.title.contains("签到") }
            ?? candidates.first
        guard let link = preferred?.link else { return nil }
        if link.hasPrefix("http") { return link }
        if link.hasPrefix("/") { return web + link }
        return "\(web)/\(link)"
    }

    /// 深度遍历配置树，收集所有 `/bp/` 活动链接（标题沿父节点继承）。
    static func collectLinks(
        _ node: Any,
        inheritedTitle: String?,
        out: inout [(title: String, link: String)]
    ) {
        if let dict = node as? [String: Any] {
            let ownTitle = firstNonNil([
                stringOrNull(dict, "title"),
                stringOrNull(dict, "name"),
                stringOrNull(dict, "activityName"),
            ]) ?? inheritedTitle
            let link = firstNonNil([
                stringOrNull(dict, "link"),
                stringOrNull(dict, "url"),
                stringOrNull(dict, "jumpUrl"),
            ])
            if let link, link.contains("/bp/") {
                out.append((ownTitle ?? "", link))
            }
            for key in dict.keys.sorted() {
                if let child = dict[key] {
                    collectLinks(child, inheritedTitle: ownTitle, out: &out)
                }
            }
        } else if let list = node as? [Any] {
            for item in list {
                collectLinks(item, inheritedTitle: inheritedTitle, out: &out)
            }
        }
    }

    /// 从活动页 HTML 里取出 `window.__XXX__ = {...};` 的 JSON 对象
    /// （按大括号配平，能处理字符串里的括号与转义）。
    static func extractAssignedJSON(html: String, marker: String) -> [String: Any]? {
        guard let markerRange = html.range(of: marker) else { return nil }
        let tail = html[markerRange.upperBound...]
        guard let open = tail.firstIndex(of: "{") else { return nil }
        let chars = Array(html[open...])
        var depth = 0
        var inString = false
        var escaped = false
        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else if ch == "\"" {
                inString = true
            } else if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 {
                    let text = String(chars[0...index])
                    return dictionary(text)
                }
            }
            index += 1
        }
        return nil
    }

    /// 找出签到组件对应的 activityId。
    ///
    /// `cmps` 是组件名列表，`byId[名称]["attr"]["activityInfo"]["activityId"]` 才是活动 id。
    /// 三个签到组件分别对应普卡 / 银卡 / 金钻，顺序固定，所以候选按原顺序返回；
    /// 调用方逐个试，第一个成功的就是当前账号等级对应的活动。
    static func signInCandidates(_ dsl: [String: Any]) -> [String] {
        guard let cmps = dsl["cmps"] as? [Any], let byId = dsl["byId"] as? [String: Any] else { return [] }
        let names = cmps.compactMap { $0 as? String }.filter { $0.contains("SignIn") }
        func resolve(_ keys: [String]) -> [String] {
            keys.prefix(levels).compactMap { name in
                guard let node = byId[name] as? [String: Any],
                      let attr = node["attr"] as? [String: Any],
                      let info = attr["activityInfo"] as? [String: Any] else { return nil }
                return stringOrNull(info, "activityId")
            }
        }
        let fromNames = resolve(names)
        if !fromNames.isEmpty { return fromNames }
        // 兜底：cmps 可能是对象数组（不同版本的活动页结构），或名字对不上 byId，
        // 直接扫 byId 的键（上游 2.14.0 同口径）。
        return resolve(byId.keys.sorted().filter { $0.contains("SignIn") })
    }

    /// 累计签到奖：只有当天的累计天数正好命中某一档奖励时才领。
    static func matchAward(_ awards: [Any]?, days: Int64?) -> String? {
        guard let awards, let days else { return nil }
        for item in awards {
            guard let award = item as? [String: Any],
                  let awardId = stringOrNull(award, "awardId") else { continue }
            if longOrNull(award, "signDayNum") == days { return awardId }
        }
        return nil
    }

    /// 签到 body：activityId 必有，business 与 creditsAddActionId 有就带。
    static func buildSignBody(activityId: String, business: String?, creditsAddActionId: String?) -> String {
        var body: [String: Any] = ["activityId": activityId]
        if let business, !business.trimmingCharacters(in: .whitespaces).isEmpty { body["business"] = business }
        if let creditsAddActionId, !creditsAddActionId.trimmingCharacters(in: .whitespaces).isEmpty {
            body["creditsAddActionId"] = creditsAddActionId
        }
        return jsonString(body) ?? "{\"activityId\":\"\(activityId)\"}"
    }

    /// 摘要文案：`OPPO商城 签到成功 · +5 积分 · 累计 12 天 · 积分余额 268`（纯逻辑，单测覆盖）。
    static func summary(already: Bool, points: Int64?, days: Int64?, award: String?, balance: Int64?) -> String {
        var text = "OPPO商城 " + (already ? "今日已签到" : "签到成功")
        if let points, points > 0 { text += " · +\(points) 积分" }
        if let days, days > 0 { text += " · 累计 \(days) 天" }
        if let award, !award.trimmingCharacters(in: .whitespaces).isEmpty { text += " · 领取 \(award)" }
        if let balance { text += " · 积分余额 \(balance)" }
        return text
    }

    /// 记进当天记录的奖励：签到记 1，积分与累计天数有才算。
    static func rewards(points: Int64?, days: Int64?) -> [String: Int64] {
        var rewards: [String: Int64] = ["signed": 1]
        if let points, points > 0 { rewards["points"] = points }
        if let days, days > 0 { rewards["days"] = days }
        return rewards
    }

    // MARK: - 请求

    static func mobileHeaders(referer: String, origin: String, accept: String = acceptAPI) -> [String: String] {
        [
            "User-Agent": uaMobile,
            "Accept": accept,
            "Accept-Language": "zh-CN,zh;q=0.9",
            "X-Requested-With": "XMLHttpRequest",
            "Origin": origin,
            "Referer": referer,
        ]
    }

    static func getCommon(_ url: String, cookies: [String: String]) async throws -> Common {
        let response = try await PlatformHTTP.get(
            url,
            cookies: cookies,
            headers: mobileHeaders(referer: "\(web)/", origin: web)
        )
        if response.status >= 400 { throw OppoError.http(response.status) }
        return parseCommon(response.body)
    }

    static func postCommon(_ url: String, body: String, cookies: [String: String]) async throws -> Common {
        var header = mobileHeaders(referer: "\(web)/", origin: web)
        header["Content-Type"] = "application/json"
        let response = try await PlatformHTTP.postJSON(url, body: body, cookies: cookies, headers: header)
        if response.status >= 400 { throw OppoError.http(response.status) }
        return parseCommon(response.body)
    }

    /// 福利专区配置 → 当前「积分商城」活动页地址；拿不到返回 nil（调用方走兜底地址）。
    static func discoverActivityURL(_ cookies: [String: String]) async -> String? {
        do {
            let response = try await PlatformHTTP.get(
                advert,
                cookies: cookies,
                headers: mobileHeaders(referer: "\(msec)/", origin: msec)
            )
            guard response.status < 400, let json = dictionary(response.body) else { return nil }
            return activityURL(fromAdvert: json)
        } catch {
            return nil
        }
    }

    // MARK: - 账号信息 / 登录态

    /// 读账号信息：`member/check` 给会员名，账号 id 从返回里挑常见字段，取不到用会员名兜底。
    static func profileResult(_ cookies: [String: String]) async -> ProfileResult {
        guard !cookies.isEmpty else { return .expired }
        do {
            let result = try await getCommon(memberCheck, cookies: withChannel(cookies))
            guard result.code == 200,
                  let json = result.json,
                  let data = json["data"] as? [String: Any] else {
                return .expired
            }
            let name = firstNonNil([
                stringOrNull(data, "name"),
                stringOrNull(data, "nickName"),
                stringOrNull(data, "nickname"),
                stringOrNull(data, "userName"),
            ])
            let uid = firstNonNil([
                stringOrNull(data, "userId"),
                stringOrNull(data, "userid"),
                stringOrNull(data, "id"),
                stringOrNull(data, "memberId"),
                stringOrNull(data, "uid"),
                stringOrNull(data, "openId"),
                name,
            ])
            guard let uid else { return .expired }
            return .ok(Profile(uid: uid, name: name))
        } catch let error as OppoError {
            switch error {
            case .http(let status):
                if status == 401 || status == 403 { return .expired }
                if status == 429 { return .unavailable("请求太频繁") }
                if status >= 500 { return .unavailable("OPPO商城服务异常（HTTP \(status)）") }
                return .unavailable("读取账号失败（HTTP \(status)）")
            case .message(let text):
                return .unavailable(text.isEmpty ? "读取账号失败" : text)
            }
        } catch let error as URLError {
            return .unavailable(error.localizedDescription)
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    enum ProfileResult {
        case ok(Profile)
        case expired
        case unavailable(String)
    }

    /// 网页登录用：凭据齐了之后解析账号 id 与昵称，解析不到返回 nil（继续等页面跳完）。
    static func resolveProfile(_ cookies: [String: String]) async -> (accountId: String, name: String?)? {
        if case .ok(let profile) = await profileResult(cookies) {
            return (profile.uid, profile.name)
        }
        return nil
    }

    /// 解析失败时给一句话的原因（登录域的匿名 Cookie 不算数；网络 / 服务异常分开说）。
    static func resolveFailureText(_ cookies: [String: String]) async -> String? {
        switch await profileResult(cookies) {
        case .ok: return nil
        case .expired: return "服务端还没认出这次登录（可能只拿到了登录域 Cookie）"
        case .unavailable(let message): return message
        }
    }

    /// 只读登录态探测：`isLogin` 回 403 才算掉登录，断网 / 5xx 不判失效。
    static func probeOutcome(_ cookies: [String: String]) async -> ProbeResult {
        if cookies.isEmpty { return .expired }
        do {
            let result = try await getCommon(isLogin, cookies: withChannel(cookies))
            if result.code == 200 { return .ok }
            if result.code == 403 || isSessionMessage(result.message) { return .expired }
            let code = result.code.map(String.init) ?? "?"
            let text = result.message.isEmpty ? "读取登录状态失败（code \(code)）" : result.message
            return .unavailable(text)
        } catch let error as OppoError {
            switch error {
            case .http(let status):
                if status == 401 || status == 403 { return .expired }
                if status == 429 { return .unavailable("请求太频繁") }
                if status >= 500 { return .unavailable("服务异常") }
                return .unavailable("HTTP \(status)")
            case .message(let text):
                return .unavailable(text.isEmpty ? "探测失败" : text)
            }
        } catch let error as URLError {
            return .unavailable(error.localizedDescription)
        } catch {
            let text = error.localizedDescription
            return .unavailable(text.isEmpty ? "探测失败" : text)
        }
    }

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        switch await probeOutcome(cookies) {
        case .ok: return .ok
        case .expired: return .expired
        case .unavailable(let message): return .failed(message)
        }
    }

    // MARK: - 扫码（OPPO 商城只有网页登录，这两个方法不会被用到）

    func generateQR() async throws -> (url: String, key: String) {
        throw OppoError.message("OPPO商城只支持网页登录，没有扫码")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw OppoError.message("OPPO商城只支持网页登录，没有扫码")
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        if account.cookies.isEmpty { return Self.sessionExpired() }
        let base = Self.withChannel(account.cookies)
        onStep?("checkin", .running)

        // 1. 登录态：isLogin 回 403 才算掉登录；断网 / 5xx 不判过期。
        let login: Self.Common
        do {
            login = try await Self.getCommon(Self.isLogin, cookies: base)
        } catch let error as Self.OppoError {
            onStep?("checkin", .failed)
            switch error {
            case .http(let status):
                if status == 401 || status == 403 { return Self.sessionExpired() }
                return PlatformRunResult.failure(
                    "读取登录状态失败：HTTP \(status)",
                    kind: status >= 500 ? .serverChanged : .unknown
                )
            case .message(let text):
                return PlatformRunResult.failure("读取登录状态失败：\(text)", kind: .unknown)
            }
        } catch {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure(
                "读取登录状态失败：\(error.localizedDescription)",
                kind: Self.failureKind(error)
            )
        }
        if login.code == 403 || Self.isSessionMessage(login.message) {
            onStep?("checkin", .failed)
            return Self.sessionExpired()
        }
        guard login.code == 200 else {
            onStep?("checkin", .failed)
            let code = login.code.map(String.init) ?? "?"
            let text = login.message.isEmpty ? "读取登录状态失败（code \(code)）" : login.message
            return PlatformRunResult.failure(text, kind: .unknown)
        }

        // 2. 找当前活动：福利专区配置 → 积分商城入口，失败就回退固定活动页。
        let activityURL = await Self.discoverActivityURL(base) ?? Self.activityFallback
        let html: String
        do {
            let response = try await PlatformHTTP.get(
                activityURL,
                cookies: base,
                headers: Self.mobileHeaders(referer: "\(Self.web)/", origin: Self.web, accept: Self.acceptHTML)
            )
            if response.status >= 400 { throw Self.OppoError.http(response.status) }
            html = response.body
        } catch let error as Self.OppoError {
            onStep?("checkin", .failed)
            switch error {
            case .http(let status):
                return PlatformRunResult.failure(
                    "打开签到活动页失败：HTTP \(status)",
                    kind: status >= 500 ? .serverChanged : .unknown
                )
            case .message(let text):
                return PlatformRunResult.failure("打开签到活动页失败：\(text)", kind: .unknown)
            }
        } catch {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure(
                "打开签到活动页失败：\(error.localizedDescription)",
                kind: Self.failureKind(error)
            )
        }

        guard let dsl = Self.extractAssignedJSON(html: html, marker: "window.__DSL__") else {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("活动页里没找到签到配置，活动可能已结束", kind: .unknown)
        }
        let app = Self.extractAssignedJSON(html: html, marker: "window.__APP__")
        let business = app.flatMap { Self.stringOrNull($0, "business") }
        let creditsAddActionId = (app?["scoreId"] as? [String: Any])
            .flatMap { Self.stringOrNull($0, "creditsAddActionId") }
        let candidates = Self.signInCandidates(dsl)
        guard !candidates.isEmpty else {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure("活动页里没找到签到入口，活动可能已结束", kind: .unknown)
        }

        // 3. 签到：普卡 / 银卡 / 金钻三个候选按顺序试，第一个成功的算数。
        var signedId: String?
        var already = false
        var points: Int64?
        var lastMessage = ""
        for activityId in candidates {
            do {
                let result = try await Self.postCommon(
                    Self.signIn,
                    body: Self.buildSignBody(
                        activityId: activityId,
                        business: business,
                        creditsAddActionId: creditsAddActionId
                    ),
                    cookies: base
                )
                if result.ok {
                    signedId = activityId
                    // 有些活动「今天已经签过」也回 200，只在 message 里说明；
                    // 不能当成新签到，否则奖励分会重复记
                    if Self.alreadyWords.contains(where: { result.message.contains($0) }) {
                        already = true
                    } else {
                        points = Self.longOrNull(result.json?["data"] as? [String: Any], "awardValue")
                    }
                    break
                }
                if Self.isSessionMessage(result.message) {
                    onStep?("checkin", .failed)
                    return Self.sessionExpired()
                }
                if Self.alreadyWords.contains(where: { result.message.contains($0) }) {
                    signedId = activityId
                    already = true
                    break
                }
                let code = result.code.map(String.init) ?? "?"
                lastMessage = result.message.isEmpty ? "code \(code)" : result.message
            } catch let error as Self.OppoError {
                if case .http(let status) = error, status == 401 || status == 403 {
                    onStep?("checkin", .failed)
                    return Self.sessionExpired()
                }
                if case .http(let status) = error {
                    lastMessage = "HTTP \(status)"
                    continue
                }
                lastMessage = error.localizedDescription
            } catch let error as URLError {
                onStep?("checkin", .failed)
                return PlatformRunResult.failure("签到失败：\(error.localizedDescription)", kind: .network)
            } catch {
                onStep?("checkin", .failed)
                return PlatformRunResult.failure(
                    "签到失败：\(error.localizedDescription)",
                    kind: Self.failureKind(error)
                )
            }
        }
        guard let signedId else {
            onStep?("checkin", .failed)
            return PlatformRunResult.failure(
                "签到失败：\(lastMessage.isEmpty ? "没有可用的签到活动" : lastMessage)",
                kind: .unknown
            )
        }

        // 4. 累计签到详情与领奖：签到已经成功，这步读不到只当锦上添花，不把整次记成失败。
        var days: Int64?
        var award: String?
        do {
            let detail = try await Self.getCommon("\(Self.signInDetail)?activityId=\(signedId)", cookies: base)
            let data = detail.json?["data"] as? [String: Any]
            days = Self.longOrNull(data, "signInDayNum")
            let awardId = Self.matchAward(data?["cumulativeAwards"] as? [Any], days: days)
            if detail.ok, let awardId {
                let draw = try await Self.postCommon(
                    Self.drawAward,
                    body: Self.jsonString(["activityId": signedId, "awardId": awardId])
                        ?? "{\"activityId\":\"\(signedId)\",\"awardId\":\"\(awardId)\"}",
                    cookies: base
                )
                if draw.ok {
                    award = Self.stringOrNull(draw.json?["data"] as? [String: Any] ?? [:], "awardValue")
                }
            }
        } catch {
            // 累计奖只是锦上添花；读不到不影响签到结论
        }

        // 5. 积分余额：读不到不影响签到。
        var balance: Int64?
        do {
            let info = try await Self.getCommon(Self.memberInfo, cookies: base)
            if info.ok {
                balance = Self.longOrNull(info.json?["data"] as? [String: Any], "userCredit")
            }
        } catch {
            // 余额读不到不影响签到
        }

        let summary = Self.summary(already: already, points: points, days: days, award: award, balance: balance)
        onStep?("checkin", .done)
        LogStore.info("oppo", summary)
        return PlatformRunResult(
            success: true,
            summary: summary,
            tasks: ["checkin": .finish],
            rewards: Self.rewards(points: points, days: days),
            labels: [:],
            balance: balance,
            error: nil,
            refreshedCookies: nil
        )
    }

    // MARK: - 小工具

    static func sessionExpired() -> PlatformRunResult {
        PlatformRunResult.failure("OPPO商城登录已过期，请重新登录", kind: .sessionExpired)
    }

    static func firstNonNil(_ values: [String?]) -> String? {
        for value in values {
            if let value { return value }
        }
        return nil
    }

    static func dictionary(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func jsonString(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1,
              let found = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[found])
    }
}

// MARK: - 失败分类

extension OppoDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。
    /// OPPO 商城的 403 是「未登录」（isLogin 回 403），判过期；断网 / 5xx 一律不判过期。
    static func failureKind(_ error: Error) -> FailureKind {
        if let e = error as? OppoError {
            switch e {
            case .http(let status):
                if status == 401 || status == 403 { return .sessionExpired }
                if status == 429 { return .rateLimited }
                if status >= 500 { return .serverChanged }
                return .unknown
            case .message:
                return .unknown
            }
        }
        return FailureKind.from(error)
    }
}