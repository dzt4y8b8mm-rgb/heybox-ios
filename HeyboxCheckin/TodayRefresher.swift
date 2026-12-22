import SwiftUI

/// 打开 App 时把每个账号的今日完成情况拉一遍。
/// 一个账号只打一次「任务列表」接口，同时拿到登录状态、四件完成情况和 H 币余额。
@MainActor
enum TodayRefresher {

    private static var lastRun: Date?

    /// 启动 / 回到前台 / 切页时调用；60 秒内不重复打接口，除非 force。
    static func refreshAll(_ state: AppState, force: Bool = false) async {
        let accounts = AccountStore.all()
        guard !accounts.isEmpty else { return }
        if !force, let last = lastRun, Date().timeIntervalSince(last) < 60 { return }
        lastRun = Date()

        for account in accounts {
            await refresh(state, account: account)
        }
    }

    static func refresh(_ state: AppState, account: StoredAccount) async {
        guard !state.refreshing.contains(account.id) else { return }
        state.refreshing.insert(account.id)
        state.accountStatus[account.id] = .checking

        let result = await AccountProbe.refresh(account.config)

        state.accountStatus[account.id] = result.status
        if let snapshot = result.snapshot {
            state.snapshots[account.id] = snapshot
        }
        if result.status == .ok {
            state.taskDone[account.id] = result.done
            DailyCache.setHeyboxDone(account.id, result.done)
        }
        state.refreshing.remove(account.id)
    }
}
