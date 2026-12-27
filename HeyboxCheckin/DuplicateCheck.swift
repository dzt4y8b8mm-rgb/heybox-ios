import Foundation

/// 「这次登录算不算重复添加」的判定。
///
/// 这段逻辑原本散在三个 SwiftUI 视图里（网页登录 Sheet、扫码 Sheet、小黑盒短信页），
/// 改错一次就是「改 A 坏 B」——2026-12-27 重登误弹「已经添加过了」就是这么来的：
/// 三处都只按「平台 + 账号 ID」判，没排除「我正在重登的就是这个号」。
/// 抽成纯函数单独放，一是三处口径必须完全一致，二是能被单测盯住。
enum DuplicateCheck {

    enum Outcome: Equatable {
        /// 可以往下写：列表里本来没有这个号，或者这正是重登的目标（刷新凭据）。
        case proceed
        /// 这个号已经在列表里，而且不是正在重登的那个：提示「已经添加过了」，不写。
        case alreadyAdded(accountId: String)
        /// 本来在重登 A，结果登成了 B，且 B 还不在列表里：问一句要不要把 B 加进来。
        case otherAccount(accountId: String)
    }

    /// - Parameters:
    ///   - existing: 该平台/该账号体系里已在列表中的 id 集合，格式 `平台:账号`。
    ///   - candidate: 这次登录拿到的 id，格式同上。
    ///   - reloginId: 正在重登的目标 id（`平台:账号`）；普通添加传 nil。
    static func outcome(existing: Set<String>, candidate: String, reloginId: String?) -> Outcome {
        let target = (reloginId?.isEmpty == false) ? reloginId : nil
        // 重登自己：这是刷新凭据，不能算重复。
        if candidate == target { return .proceed }
        // 登成了列表里已有的另一个号。
        if existing.contains(candidate) { return .alreadyAdded(accountId: candidate) }
        // 有重登目标却登成了别的号，且那个号还不在列表里。
        if target != nil { return .otherAccount(accountId: candidate) }
        return .proceed
    }

    /// 拼出判定用的 id。`PlatformAccount.id` 就是这个格式，别在两处各拼一次。
    static func id(platform: String, accountId: String) -> String {
        "\(platform):\(accountId)"
    }
}
