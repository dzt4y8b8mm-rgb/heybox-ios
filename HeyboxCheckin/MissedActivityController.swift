import Foundation
import ActivityKit

/// 「还有几个账号没签」的实时活动控制：主 App 只负责 start / update / end，
/// 界面由 HeyboxWidget 扩展渲染（SideStore 签名安装时扩展会一起签进包里）。
enum MissedActivityController {

    private static let enabledKey = "reminder-live-activity"

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var isSupported: Bool {
        if #available(iOS 16.2, *) { return true }
        return false
    }

    /// 有未完成就起一条（或就地更新已有的那条）。
    /// force = true 时无视「锁屏实时活动」开关，给设置里的调试按钮用。
    static func show(remaining: Int, total: Int, items: [String], force: Bool = false) async {
        guard force || enabled else { return }
        guard isSupported else { return }
        guard #available(iOS 16.2, *) else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            LogStore.warn("活动", "系统关闭了实时活动，跳过")
            return
        }

        let state = MissedActivityAttributes.ContentState(
            remaining: remaining,
            items: items,
            updatedAt: Date()
        )
        let content = ActivityContent(state: state, staleDate: nil)

        if let existing = Activity<MissedActivityAttributes>.activities.first {
            await existing.update(content)
            return
        }
        let attributes = MissedActivityAttributes(accountCount: max(total, remaining))
        do {
            _ = try Activity.request(attributes: attributes, content: content, pushType: nil)
            LogStore.info("活动", "已启动实时活动：\(remaining) 个未完成")
        } catch {
            LogStore.warn("活动", "启动失败：\(error.localizedDescription)")
        }
    }

    /// 全部完成就收掉，别让锁屏一直挂着一条过期状态。
    static func end() async {
        guard #available(iOS 16.2, *) else { return }
        for activity in Activity<MissedActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
