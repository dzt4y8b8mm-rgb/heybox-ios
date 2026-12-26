import Foundation
import CryptoKit

/// 夸克网盘每日签到（签到领空间）。
///
/// 和别的平台最大的不同：**夸克不接受「拿网页 Cookie 直接签」**。它的签到接口要
/// App 抓包 URL 里的 `kps` / `sign` / `vcode`（UC 风控 SDK 生成的移动端参数），
/// 社区里几份实现（Liu8Can/Quark_Auto_Check_In、smallfawn/QLScriptPublic 等）都是走
/// `drive-m.quark.cn` 这套域名 + 这三件套。所以这个平台的「登录」就是粘一次抓包 URL。
///
/// 粘进来先打一次 `growth/info` 验参数：能读到成长信息就说明这组参数还活着，
/// 读不到直接告诉用户重新抓，不用等到第二天签到失败才发现。
struct QuarkDriver: PlatformDriver {

    static let platform: PlatformKind = .quark

    static let mobile = "https://drive-m.quark.cn"
    static let infoPath = "/1/clouddrive/capacity/growth/info"
    static let signPath = "/1/clouddrive/capacity/growth/sign"

    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static let keyKps = "kps"
    static let keySign = "sign"
    static let keyVcode = "vcode"
    static let requiredKeys = [keyKps, keySign, keyVcode]

    enum QuarkError: LocalizedError {
        /// 抓包参数过期 / 被风控判掉：只能重新抓一次。
        case paramsExpired
        case message(String)

        var errorDescription: String? {
            switch self {
            case .paramsExpired:
                return "夸克的签到参数已失效，请在夸克 App 里重新抓一次签到链接再粘进来"
            case .message(let text):
                return text
            }
        }
    }

    // MARK: - 抓包参数

    /// 从抓包 URL（或 `kps=..;sign=..;vcode=..` 这种手写串）里抽参数。
    /// 只做一次百分号解码，字面量 `+` 原样保留——夸克的 kps 里真的会出现 `+`。
    static func parseParams(_ raw: String) -> [String: String] {
        var out: [String: String] = [:]
        let unified = raw
            .replacingOccurrences(of: ";", with: "&")
            .replacingOccurrences(of: "\n", with: "&")
        for chunk in unified.split(separator: "&") {
            let item = chunk.trimmingCharacters(in: .whitespaces)
            guard let index = item.firstIndex(of: "=") else { continue }
            let name = String(item[item.startIndex..<index])
            var value = String(item[item.index(after: index)...])
            // 域名段（`https://…/reward?pr`）会被当成一个键，带 `/` 或 `?` 的直接跳过
            guard !name.isEmpty, !value.isEmpty,
                  !name.contains("/"), !name.contains("?"), !name.hasPrefix("http") else { continue }
            if let decoded = value.removingPercentEncoding { value = decoded }
            out[name] = value
        }
        return out
    }

    /// 从一整段抓包文本里挑候选链接。
    /// 用户在 Stream 里往往复制了一堆请求，这里把「域名是 quark.cn + 路径带 growth/capacity + 参数齐三件套」
    /// 的挑出来，剩下的噪声丢掉；一条都挑不到就返回空。
    static func candidateLinks(in raw: String) -> [(link: String, params: [String: String])] {
        var out: [(link: String, params: [String: String])] = []
        let pattern = #"https?://[^\s"'<>]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return out }
        let text = raw as NSString
        for match in regex.matches(in: raw, range: NSRange(location: 0, length: text.length)) {
            let link = text.substring(with: match.range)
            let lower = link.lowercased()
            guard lower.contains("quark.cn"), lower.contains("growth") || lower.contains("capacity") else { continue }
            let params = parseParams(link)
            guard hasRequired(params) else { continue }
            if !out.contains(where: { $0.link == link }) { out.append((link: link, params: params)) }
        }
        return out
    }

    /// 候选链接的短标签：路径末两段 + kps 开头几位，够用户分清是哪条。
    static func linkTag(_ link: String, params: [String: String]) -> String {
        let path = link.split(separator: "?").first.map(String.init) ?? link
        let tail = path.split(separator: "/").suffix(2).joined(separator: "/")
        let kps = params[keyKps] ?? ""
        let head = kps.isEmpty ? "" : " · kps " + String(kps.prefix(6))
        return tail + head
    }

    static func hasRequired(_ params: [String: String]) -> Bool {
        requiredKeys.allSatisfy { !(params[$0] ?? "").isEmpty }
    }

    /// 拼接请求地址：固定 `pr=ucpro&fr=pc`，其余抓到的参数原样带上。
    static func url(_ path: String, params: [String: String]) -> String {
        var query = "pr=ucpro&fr=pc&uc_param_str="
        for key in params.keys.sorted() {
            query += "&\(key)=\(PlatformHTTP.formEncode(params[key] ?? ""))"
        }
        return "\(mobile)\(path)?\(query)"
    }

    static func headers() -> [String: String] {
        [
            "user-agent": ua,
            "accept": "application/json, text/plain, */*",
            "content-type": "application/json",
            "origin": "https://pan.quark.cn",
            "referer": "https://pan.quark.cn/",
        ]
    }

    // MARK: - 接口

    /// 成长信息：`data.cap_sign` 里是签到进度，`data.total_capacity` 是总容量（字节）。
    static func growthInfo(_ params: [String: String]) async throws -> [String: Any] {
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.get(url(infoPath, params: params), headers: headers())
        } catch {
            throw QuarkError.message("连不上夸克：\(error.localizedDescription)")
        }
        try checkAuth(response)
        guard let json = response.json else {
            throw QuarkError.message("夸克返回了无法解析的内容")
        }
        let code = JsonText.int(json, "code") ?? -1
        if code != 0 {
            let message = JsonText.string(json, "message") ?? ""
            throw QuarkError.message(message.isEmpty ? "夸克返回 code=\(code)" : message)
        }
        guard let data = json["data"] as? [String: Any] else {
            throw QuarkError.paramsExpired
        }
        return data
    }

    /// 签到。返回这次领到的空间（字节）。
    static func doSign(_ params: [String: String]) async throws -> Int64 {
        let response: PlatformHTTP.Response
        do {
            response = try await PlatformHTTP.postJSON(
                url(signPath, params: params),
                body: "{\"sign_cyclic\":true}",
                headers: headers()
            )
        } catch {
            throw QuarkError.message("连不上夸克：\(error.localizedDescription)")
        }
        try checkAuth(response)
        guard let json = response.json else {
            throw QuarkError.message("夸克返回了无法解析的内容")
        }
        let code = JsonText.int(json, "code") ?? -1
        if code != 0 {
            let message = JsonText.string(json, "message") ?? ""
            if message.contains("已签到") || message.contains("签到过") {
                return 0
            }
            throw QuarkError.message(message.isEmpty ? "签到失败（code=\(code)）" : message)
        }
        let data = json["data"] as? [String: Any] ?? [:]
        return JsonText.int(data, "sign_daily_reward") ?? 0
    }

    /// 401/403、或者带 `code` 但状态码不对，一律按「参数失效」处理。
    private static func checkAuth(_ response: PlatformHTTP.Response) throws {
        if response.status == 401 || response.status == 403 { throw QuarkError.paramsExpired }
        if let code = response.json.flatMap({ JsonText.int($0, "code") }),
           code == 31001 || code == 10001 || code == 10003 {
            throw QuarkError.paramsExpired
        }
    }

    // MARK: - 登录态

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        guard hasRequired(cookies) else { return .expired }
        do {
            _ = try await growthInfo(cookies)
            return .ok
        } catch QuarkError.paramsExpired {
            return .expired
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func accountId(for params: [String: String]) -> String? {
        guard let kps = params[keyKps], !kps.isEmpty else { return nil }
        return AccountHash.short("quark:\(kps)")
    }

    /// 参数里带上昵称就顺手用（抓包 URL 里一般没有，留空让用户自己改备注）。
    static func nickname(from info: [String: Any]) -> String? {
        guard let name = JsonText.string(info, "nickname"), !name.isEmpty else { return nil }
        return name
    }

    // MARK: - 日常

    func generateQR() async throws -> (url: String, key: String) {
        throw QuarkError.message("夸克网盘只支持粘贴签到参数，没有扫码")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw QuarkError.message("夸克网盘只支持粘贴签到参数，没有扫码")
    }

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        let params = account.cookies
        guard Self.hasRequired(params) else {
            return PlatformRunResult.failure("夸克网盘还没有签到参数，先粘一次抓包链接", expired: true)
        }
        onStep?("sign", .running)

        let info: [String: Any]
        do {
            info = try await Self.growthInfo(params)
        } catch QuarkError.paramsExpired {
            onStep?("sign", .failed)
            return PlatformRunResult.failure("夸克参数已失效，重新抓一次签到链接再粘进来", expired: true)
        } catch {
            onStep?("sign", .failed)
            return PlatformRunResult.failure("签到失败：\(error.localizedDescription)")
        }

        let cap = info["cap_sign"] as? [String: Any] ?? [:]
        let signedToday = (JsonText.int(cap, "sign_daily") ?? 0) == 1
        let progress = JsonText.int(cap, "sign_progress") ?? 0
        let target = JsonText.int(cap, "sign_target") ?? 0
        let totalBytes = JsonText.int(info, "total_capacity") ?? 0
        let capacityMb = totalBytes / 1024 / 1024

        var rewardBytes = JsonText.int(cap, "sign_daily_reward") ?? 0
        if !signedToday {
            do {
                rewardBytes = try await Self.doSign(params)
            } catch {
                onStep?("sign", .failed)
                return PlatformRunResult.failure("签到失败：\(error.localizedDescription)")
            }
        }
        let rewardMb = rewardBytes / 1024 / 1024

        var rewards: [String: Int64] = ["signed": 1]
        if rewardMb > 0 { rewards["bonus"] = rewardMb }
        if capacityMb > 0 { rewards["capacity"] = capacityMb }

        let streak = target > 0 ? "（连签 \(signedToday ? progress : progress + 1)/\(target)）" : ""
        let summary: String
        if signedToday && rewardMb == 0 {
            summary = "夸克网盘 今日已签到\(streak)"
        } else if rewardMb > 0 {
            summary = "夸克网盘 签到成功 +\(rewardMb) MB\(streak)"
        } else {
            summary = "夸克网盘 签到成功\(streak)"
        }
        onStep?("sign", .done)
        LogStore.info("quark", summary)
        return PlatformRunResult(success: true,
                                 summary: summary,
                                 tasks: ["sign": .finish],
                                 rewards: rewards,
                                 labels: [:],
                                 balance: capacityMb > 0 ? capacityMb : nil,
                                 error: nil,
                                 sessionExpired: false,
                                 refreshedCookies: nil)
    }
}
