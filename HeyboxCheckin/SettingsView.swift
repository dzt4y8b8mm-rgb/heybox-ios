import SwiftUI
import UIKit

/// 「设置」页：诊断、遇到问题、关于、参考项目、免责声明。
struct SettingsView: View {

    @Environment(\.openURL) private var openURL

    @State private var showDiagnostics = false
    @State private var selfCheck: (passed: Int, total: Int, failures: [String])?
    @State private var showTaskDebug = false
    @State private var debugText: String?
    @State private var busy = false

    @State private var toast: String?
    @State private var logText = ""
    @State private var showLog = false
    @State private var packageURL: URL?
    @State private var packagePreview = ""
    @State private var showPackage = false
    @State private var reminderEnabled = false
    @State private var reminderTime = Date()
    @State private var liveActivityEnabled = true

    private let authorURL = URL(string: "https://github.com/huututu939")!
    private let repoURL = URL(string: "https://github.com/huututu939/heybox-checkin")!
    private let dailyURL = URL(string: "https://github.com/Cansiny0320/heybox-daily")!
    private let coreURL = URL(string: "https://github.com/XiaHouSheng/heybox-core")!

    private var versionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "版本 \(short)（\(build)）"
    }

    var body: some View {
        NavigationStack {
            Form {
                reminderSection
                PermissionsSection()
                diagnosticSection
                taskDebugSection
                troubleSection
                aboutSection
                referenceSection
                disclaimerSection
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
            .sheet(isPresented: $showLog) {
                ShareTextView(title: "运行日志", text: logText, fileURL: LogStore.fileURL)
            }
            .sheet(isPresented: $showPackage) {
                ShareTextView(title: "诊断包", text: packagePreview, fileURL: packageURL)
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

    // MARK: - 诊断

    private var diagnosticSection: some View {
        Section {
            DisclosureGroup("算法自检", isExpanded: $showDiagnostics) {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        runSelfCheck()
                    } label: {
                        HStack(spacing: 8) {
                            if busy { ProgressView().controlSize(.mini) }
                            Text(busy ? "运行中…" : "运行签名自检")
                        }
                    }
                    .disabled(busy)

                    if let selfCheck {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(selfCheck.passed == selfCheck.total
                                 ? "签名算法正确：\(selfCheck.passed)/\(selfCheck.total)"
                                 : "有偏差：\(selfCheck.passed)/\(selfCheck.total)")
                                .font(.subheadline.bold())
                                .foregroundStyle(selfCheck.passed == selfCheck.total ? .green : .red)
                            ForEach(selfCheck.failures.prefix(4), id: \.self) { line in
                                Text(line).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("诊断")
        } footer: {
            Text("用内置向量核对签名算法，24 组全部通过才说明请求签名没跑偏。")
        }
    }

    private var taskDebugSection: some View {
        Section {
            Button {
                Task { await loadTaskList() }
            } label: {
                HStack(spacing: 8) {
                    if busy { ProgressView().controlSize(.mini) }
                    Text("读取当前账号的任务列表")
                }
            }
            .disabled(busy)

            if let debugText {
                Text(debugText)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
            }
        } header: {
            Text("任务列表（调试）")
        } footer: {
            Text("显示服务端返回的 task_id 和 state。分享任务靠这两个字段判断是否完成，对不上时看这里。")
        }
    }

    // MARK: - 遇到问题

    private var troubleSection: some View {
        Section {
            Button {
                makePackage()
            } label: {
                Label("生成诊断包", systemImage: "shippingbox")
            }

            Button {
                UIPasteboard.general.string = Diagnostics.summaryText()
                flash("诊断信息已复制")
            } label: {
                Label("复制诊断信息", systemImage: "doc.on.doc")
            }

            Button {
                logText = LogStore.capture()
                showLog = true
            } label: {
                Label("查看运行日志（可分享）", systemImage: "text.alignleft")
            }

            Button {
                let text = LogStore.capture()
                logText = text.isEmpty ? "（还没有日志，先用一次一键签到再抓取）" : text
                UIPasteboard.general.string = logText
                flash("日志已复制")
            } label: {
                Label("复制日志", systemImage: "doc.on.clipboard")
            }

            Button(role: .destructive) {
                LogStore.clear()
                flash("日志已清空")
            } label: {
                Label("清空日志", systemImage: "trash")
            }
        } header: {
            Text("遇到问题")
        } footer: {
            Text("诊断包＝环境 + 账号概况 + 最近 7 条记录 + 最近 600 行日志，一次打包成 txt，可存文件或直接转给别人。里面不含密码、pkey 和手机号，账号 ID 已打码。")
        }
    }

    // MARK: - 关于

    private var aboutSection: some View {
        Section("关于") {
            Button {
                openURL(authorURL)
            } label: {
                linkRow(icon: "person.crop.circle", title: "作者", value: "胡图图（huututu939）")
            }

            Button {
                openURL(repoURL)
            } label: {
                linkRow(icon: "chevron.left.forwardslash.chevron.right", title: "项目", value: "heybox-checkin")
            }
        }
    }

    // MARK: - 参考项目

    private var referenceSection: some View {
        Section {
            Button {
                openURL(dailyURL)
            } label: {
                linkRow(icon: "book", title: "签到流程参考", value: "heybox-daily")
            }

            Button {
                openURL(coreURL)
            } label: {
                linkRow(icon: "book", title: "协议实现参考", value: "heybox-core")
            }
        } header: {
            Text("参考项目")
        } footer: {
            Text("小黑盒的签到、分享流程与请求签名实现，参考并移植自上面两个开源项目（均为 MIT 许可）。本 App 只实现了小黑盒一个平台。")
        }
    }

    // MARK: - 免责声明

    private var disclaimerSection: some View {
        Section("免责声明") {
            Text("盒签是非官方工具，与小黑盒及其运营方无任何关联，也未获得任何授权。\n\n签到与分享由程序模拟官方客户端的请求完成，可能不符合平台的用户协议。账号被限制、封禁或数据异常的风险由使用者自行承担。\n\n本项目仅限个人学习与自用，不得用于代签、售卖等盈利行为，请勿传播或分发。因使用本工具产生的任何后果，与作者及本 App 的开发者无关。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
        }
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

    // MARK: - 组件

    private func linkRow(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(.orange)
                .frame(width: 22)
            Text(title)
                .foregroundStyle(.primary)
            Spacer()
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Image(systemName: "arrow.up.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
    }

    private func flash(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if toast == text { toast = nil }
        }
    }

    // MARK: - 动作

    private func makePackage() {
        let full = Diagnostics.fullText()
        packagePreview = String(full.prefix(6000))
        packageURL = Diagnostics.writePackageFile()
        LogStore.info("diag", "生成诊断包，\(full.count) 字")
        showPackage = true
    }

    private func runSelfCheck() {
        busy = true
        DispatchQueue.global().async {
            let result = SelfCheck.run()
            DispatchQueue.main.async {
                selfCheck = result
                busy = false
                LogStore.info("selfcheck", "签名自检 \(result.passed)/\(result.total)")
            }
        }
    }

    private func loadTaskList() async {
        guard let config = AccountStore.activeConfig() else {
            debugText = "还没有账号，请先在「账号」页登录"
            return
        }
        busy = true
        defer { busy = false }

        let client = HeyboxClient(config: config)
        do {
            let root = try await client.tasks()
            let snapshot = try TaskParser.snapshot(root, account: config.session.heyboxId)
            var lines: [String] = [
                "账号 \(config.session.heyboxId)，每日任务 \(snapshot.tasks.count) 个：",
            ]
            for task in snapshot.tasks {
                lines.append("· \(task.title)  id=\(task.id)  state=\(task.state)")
            }
            lines.append("")
            lines.append("四个任务映射：")
            for kind in TaskKind.allCases {
                let mapped = snapshot.stateOf(kind.taskId) ?? "列表里没有"
                lines.append("\(kind.title) → \(kind.taskId)：\(mapped)")
            }
            debugText = lines.joined(separator: "\n")
        } catch {
            debugText = "读取失败：\(error.localizedDescription)"
            LogStore.error("debug", "读取任务列表失败：\(error.localizedDescription)")
        }
    }
}

/// 日志 / 诊断包的预览 + 复制 + 分享。内容长了就滚动看，导出走系统分享。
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
