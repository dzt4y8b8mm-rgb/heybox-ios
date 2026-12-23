import SwiftUI
import UIKit
import UserNotifications
import ActivityKit

/// 设置页的「权限」栏：列出 App 真正会用到的系统权限，右侧按钮显示当前状态，点一下跳到系统设置。
struct PermissionsSection: View {

    @Environment(\.scenePhase) private var scenePhase

    @State private var notificationGranted: Bool?
    @State private var liveActivityAllowed: Bool?

    var body: some View {
        Section {
            row(
                title: "通知",
                detail: "到点提醒靠它弹出来，关掉就收不到任何提醒。",
                granted: notificationGranted
            )
            row(
                title: "实时活动",
                detail: "灵动岛和锁屏上那张「还差几个」的卡片需要它。",
                granted: liveActivityAllowed
            )

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("网络访问（无线数据）")
                    Text("国行 iPhone 首次联网会问「允许使用无线数据」，要选允许。系统不给查询接口，只能到 设置 → 盒签 → 无线数据 里看。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button {
                    openSystemSettings()
                } label: {
                    HStack(spacing: 2) {
                        Text("去确认")
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
            }
            .padding(.vertical, 2)
        } header: {
            Text("权限")
        } footer: {
            Text("点右侧状态会跳到「设置 → 盒签」。iOS 不允许 App 直接打开某一项权限的子页面，进去后手动点一下对应开关，返回来自动刷新状态。")
        }
        .onAppear {
            Task { await refresh() }
        }
        .onChange(of: scenePhase) { value in
            if value == .active { Task { await refresh() } }
        }
    }

    private func row(title: String, detail: String, granted: Bool?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button {
                openSystemSettings()
            } label: {
                HStack(spacing: 2) {
                    Text(label(for: granted))
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(color(for: granted))
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }

    private func label(for granted: Bool?) -> String {
        guard let granted else { return "检测中" }
        return granted ? "已授权" : "未授权"
    }

    private func color(for granted: Bool?) -> Color {
        guard let granted else { return .secondary }
        return granted ? .green : .orange
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    private func refresh() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            notificationGranted = true
        case .denied:
            notificationGranted = false
        case .notDetermined:
            notificationGranted = false
        @unknown default:
            notificationGranted = false
        }
        liveActivityAllowed = ActivityAuthorizationInfo().areActivitiesEnabled
    }
}
