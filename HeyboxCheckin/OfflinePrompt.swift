import Foundation

/// 断网弹窗的配额：同一段离线只弹第一次。
///
/// 为什么需要它：启动检测、单账号执行、一键执行三个入口都会在没网时想弹一句，
/// 如果各弹各的，用户点三次执行就被弹三次。这里把「这段离线提示过没有」记在内存里，
/// 三个入口先问 `claim()`，拿到 true 的那个负责弹，其余直接静默返回。
///
/// 周期由 `NetworkGate.episode` 维护（在线 → 离线才 +1），所以：
/// - 同一段离线：只弹一次；
/// - 断一次、恢复、再断：是新周期，会再弹一次；
/// - 快捷指令那种没有界面的入口只探测、**不 claim**，不会提前把配额用掉。
@MainActor
enum OfflinePrompt {

    private static var shownEpisode = 0

    /// 这段离线还没弹过就返回 true，并记下已弹到哪个周期。
    static func claim() -> Bool {
        let now = NetworkGate.episode
        guard now > 0, now > shownEpisode else { return false }
        shownEpisode = now
        return true
    }

    /// 测试用：清掉「已经弹过」的记录。
    static func reset() {
        shownEpisode = 0
    }
}
