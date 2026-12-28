import Foundation
import CryptoKit

/// 网易云音乐协议层：照上游 `NeteaseClient.kt` 的网页端部分搬。
///
/// 网页登录拿 `MUSIC_U`（登录态）与 `__csrf`；每日签到走网页端
/// `GET /api/point/dailyTask?type=1`，再单独去云贝中心领一次云贝。
/// 黑胶乐签那套 weapi 加密接口（`weapi/vip-center-bff/...`）本版没移植，
/// 见 README「已知限制」。
struct NeteaseDriver: PlatformDriver {

    static let platform: PlatformKind = .netease

    static let dailyTaskURL = "https://music.163.com/api/point/dailyTask"
    static let accountURL = "https://music.163.com/api/nuser/account/get"
    static let yunbeiSignURL = "https://music.163.com/api/pointmall/user/sign"

    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    static let headers = [
        "User-Agent": ua,
        "Referer": "https://music.163.com/",
        "Accept": "application/json, text/plain, */*",
    ]

    struct UserInfo {
        var id: String
        var nickname: String?
    }

    // MARK: - 登录能力

    /// 上游支持扫码，但网易云扫码最近常被风控拦（8821），iOS 只做网页登录这一条稳的路。
    func generateQR() async throws -> (url: String, key: String) {
        throw PlatformError.message("网易云只支持网页登录")
    }

    func pollQR(key: String) async throws -> QrPoll {
        throw PlatformError.message("网易云只支持网页登录")
    }

    /// 账号 id：Cookie 里的 `userId`/`MUSIC_U` 派生。真实数字 id 由后台补一次。
    static func accountId(for cookies: [String: String]) -> String? {
        if let id = cookies["userId"], !id.isEmpty, id != "0" { return id }
        if let music = cookies["MUSIC_U"], !music.isEmpty {
            return AccountHash.short("netease:\(music)")
        }
        return nil
    }

    // MARK: - 账号

    static func account(_ cookies: [String: String]) async -> UserInfo? {
        do {
            let response = try await PlatformHTTP.postForm(
                accountURL,
                form: [:],
                cookies: cookies,
                headers: headers
            )
            guard let json = response.json else { return nil }
            guard let account = json["account"] as? [String: Any] else { return nil }
            guard let id = JsonText.string(account, "id"), id != "0" else { return nil }
            let nickname = JsonText.string(json["profile"] as? [String: Any] ?? [:], "nickname")
            return UserInfo(id: id, nickname: nickname)
        } catch {
            LogStore.warn("netease", "读取账号失败：\(error.localizedDescription)")
            return nil
        }
    }

    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        guard cookies["MUSIC_U"]?.isEmpty == false else { return .expired }
        do {
            let response = try await PlatformHTTP.postForm(
                accountURL,
                form: [:],
                cookies: cookies,
                headers: headers
            )
            guard let json = response.json else { return .unknown }
            if let account = json["account"] as? [String: Any],
               let id = JsonText.string(account, "id"), id != "0" {
                return .ok
            }
            let code = JsonText.int(json, "code") ?? -1
            let message = JsonText.string(json, "message") ?? JsonText.string(json, "msg") ?? ""
            // 301 / -462 是明确的登录失效码；文案只认这几种固定说法。
            // 原来这里是 `message.contains("登录")`，太宽——「登录频繁」这类也会被判过期。
            let sessionMarkers = ["登录已失效", "登录失效", "请重新登录", "未登录", "登录过期"]
            if code == 301 || code == -462 || sessionMarkers.contains(where: { message.contains($0) }) {
                return .expired
            }
            return .unknown
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        var jar = account.cookies
        guard jar["MUSIC_U"]?.isEmpty == false else {
            return PlatformRunResult.failure("网易云登录已过期，请重新登录", kind: .sessionExpired)
        }
        var refreshed: [String: String]?

        var tasks: [String: PlatformTaskState] = [:]
        var rewards: [String: Int64] = [:]
        var parts: [String] = []

        // 一、网页端成长值签到：安卓端的 type=0 已经停用，type=1 才是网页端。
        if options.contains("sign") {
            onStep?("sign", .running)
            do {
                let response = try await PlatformHTTP.get(
                    "\(Self.dailyTaskURL)?type=1",
                    cookies: jar,
                    headers: Self.headers
                )
                if !response.cookies.isEmpty {
                    for (key, value) in response.cookies { jar[key] = value }
                }
                let json = response.json ?? [:]
                let code = JsonText.int(json, "code") ?? 0
                let point = JsonText.int(json, "point") ?? 0
                if code == 200, point > 0 {
                    tasks["sign"] = .finish
                    rewards["point"] = point
                    parts.append("成长值 +\(point)")
                    LogStore.info("netease", "成长值签到成功 +\(point)")
                } else if code == -2 {
                    tasks["sign"] = .finish
                    parts.append("今天已签")
                } else if code == 301 {
                    tasks["sign"] = .executed
                    if !response.cookies.isEmpty { refreshed = jar }
                    return PlatformRunResult.failure("网易云登录已过期，请重新登录", kind: .sessionExpired)
                } else if code == 200 {
                    // 服务端关掉入口时也给 200，只拿 msg 说「暂不支持」：必须看到 point 才算签上
                    let note = JsonText.string(json, "msg") ?? "没有返回成长值"
                    tasks["sign"] = .executed
                    parts.append("成长值签到失败：\(note)")
                } else {
                    tasks["sign"] = .executed
                    parts.append("成长值签到失败（code \(code)）")
                }
            } catch {
                onStep?("sign", .failed)
                return PlatformRunResult(success: false, summary: "", tasks: ["sign": .executed],
                                         rewards: [:], labels: [:], balance: nil,
                                         error: "签到失败：\(error.localizedDescription)")
            }
            onStep?("sign", tasks["sign"] == .finish ? .done : .failed)
            try? await Task.sleep(nanoseconds: 600_000_000)
        }

        // 二、云贝中心签到：和成长值不是一个入口，失败也不影响上面那笔。
        if options.contains("yunbei") {
            onStep?("yunbei", .running)
            do {
                let response = try await PlatformHTTP.postForm(
                    Self.yunbeiSignURL,
                    form: [:],
                    cookies: jar,
                    headers: Self.headers
                )
                if !response.cookies.isEmpty {
                    for (key, value) in response.cookies { jar[key] = value }
                }
                let json = response.json ?? [:]
                let code = JsonText.int(json, "code") ?? -1
                let data = json["data"] as? [String: Any] ?? [:]
                let amount = JsonText.int(data, "yunbeiNum") ?? 0
                if code == 200 {
                    tasks["yunbei"] = .finish
                    if amount > 0 { rewards["yunbei"] = amount }
                    parts.append(amount > 0 ? "云贝 +\(amount)" : "云贝已领")
                } else if let msg = JsonText.string(json, "msg"), msg.contains("已") {
                    tasks["yunbei"] = .finish
                    parts.append("云贝已领")
                } else {
                    tasks["yunbei"] = .executed
                    parts.append("云贝签到失败（code \(code)）")
                }
                onStep?("yunbei", tasks["yunbei"] == .finish ? .done : .failed)
            } catch {
                LogStore.warn("netease", "云贝签到异常：\(error.localizedDescription)")
                tasks["yunbei"] = .executed
                parts.append("云贝签到失败")
                onStep?("yunbei", .failed)
            }
        }

        if !jar.isEmpty, jar != account.cookies { refreshed = jar }
        let anySuccess = tasks.values.contains(.finish)
        let summary = "网易云 " + parts.joined(separator: " · ")
        return PlatformRunResult(success: anySuccess,
                                 summary: summary,
                                 tasks: tasks,
                                 rewards: rewards,
                                 labels: [:],
                                 balance: nil,
                                 error: anySuccess ? nil : summary,
                                 refreshedCookies: refreshed)
    }
}

// MARK: - 失败分类

extension NeteaseDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。签到链路的过期是 code 301 / -462 判出来的，
    /// 这里只兜底层异常：URL 层算网络，其余不猜。
    static func failureKind(_ error: Error) -> FailureKind {
        FailureKind.from(error)
    }
}
