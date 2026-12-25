import SwiftUI

extension Notification.Name {
    /// 诊断页触发：重看首次开屏的两步引导（免责声明 → 权限）。
    static let replayOnboarding = Notification.Name("cn.heybox.checkin.replay-onboarding")
}

/// 首次启动的免责声明：倒计时 5 秒，读完了才能点「同意」。
/// 顺序按需求排：先说是豆包 AI 写的，再说完全开源免费，最后才是免责条款。
struct FirstLaunchView: View {

    /// 点「我已阅读并同意」之后回调，由外层切到权限引导。
    var onAccepted: () -> Void

    private let repoURL = URL(string: "https://github.com/dzt4y8b8mm-rgb/heybox-ios")!

    @State private var remaining = 5

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("使用前请读一下")
                        .font(.system(size: 30, weight: .bold))
                    Text("盒签 · 小黑盒 / 哔哩哔哩 / 米游社每日签到")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)

                // MARK: 1. 豆包 AI 编写

                block(
                    icon: "sparkles",
                    title: "本 App 由豆包 AI 编写",
                    tint: .orange
                ) {
                    Text("全部代码都由豆包（Doubao）AI 生成并编译出包：界面、签到协议实现、快捷指令动作、实时活动与锁屏组件、日志系统，一行行都是 AI 写的。\n\n需求由维护者提出，AI 负责写代码、修 bug、跑云端编译；真机安装与签到实测由维护者完成。")
                }

                // MARK: 2. 完全开源、免费

                block(
                    icon: "chevron.left.forwardslash.chevron.right",
                    title: "完全开源，完全免费",
                    tint: .green
                ) {
                    Text("代码以 MIT 许可公开在 GitHub，随便看、随便改、随便自己编译。\n\n没有任何付费项、订阅、内购，也没有广告。如果遇到有人拿它卖钱，那不是这个项目，也不是维护者。")
                    Button {
                        UIApplication.shared.open(repoURL)
                    } label: {
                        HStack(spacing: 4) {
                            Text("github.com/dzt4y8b8mm-rgb/heybox-ios")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                }

                // MARK: 3. 其它

                block(
                    icon: "exclamationmark.triangle",
                    title: "还有几点要知道",
                    tint: .orange
                ) {
                    bullet("非官方工具，与小黑盒、哔哩哔哩、米游社、库街区及其运营方无任何关联，也没有获得授权。")
                    bullet("签到由程序模拟官方客户端的请求完成，可能不符合平台用户协议，账号被限制或封禁的风险由你自己承担。")
                    bullet("仅限个人学习与自用，不要拿去做代签、售卖等盈利行为。")
                    bullet("登录凭据只存在这台手机的钥匙串里，不上传任何服务器；本项目没有后端。")
                }

                Divider()
                    .padding(.vertical, 4)

                Text("点下面的按钮代表你已阅读并同意以上内容。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)
            }
            .padding(.horizontal, 22)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button {
                    UserDefaults.standard.set(true, forKey: Self.acceptedKey)
                    LogStore.info("app", "已同意首次启动的免责声明")
                    onAccepted()
                } label: {
                    Text(remaining > 0 ? "请先阅读（\(remaining) 秒）" : "我已阅读并同意")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(remaining > 0 ? Color(.tertiarySystemFill) : Color.orange)
                        )
                        .foregroundStyle(remaining > 0 ? Color.secondary : Color.white)
                }
                .buttonStyle(.plain)
                .disabled(remaining > 0)
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(.ultraThinMaterial)
        }
        .onReceive(ticker) { _ in
            if remaining > 0 { remaining -= 1 }
        }
    }

    private static let acceptedKey = "disclaimer-accepted-v1"

    static var hasAccepted: Bool {
        UserDefaults.standard.bool(forKey: acceptedKey)
    }

    /// 清掉「已同意」的标记，下次进 App 会重新弹。
    static func reset() {
        UserDefaults.standard.removeObject(forKey: acceptedKey)
        LogStore.info("app", "重置免责声明标记（重看开屏提示）")
    }

    // MARK: 组件

    private func block<Content: View>(
        icon: String,
        title: String,
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.headline)
            }
            content()
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color(.separator).opacity(0.35), lineWidth: 1)
                )
        )
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text("·")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
