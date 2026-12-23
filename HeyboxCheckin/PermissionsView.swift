import SwiftUI
import UIKit
import UserNotifications
import ActivityKit

/// 设置页的「权限」栏：列出 App 真正会用到的系统权限，右侧按钮显示当前状态，点一下跳到系统设置。
struct PermissionsSection: View {

    @Environment(\.scenePhase) private var scenePhase

    @State private var notificationGranted: Bool?
    @State private var liveActivityAllowed: Bool?
    @State private var networkOK: Bool?
    @State private var probing = false
    @State private var lastProbeAt: Date?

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

            networkRow
        } header: {
            Text("权限")
        } footer: {
            Text("点右侧状态会跳到「设置 → 盒签」。iOS 不允许 App 直接打开某一项权限的子页面，进去后手动点一下对应开关，返回来自动刷新。\n\n网络那一项系统不提供查询接口，只能用一次真实请求测通不通：显示「不通」时再点一下会跳到系统设置里的无线数据开关。")
        }
        .onAppear {
            Task {
                await refresh()
                await probeNetwork()
            }
        }
        .onChange(of: scenePhase) { value in
            // 从系统设置返回：通知、实时活动重新读一遍，网络重新测一次。
            if value == .active {
                Task {
                    await refresh()
                    await probeNetwork(force: true)
                }
            }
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

    /// 网络这一项查不到系统状态，只能靠实际连通性判断；从设置回来会自动重测。
    private var networkRow: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("网络访问（无线数据）")
                Text("国行 iPhone 首次联网会问「允许使用无线数据」，要选允许。系统不给查询接口，这里用实际连通性判断。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button {
                handleNetworkTap()
            } label: {
                HStack(spacing: 3) {
                    if probing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text(networkLabel)
                        Image(systemName: networkOK == false ? "chevron.right" : "arrow.clockwise")
                            .font(.caption2)
                    }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(networkColor)
            }
            .buttonStyle(.plain)
            .disabled(probing)
        }
        .padding(.vertical, 2)
    }

    private var networkLabel: String {
        guard let networkOK else { return "检测" }
        return networkOK ? "通畅" : "不通"
    }

    private var networkColor: Color {
        guard let networkOK else { return .orange }
        return networkOK ? .green : .orange
    }

    /// 不通的时候再点一次才跳设置；通畅/未检测时点一下就是重测。
    private func handleNetworkTap() {
        if networkOK == false {
            openSystemSettings()
            return
        }
        Task { await probeNetwork(force: true) }
    }

    private func probeNetwork(force: Bool = false) async {
        guard !probing else { return }
        if !force, let last = lastProbeAt, Date().timeIntervalSince(last) < 60 { return }
        probing = true
        defer { probing = false }
        networkOK = await NetworkProbe.run()
        lastProbeAt = Date()
        LogStore.info("perm", "网络探测：\(networkOK == true ? "通" : "不通")")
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
