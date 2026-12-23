import SwiftUI
import UIKit

/// 「设置」页：签到提醒 + 两个二级入口（诊断 / 关于）。
struct SettingsView: View {

    @State private var reminderEnabled = false
    @State private var reminderTime = Date()
    @State private var liveActivityEnabled = true
    @State private var toast: String?

    private var versionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "版本 \(short)（\(build)）"
    }

    var body: some View {
        NavigationStack {
            Form {
                reminderSection
                entrySection
                footerSection
            }
            .navigationTitle("设置")
            .onAppear {
                reminderEnabled = MissedReminder.enabled
                reminderTime = MissedReminder.timeDate
                liveActivityEnabled = MissedActivityController.enabled
            }
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.78))
                        .clipShape(Capsule())
                        .padding(.bottom, 24)
                        .transition(.opacity)
                }
            }
        }
    }

    // MARK: - 签到提醒

    private var reminderSection: some View {
        Section {
            Toggle("到点未完成提醒", isOn: $reminderEnabled)
                .onChange(of: reminderEnabled) { value in
                    MissedReminder.enabled = value
                    if value {
                        Task {
                            _ = await MissedReminder.requestAuthorizationIfNeeded()
                            await ReminderScheduler.reschedule(completedToday: ReminderScheduler.completedTodayLocally())
                        }
                    } else {
                        // 关掉提醒就把预约全撤了，也别把「还差几个」挂在锁屏上。
                        Task {
                            await ReminderScheduler.cancelScheduled()
                            await MissedActivityController.end()
                        }
                    }
                }

            if reminderEnabled {
                DatePicker("提醒时间", selection: $reminderTime, displayedComponents: .hourAndMinute)
                    .onChange(of: reminderTime) { value in
                        MissedReminder.timeDate = value
                        Task { await ReminderScheduler.reschedule(completedToday: ReminderScheduler.completedTodayLocally()) }
                    }

                Toggle("锁屏实时活动", isOn: $liveActivityEnabled)
                    .onChange(of: liveActivityEnabled) { value in
                        MissedActivityController.enabled = value
                        if !value {
                            Task { await MissedActivityController.end() }
                        }
                    }

                Button {
                    Task {
                        let text = await MissedReminder.notifyIfNeeded(force: true)
                        toast = text.split(separator: "\n").first.map(String.init) ?? text
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        toast = nil
                    }
                } label: {
                    Text("现在检查一次")
                }
            }
        } header: {
            Text("签到提醒")
        } footer: {
            Text("到点提醒不需要快捷指令：App 每次打开都会把未来一个月的提醒提前预约好，到点由系统自己弹，App 不用在运行。今天全部签完会撤掉今天那条；没签完就按时响。\n\n打开过 App 会记住当天状态；跨过零点自动按新的一天算，默认是未签到。\n\n想额外要「还差几个账号」这种具体内容，可以在「快捷指令 → 自动化」里加一条每天 \(reminderTime.formatted(date: .omitted, time: .shortened)) 运行「检查未完成签到」，它会在通知里列出未完成的账号。")
        }
    }

    // MARK: - 二级入口

    private var entrySection: some View {
        Section {
            NavigationLink {
                DiagnosticsDetailView()
            } label: {
                entryLabel(icon: "waveform.path.ecg",
                           title: "诊断",
                           detail: "签名自检、任务列表、模拟通知、运行日志")
            }

            NavigationLink {
                AboutDetailView()
            } label: {
                entryLabel(icon: "info.circle",
                           title: "关于",
                           detail: "权限状态、作者与项目、参考项目、免责声明")
            }
        }
    }

    private func entryLabel(icon: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(.orange)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var footerSection: some View {
        Section {
            VStack(spacing: 6) {
                Text("豆包 AI 生成")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(versionText)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .listRowBackground(Color.clear)
        }
    }
}

/// 日志的预览 + 复制 + 分享。内容长了就滚动看，导出走系统分享。
struct ShareTextView: View {

    let title: String
    let text: String
    let fileURL: URL?

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var shown: String {
        if text.isEmpty { return "（空）" }
        return String(text.prefix(20000))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(shown)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : "复制",
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    if let fileURL {
                        ShareLink(item: fileURL) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
    }
}
