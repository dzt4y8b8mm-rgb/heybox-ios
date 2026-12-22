import Foundation

// MARK: - 任务

struct DailyTask {
    let id: String
    let title: String
    let state: String

    var isDone: Bool { state == "finish" }
}

struct TaskSnapshot {
    let tasks: [DailyTask]
    let exp: Int64
    let coin: Int64
    let battery: Int64?
    let level: Int64?
    let maxExp: Int64?

    func stateOf(_ id: String) -> String? {
        tasks.first { $0.id == id }?.state
    }

    func isFinished(_ id: String) -> Bool {
        stateOf(id) == "finish"
    }
}

/// 四个任务在界面上的固定顺序（与用户要求一致）。
enum TaskKind: String, CaseIterable, Identifiable, Sendable {
    case sign
    case sharePost
    case shareComment
    case shareGame

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sign: return "每日签到"
        case .sharePost: return "分享帖子"
        case .shareComment: return "分享评论"
        case .shareGame: return "分享游戏"
        }
    }

    /// 上游任务列表里的 task_id；签到任务的 id 就是 sign。
    var taskId: String {
        switch self {
        case .sign: return "sign"
        case .sharePost: return "1"
        case .shareComment: return "31"
        case .shareGame: return "19"
        }
    }

    /// 实际执行顺序：分享游戏与分享评论共用同一份推荐游戏列表，放在一起能少拉一次。
    static let runOrder: [TaskKind] = [.sign, .sharePost, .shareGame, .shareComment]
}

// MARK: - 分享素材

enum ShareContent {
    case link(linkId: String, hSrc: String)
    case gameDetail(appId: String, hSrc: String)
    case gameComment(linkId: String)

    var src: String {
        switch self {
        case .link: return "link"
        case .gameDetail: return "game_detail"
        case .gameComment: return "game_comment"
        }
    }

    func addition() -> [String: Any] {
        switch self {
        case let .link(linkId, hSrc):
            return ["src": src, "link_id": linkId, "h_src": hSrc]
        case let .gameDetail(appId, hSrc):
            return ["src": src, "app_id": appId, "h_src": hSrc]
        case let .gameComment(linkId):
            return ["src": src, "link_id": linkId]
        }
    }

    var summary: String {
        switch self {
        case let .link(linkId, _): return "帖子 \(linkId)"
        case let .gameDetail(appId, _): return "游戏 \(appId)"
        case let .gameComment(linkId): return "评论 \(linkId)"
        }
    }
}

// MARK: - 解析

enum TaskParser {

    static let shareIds = ["1", "19", "31"]

    /// 任务列表解析。规则与上游 TaskParser.snapshot 逐条对齐：
    /// 账号必须与本地一致（否则视为登录过期），只取「每日任务」分组。
    static func snapshot(_ root: [String: Any], account: String) throws -> TaskSnapshot {
        guard let user = root["user"] as? [String: Any] else {
            throw HeyboxError.response("任务列表缺少 user 字段")
        }
        let userid = stringValue(user["userid"])
        if !account.isEmpty, userid != account {
            throw HeyboxError.sessionExpired
        }

        guard let groups = root["task_list"] as? [[String: Any]] else {
            throw HeyboxError.response("任务列表为空")
        }

        var daily: [[String: Any]]?
        for group in groups where stringValue(group["title"]) == "每日任务" {
            daily = group["tasks"] as? [[String: Any]] ?? []
            break
        }
        guard let dailyTasks = daily, !dailyTasks.isEmpty else {
            throw HeyboxError.response("每日任务列表为空")
        }

        var tasks: [DailyTask] = []
        tasks.reserveCapacity(dailyTasks.count)
        for item in dailyTasks {
            let extra = item["report_extra"] as? [String: Any]
            let id = stringValue(extra?["task_id"])
            tasks.append(
                DailyTask(
                    id: id.isEmpty ? "sign" : id,
                    title: stringValue(item["title"]),
                    state: stringValue(item["state"])
                )
            )
        }

        // level_info 只用来展示经验与 H 币，缺了不该阻断任务执行。
        let level = user["level_info"] as? [String: Any] ?? [:]

        return TaskSnapshot(
            tasks: tasks,
            exp: int64(level["exp"]) ?? 0,
            coin: int64(level["coin"]) ?? 0,
            battery: int64(user["battery"]),
            level: int64(level["level"]),
            maxExp: int64(level["max_exp"])
        )
    }

    /// 帖子候选：links[].linkid|link_id + h_src
    static func posts(_ root: [String: Any]) -> [(linkId: String, hSrc: String)] {
        guard let links = root["links"] as? [[String: Any]] else { return [] }
        var out: [(String, String)] = []
        for item in links {
            let linkId = stringValue(item["linkid"]).isEmpty
                ? stringValue(item["link_id"])
                : stringValue(item["linkid"])
            let hSrc = stringValue(item["h_src"])
            if !linkId.isEmpty, !hSrc.isEmpty { out.append((linkId, hSrc)) }
        }
        return out
    }

    /// 游戏候选：递归找 appid + h_src，推荐列表结构层级不固定。
    static func games(_ root: [String: Any]) -> [(appId: String, hSrc: String)] {
        var out: [(String, String)] = []
        collectGames(root as Any, into: &out)
        return out
    }

    private static func collectGames(_ node: Any, into output: inout [(String, String)]) {
        if let dict = node as? [String: Any] {
            let appId = stringValue(dict["appid"])
            let hSrc = stringValue(dict["h_src"])
            if !appId.isEmpty, !hSrc.isEmpty, !output.contains(where: { $0.0 == appId }) {
                output.append((appId, hSrc))
            }
            for key in dict.keys {
                collectGames(dict[key] as Any, into: &output)
            }
        } else if let array = node as? [Any] {
            for item in array { collectGames(item, into: &output) }
        }
    }

    /// 游戏评论候选：links[].linkid + userid
    static func reviews(_ root: [String: Any]) -> [(userid: String, linkId: String)] {
        guard let links = root["links"] as? [[String: Any]] else { return [] }
        var out: [(String, String)] = []
        for item in links {
            let linkId = stringValue(item["linkid"]).isEmpty
                ? stringValue(item["link_id"])
                : stringValue(item["linkid"])
            let userid = stringValue(item["userid"])
            if !linkId.isEmpty, !userid.isEmpty { out.append((userid, linkId)) }
        }
        return out
    }

    static func reviewLinkId(_ root: [String: Any]) -> String? {
        guard let detail = root["comment_detail"] as? [String: Any] else { return nil }
        let id = stringValue(detail["linkid"]).isEmpty
            ? stringValue(detail["link_id"])
            : stringValue(detail["linkid"])
        return id.isEmpty ? nil : id
    }

    /// 上报事件体。tap 用 type 4，其余 3；非 show 事件额外带 plat 与 h_session_id。
    static func shareEventJson(
        action: String,
        content: ShareContent,
        sessionId: String,
        timeSec: Int64
    ) throws -> String {
        guard ["show", "tap", "success"].contains(action) else {
            throw HeyboxError.input("未知分享事件 \(action)")
        }
        var addition = content.addition()
        if action != "show" {
            addition["plat"] = "WechatSession"
            addition["h_session_id"] = sessionId
        }
        let event: [String: Any] = [
            "type": action == "tap" ? "4" : "3",
            "path": "/share/behavior/\(action)",
            "time": String(timeSec),
            "addition": addition,
        ]
        let body: [String: Any] = ["events": [event]]
        let data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw HeyboxError.response("上报事件序列化失败")
        }
        return text
    }

    // MARK: 值转换

    static func stringValue(_ any: Any?) -> String {
        switch any {
        case let v as String:
            return v.trimmingCharacters(in: .whitespacesAndNewlines)
        case let v as Int: return String(v)
        case let v as Int64: return String(v)
        case let v as Double: return String(Int64(v))
        case let v as NSNumber: return v.stringValue
        default: return ""
        }
    }

    static func int64(_ any: Any?) -> Int64? {
        switch any {
        case let v as Int: return Int64(v)
        case let v as Int64: return v
        case let v as Double: return Int64(v)
        case let v as NSNumber: return v.int64Value
        case let v as String:
            let t = v.trimmingCharacters(in: .whitespaces)
            return Int64(t)
        default: return nil
        }
    }
}
