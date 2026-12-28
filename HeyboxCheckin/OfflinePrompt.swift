import Foundation

/// 断网提示的配额：**只管自动触发的入口**，用户主动点执行不占配额。
///
/// 这条口径 2026-12-28 真机后改过：原来三个入口共用一个配额，结果是启动那一下把名额用掉，
/// 用户接着点「执行」时 `claim()` 返回 false，提示就退化成页面最下面的小字——
/// 用户明明是在找结果，却只看到一行字。现在的分工：
/// - **自动入口**（进主界面、回前台）走 `claim()`：同一段离线只弹一次，不刷屏；
/// - **主动入口**（单账号执行、一键执行）不问配额，`needsAlertForUserAction()` 恒为 true：
///   用户点一次就弹一次，连点两次弹两次，这不是打扰而是回答他；
/// - 快捷指令那种没有界面的入口只探测、**不 claim**，不会提前把配额用掉。
///
/// 周期仍由 `NetworkGate.episode` 维护（在线 → 离线才 +1）：同一段离线自动入口只弹一次，
/// 断一次、恢复、再断是新周期，会再弹一次。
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

    /// 用户主动点执行（单账号 / 一键）时要不要弹：永远要。
    ///
    /// 单独留一个函数是为了能被测试断言住——一旦有人把它改成「也看配额」，
    /// 就又会出现「点了执行只看到页面小字」这条真机 bug。
    static func needsAlertForUserAction() -> Bool { true }

    /// 测试用：清掉「已经弹过」的记录。
    static func reset() {
        shownEpisode = 0
    }
}
