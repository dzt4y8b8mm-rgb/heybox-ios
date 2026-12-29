import Foundation
import CryptoKit

/// 百度贴吧协议层：照上游 `TiebaClient.kt` 逐项搬。
///
/// 登录走网页版抓 `BDUSS`（等价于账号密码，加密保存）；签到走老版移动端接口
/// `c.tieba.baidu.com`，参数按 key 升序拼成 `k=v` 串后加 `tiebaclient!!!` 做 MD5（大写）。
/// 关注的吧从 `c/f/forum/like` 分页拉，每页 200 个，`has_more` 决定要不要翻下一页。
struct TiebaDriver: PlatformDriver {

    static let platform: PlatformKind = .tieba

    // 走 c.tieba 的 https 入口：主域 `/dc/common/tbs` 会 301 到 http，iOS 的 ATS 不放行。
    static let tbsURL = "https://c.tieba.baidu.com/dc/common/tbs"
    static let userInfoURL = "https://tieba.baidu.com/f/user/json_userinfo"
    static let loginInfoURL = "https://zhidao.baidu.com/api/loginInfo"
    static let likeURL = "https://c.tieba.baidu.com/c/f/forum/like"
    static let signURL = "https://c.tieba.baidu.com/c/c/forum/sign"
    static let signKey = "tiebaclient!!!"

    /// 上游同款移动端 UA：这个接口按客户端 UA 走，桌面 UA 会拿到别的响应。
    static let ua = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"

    /// 连着打太快会被限流，上游是两个吧之间停 1.2 秒，这里一致。
    static let signInterval: UInt64 = 1_200_000_000

    /// 单次执行最多签多少个吧：关注太多时全签要好几分钟，先签前 N 个。
    static let defaultMaxForums = 100

    // MARK: - 错误

    enum TiebaError: LocalizedError {
        case sessionExpired
        case message(String)

        var errorDescription: String? {
            switch self {
            case .sessionExpired: return "登录已过期，请重新登录百度贴吧"
            case .message(let text): return text
            }
        }
    }

    // MARK: - 数据结构

    struct Forum {
        let id: String
        let name: String
    }

    struct BindingReport {
        let forums: [Forum]
        var bound: Bool { !forums.isEmpty }
        var detail: String {
            guard let first = forums.first else {
                return "没读到关注的贴吧，签到会跳过"
            }
            let extra = forums.count > 1 ? " 等 \(forums.count) 个" : ""
            return "\(first.name)\(extra)"
        }
    }

    // MARK: - 扫码（贴吧没有这条通道）

    func generateQR() async throws -> (url: String, key: String) {
        throw TiebaError.message("贴吧用网页登录，没有扫码通道")
    }

    func pollQR(key: String) async throws -> QrPoll {
        .failed("贴吧没有扫码登录")
    }

    // MARK: - 登录态

    private static var mobileHeaders: [String: String] {
        ["User-Agent": ua, "Referer": "https://tieba.baidu.com/"]
    }

    /// 校验 Cookie 并取 tbs。只用 `dc/common/tbs`：成熟签到脚本都拿它判登录态，
    /// `mo/q/newmoindex` 对会话要求更多，网页里明明登上了也会判失败。
    static func session(_ cookies: [String: String]) async throws -> String {
        let response = try await PlatformHTTP.get(tbsURL, cookies: cookies, headers: mobileHeaders)
        guard let json = response.json else {
            throw TiebaError.message("贴吧返回的不是 JSON")
        }
        let login: Bool
        switch json["is_login"] {
        case let flag as Bool: login = flag
        case let number as NSNumber: login = number.intValue == 1
        default: login = false
        }
        if !login { throw TiebaError.sessionExpired }
        let tbs = text(json["tbs"])
        guard !tbs.isEmpty else { throw TiebaError.message("贴吧没有返回 tbs") }
        return tbs
    }

    /// 贴吧昵称，账号列表里显示用；取不到就当没有，不影响签到。
    static func userName(_ cookies: [String: String]) async -> String? {
        if let response = try? await PlatformHTTP.get(userInfoURL, cookies: cookies, headers: mobileHeaders),
           let data = response.json?["data"] as? [String: Any] {
            let name = text(data["user_name"])
            if !name.isEmpty { return name }
        }
        if let response = try? await PlatformHTTP.get(loginInfoURL, cookies: cookies, headers: mobileHeaders) {
            let name = text(response.jsonObject["userName"])
            if !name.isEmpty { return name }
        }
        return nil
    }

    /// 用 BDUSS 的哈希做账号标识：明文 BDUSS 不能落进账号列表。
    static func accountId(for cookies: [String: String]) -> String? {
        let bduss = cookies["BDUSS"] ?? ""
        guard !bduss.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(bduss.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    // MARK: - 关注列表

    static func forums(_ cookies: [String: String]) async throws -> [Forum] {
        var seen: [String: Forum] = [:]
        var order: [String] = []
        var page = 1
        while page <= 20 {
            let form = [
                "BDUSS": cookies["BDUSS"] ?? "",
                "_client_type": "2",
                "_client_id": "wappc_1534235498291_488",
                "_client_version": "9.7.8.0",
                "_phone_imei": "000000000000000",
                "from": "1008621y",
                "page_no": "\(page)",
                "page_size": "200",
                "model": "MI+5",
                "net_type": "1",
                "timestamp": "\(Int(Date().timeIntervalSince1970))",
                "vcode_tag": "11",
            ]
            let response = try await PlatformHTTP.postForm(
                likeURL,
                form: signed(form),
                cookies: cookies,
                headers: mobileHeaders
            )
            guard let json = response.json else { break }
            if let list = json["forum_list"] as? [String: Any] {
                // 接口里是带连字符的 non-gconforum，写成下划线会漏掉绝大多数吧。
                for group in ["non-gconforum", "gconforum"] {
                    guard let items = list[group] as? [[String: Any]] else { continue }
                    for item in items {
                        let id = text(item["id"])
                        let name = text(item["name"])
                        let forbidden = text(item["is_forbidden"]) == "1"
                        guard !id.isEmpty, !name.isEmpty, !forbidden else { continue }
                        if seen[id] == nil {
                            seen[id] = Forum(id: id, name: name)
                            order.append(id)
                        }
                    }
                }
            }
            if text(json["has_more"]) != "1" { break }
            page += 1
        }
        LogStore.info("tieba", "关注贴吧 \(order.count) 个")
        return order.compactMap { seen[$0] }
    }

    // MARK: - 日常

    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult {
        let cookies = account.cookies
        guard !(cookies["BDUSS"] ?? "").isEmpty else {
            return .failure("缺少贴吧登录凭据，请重新登录", kind: .sessionExpired)
        }

        onStep?("sign", .running)
        let tbs: String
        do {
            tbs = try await Self.session(cookies)
        } catch TiebaError.sessionExpired {
            onStep?("sign", .failed)
            return .failure("登录已过期，请重新登录百度贴吧", kind: .sessionExpired)
        } catch {
            onStep?("sign", .failed)
            return .failure("校验登录态失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }

        let all: [Forum]
        do {
            all = try await Self.forums(cookies)
        } catch {
            onStep?("sign", .failed)
            return .failure("读取关注列表失败：\(error.localizedDescription)", kind: Self.failureKind(error))
        }
        guard !all.isEmpty else {
            // 一个吧都没关注 = 没有可签的任务：和资格检测口径一致记 skip，不当失败。
            onStep?("sign", .skipped)
            return PlatformRunResult(
                success: true,
                summary: "贴吧 没有关注的贴吧",
                tasks: ["sign": .skip],
                rewards: ["forums": 0]
            )
        }

        let targets = Array(all.prefix(Self.defaultMaxForums))
        LogStore.info("tieba", "开始签到 \(targets.count) 个吧（关注 \(all.count) 个）")

        var success = 0
        var already = 0
        var shielded = 0
        var failed: [String] = []

        for (index, forum) in targets.enumerated() {
            if index > 0 { try? await Task.sleep(nanoseconds: Self.signInterval) }
            do {
                let code = try await Self.signForum(forum, tbs: tbs, cookies: cookies)
                switch code {
                case "0": success += 1
                case "160002": already += 1
                case "340006": shielded += 1
                default: failed.append(forum.name)
                }
            } catch TiebaError.sessionExpired {
                onStep?("sign", .failed)
                return .failure("登录已过期，请重新登录百度贴吧", kind: .sessionExpired)
            } catch {
                failed.append(forum.name)
            }
            LogStore.info("tieba", "签到进度 \(index + 1)/\(targets.count) 成功 \(success) 已签 \(already) 失败 \(failed.count)")
        }

        let done = success + already
        var notes: [String] = ["\(done) 个吧已签到"]
        if !failed.isEmpty { notes.append("\(failed.count) 个失败") }
        if shielded > 0 { notes.append("\(shielded) 个被屏蔽") }
        if all.count > targets.count { notes.append("关注 \(all.count) 个吧，本次签到前 \(targets.count) 个") }
        if !failed.isEmpty {
            notes.append("失败：\(failed.prefix(3).joined(separator: "、"))\(failed.count > 3 ? " 等" : "")")
        }

        // 部分吧失败不算整次失败：签上了就算今天完成，失败数写进摘要，避免整天显示失败反复重试。
        // 全失败不记 finish：记 executed + 失败分类，否则完成度会把它算成「已完成」。
        let anyDone = done > 0
        onStep?("sign", anyDone ? .done : .failed)
        return PlatformRunResult(
            success: anyDone,
            summary: notes.joined(separator: " · "),
            tasks: ["sign": anyDone ? .finish : .executed],
            rewards: ["forums": Int64(done)],
            error: anyDone ? nil : (failed.isEmpty ? "关注的贴吧签到失败" : "有 \(failed.count) 个吧签到失败"),
            errorKind: anyDone ? nil : .unknown
        )
    }

    /// 单个吧签到，返回接口的 `error_code`。
    private static func signForum(_ forum: Forum, tbs: String, cookies: [String: String]) async throws -> String {
        let form = [
            "BDUSS": cookies["BDUSS"] ?? "",
            "_client_type": "2",
            "_client_version": "9.7.8.0",
            "_phone_imei": "000000000000000",
            "model": "MI+5",
            "net_type": "1",
            "fid": forum.id,
            "kw": forum.name,
            "tbs": tbs,
            "timestamp": "\(Int(Date().timeIntervalSince1970))",
        ]
        let response = try await PlatformHTTP.postForm(
            signURL,
            form: signed(form),
            cookies: cookies,
            headers: mobileHeaders
        )
        guard let json = response.json else { throw TiebaError.message("贴吧返回的不是 JSON") }
        return text(json["error_code"])
    }

    /// 参数签名：key 升序拼成 `k=v`，末尾接 `tiebaclient!!!` 后 MD5，大写。
    static func signed(_ form: [String: String]) -> [String: String] {
        let sorted = form.sorted { $0.key < $1.key }
        let raw = sorted.map { "\($0.key)=\($0.value)" }.joined()
        let digest = Insecure.MD5.hash(data: Data((raw + signKey).utf8))
        var out: [String: String] = form
        out["sign"] = digest.map { String(format: "%02X", $0) }.joined()
        return out
    }

    // MARK: - 账号页

    /// 关注列表进「绑定 / 关注」卡片：贴吧没有角色，卡片上显示关注了多少个吧。
    static func bindings(_ cookies: [String: String]) async throws -> [BindingReport] {
        let list = try await forums(cookies)
        return [BindingReport(forums: list)]
    }

    /// 只读探测：打一次 `dc/common/tbs` 就能判登录态，代价很小。
    static func probe(_ cookies: [String: String]) async -> AccountStatus {
        guard !(cookies["BDUSS"] ?? "").isEmpty else { return .expired }
        do {
            _ = try await session(cookies)
            return .ok
        } catch TiebaError.sessionExpired {
            return .expired
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - 小工具

    /// String 或数字都当字符串读：接口里 id、error_code 两种类型都出现过。
    private static func text(_ value: Any?) -> String {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        default: return ""
        }
    }
}

// MARK: - 失败分类

extension TiebaDriver {
    /// 异常 → 失败分类（纯逻辑，单测覆盖）。断网只能落到 `.network`，绝不判过期。
    static func failureKind(_ error: Error) -> FailureKind {
        if error is TiebaError { return .unknown }
        return FailureKind.from(error)
    }
}
