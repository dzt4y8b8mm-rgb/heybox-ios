import Foundation

/// 一个任务槽的资格判定：会员 / 绑定这类「不是人人都能做」的任务，跑之前先用只读接口确认。
///
/// - `eligible`：有资格 → 照常进分母、照常跑
/// - `notEligible`：没资格（没开会员 / 没绑角色 / 企业号 / 当天没活动）→ 行上写「不适用」，
///   开关置灰关闭、不进分母、自动执行跳过；手动执行照跑（可能刚开会员，服务端说了算）
/// - `unknown`：还没检测，或这次没查到（断网 / 风控 / 缺 ltoken）→ **不判「不适用」**，照旧跑
enum SlotEligibility: Equatable, Codable {
    case eligible
    case notEligible(reason: String)
    case unknown

    /// 今天「不适用」：不进分母、开关置灰、自动跳过。
    var isNotEligible: Bool {
        if case .notEligible = self { return true }
        return false
    }

    /// 「不适用」那一行的小字：为什么没资格（需要超级会员 / 未绑定角色 / …）。
    var reason: String? {
        if case .notEligible(let reason) = self { return reason }
        return nil
    }
}

/// 一次资格检测的结果（可整份缓存，按天过期）。
struct EligibilityReport: Equatable, Codable {
    /// 槽 → 资格。没出现的槽按「未知」处理，不会被当成不适用。
    var slots: [String: SlotEligibility] = [:]
    /// 绑定卡片的行（只有米游社 / 库街区 / 贴吧 / 森空岛有）。
    var rows: [EligibilityRow] = []
    /// 米游社缺 ltoken 时单独提示去补 stoken。
    var needsStoken: Bool = false

    /// 这次查到了槽的结论（哪怕都是 unknown）。一个都没有说明什么都没查到，
    /// 不能拿它覆盖当天已有的结论（一次断网不该把「不适用」冲回分母）。
    var hasVerdicts: Bool { !slots.isEmpty }

    /// 今天「不适用」的槽（不进分母、自动跳过）。
    var notEligibleSlots: Set<String> {
        Set(slots.filter { $0.value.isNotEligible }.keys)
    }
}

/// 绑定卡片的一行：哪个游戏、绑没绑、绑的是谁。
struct EligibilityRow: Identifiable, Equatable, Codable {
    let id: String
    let label: String
    let bound: Bool
    let detail: String
}

extension PlatformKind {
    /// 这个平台有「会员 / 绑定」这类资格门槛，详情页给一张资格卡片（可重新检测）。
    /// 和 `PlatformCheckinService.eligibility` 的 switch 一一对应，别只加一边。
    var hasEligibilityCheck: Bool {
        switch self {
        case .mihoyo, .kuro, .tieba, .skland, .bilibili, .baidupan, .workbuddy, .netease, .weibo:
            return true
        default:
            return false
        }
    }
}