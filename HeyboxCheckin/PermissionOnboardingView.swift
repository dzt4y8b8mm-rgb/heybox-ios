import SwiftUI
import UIKit
import UserNotifications
import ActivityKit

/// 首次启动第二步：授权权限。
/// 只列真正用到的两项（通知、实时活动），网络访问在 iOS 上不需要授权，写清楚避免误会。
struct PermissionOnboardingView: View {

    var onFinished: () -> Void

    @Environment(\.scenePhase) private var scenePhase

    @State private var notificationGranted: Bool?
    @State private var liveActivityOn: Bool?
    @State private var busy = false

    @State private var showSkipAlert = false
    @State private var showSettingAlert = false
    @State private var settingAlertTitle = ""
    @State private var settingAlertMessage = ""

    private static let seenKey = "permission-onboarding-v1"

    static var hasSeen: Bool {
        UserDefaults.standard.bool(forKey: seenKey)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("还差两步")
                        .font(.system(size: 30, weight: .bold))
                    Text("盒签只用到下面两项权限，都是为了不漏签。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)

                permissionCard(
                    icon: "bell.badge",
                    title: "通知",
                    detail: "到点没签完时弹提醒。不开的话，签到本身照常，只是到了时间不会有人喊你。",
                    granted: notificationGranted
                )

                permissionCard(
                    icon: "rectangle.on.rectangle",
                    title: "实时活动",
                    detail: "锁屏和灵动岛上那张「还差几个账号」的卡片。不开的话，只影响这块卡片，签到不受影响。",
                    granted: liveActivityOn
                )

                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "wifi")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("网络访问")
                            .font(.subheadline.weight(.semibold))
                        Text("签到要连小黑盒和哔哩哔哩。iOS 不限制 App 联网，这一项不需要你授权，装好就是通的。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Text("自动")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(.tertiarySystemFill).opacity(0.5))
                )

                Text("两项都可以以后再开：「设置 → 关于 → 权限」里点右侧的状态就能直接跳到系统设置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 8)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                Button {
                    Task { await requestAll() }
                } label: {
                    HStack(spacing: 8) {
                        if busy { ProgressView().controlSize(.small).tint(.white) }
                        Text("开启权限")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.orange)
                    )
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(busy)

                Button {
                    showSkipAlert = true
                } label: {
                    Text("暂时跳过")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(.ultraThinMaterial)
        }
        .onAppear { Task { await refresh() } }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await refresh() } }
        }
        .alert("可以先跳过", isPresented: $showSkipAlert) {
            Button("知道了") { finish() }
            Button("现在去开") {
                openSystemSettings()
                finish()
            }
        } message: {
            Text("以后想开：设置 → 关于 → 权限，点右侧的「未授权」就会跳到系统设置里对应的开关。不会再来打扰你。")
        }
        .alert(settingAlertTitle, isPresented: $showSettingAlert) {
            Button("稍后") { finish() }
            Button("去设置") {
                openSystemSettings()
                finish()
            }
        } message: {
            Text(settingAlertMessage)
        }
    }

    // MARK: 组件

    private func permissionCard(
        icon: String,
        title: String,
        detail: String,
        granted: Bool?
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if granted == true {
                Label("已开启", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
            } else {
                Button {
                    openSystemSettings()
                } label: {
                    Text(granted == nil ? "检测中" : "未开启")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .disabled(granted == nil)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color(.separator).opacity(0.35), lineWidth: 1)
                )
        )
    }

    // MARK: 动作

    private func refresh() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            notificationGranted = true
        default:
            notificationGranted = false
        }
        liveActivityOn = ActivityAuthorizationInfo().areActivitiesEnabled
    }

    private func requestAll() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }

        _ = try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])
        try? await Task.sleep(nanoseconds: 300_000_000)
        await refresh()

        if notificationGranted == false {
            settingAlertTitle = "通知没有打开"
            settingAlertMessage = "系统里通知被关掉了，到点提醒弹不出来。可以现在去开，也可以以后在「设置 → 关于 → 权限」里开。"
            showSettingAlert = true
            return
        }

        if liveActivityOn == false {
            settingAlertTitle = "实时活动没有打开"
            settingAlertMessage = "锁屏和灵动岛的卡片需要它。现在是关着的，可以去系统设置里打开，也可以以后再开。"
            showSettingAlert = true
            return
        }

        finish()
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        LogStore.info("app", "权限引导完成：通知=\(notificationGranted == true) 实时活动=\(liveActivityOn == true)")
        onFinished()
    }

    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}
