import SwiftUI
import UIKit

/// 「设置」页：签到提醒 + 两个二级入口（诊断 / 关于）。
struct SettingsView: View {

    @Environment(\.openURL) private var openURL

    @State private var reminderEnabled = false
    @State private var reminderTime = Date()
    @State private var liveActivityEnabled = true
    @State private var toast: String?
    /// 失败一律弹窗；toast 只留成功后的轻提示。
    @State private var errorText: String?
    /// 外观偏好，改完立刻生效（根视图读的是同一个 key）。
    @AppStorage(AppearanceMode.storageKey) private var appearanceRaw = AppearanceMode.system.rawValue

    @State private var checkingUpdate = false
    @State private var newVersion: String?
    @State private var newVersionURL: URL?
    @State private var newIPAURL: URL?
    @State private var shareFile: ShareTarget?
    @State private var showUpdateAlert = false
    @State private var showInterruptAlert = false
    /// 最新版这个包本机已经有了：直接问要不要分享给 SideStore 装。
    @State private var showReadyAlert = false
    @State private var readyPackage: DownloadItem?

    @ObservedObject private var downloads = DownloadCenter.shared

    var body: some View {
        NavigationStack {
            Form {
                appearanceSection
                reminderSection
                entrySection
                updateSection
                downloadsSection
            }
            .navigationTitle("设置")
            .onAppear {
                reminderEnabled = MissedReminder.enabled
                reminderTime = MissedReminder.timeDate
                liveActivityEnabled = MissedActivityController.enabled
                // 自动刷新沿用 24 小时缓存；有新版本就把状态亮出来，不弹窗。
                Task { await runUpdateCheck(manual: false) }
            }
            .alert("发现新版本", isPresented: $showUpdateAlert) {
                Button(downloads.isDownloading ? "重新下载（会中断当前）" : "下载到本地") {
                    beginUpdateDownload()
                }
                Button("打开下载页") {
                    if let newVersionURL { openURL(newVersionURL) }
                }
                Button("稍后", role: .cancel) {}
            } message: {
                Text(updateAlertMessage)
            }
            .alert("这个版本已经下好了", isPresented: $showReadyAlert) {
                Button("分享到 SideStore 安装") {
                    shareReadyPackage()
                }
                Button(downloads.isDownloading ? "重新下载（会中断当前）" : "重新下载") {
                    beginUpdateDownload()
                }
                Button("打开下载页") {
                    if let newVersionURL { openURL(newVersionURL) }
                }
                Button("稍后", role: .cancel) {}
            } message: {
                Text(readyAlertMessage)
            }
            .errorAlert($errorText)
            .alert("正在下载", isPresented: $showInterruptAlert) {
                Button("中断并重新下载", role: .destructive) {
                    interruptAndDownload()
                }
                Button("继续当前下载", role: .cancel) {}
            } message: {
                Text("现在正在下 \(downloads.active?.name ?? "另一个包")（\(activePercentText)）。\n\n重新下载会先把这一个丢掉，已经下好的部分不会保留。")
            }
            .sheet(item: $shareFile) { target in
                ShareSheet(items: [target.url])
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

    private var appearanceSection: some View {
        Section {
            Picker("外观", selection: $appearanceRaw) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("显示")
        } footer: {
            Text("跟随系统时，手机切到深色，盒签也跟着变。")
        }
    }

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

            }
        } header: {
            Text("签到提醒")
        } footer: {
            Text("到点由系统弹，不用快捷指令。细节见「帮助」。")
        }
    }

    // MARK: - 二级入口

    private var entrySection: some View {
        Section {
            NavigationLink {
                HelpDetailView()
                    .toolbar(.hidden, for: .tabBar)
            } label: {
                entryLabel(icon: "questionmark.circle",
                           title: "帮助",
                           detail: "定时签到、到点提醒、更新与文件")
            }

            NavigationLink {
                DiagnosticsDetailView()
                    .toolbar(.hidden, for: .tabBar)
            } label: {
                entryLabel(icon: "waveform.path.ecg",
                           title: "诊断",
                           detail: "签名自检、任务列表、模拟通知、运行日志")
            }

            NavigationLink {
                AboutDetailView()
                    .toolbar(.hidden, for: .tabBar)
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

    // MARK: - 检查更新

    private var updateSection: some View {
        Section {
            Button {
                // 这一行永远代表「去查一次」，所以有更新时再点也是重新检查。
                Task { await runUpdateCheck(manual: true) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 15))
                        .foregroundStyle(.orange)
                        .frame(width: 22)
                    Text("检查更新")
                        .foregroundStyle(.primary)
                    Spacer()
                    if let active = downloads.active {
                        HStack(spacing: 6) {
                            if active.progress >= 0 {
                                ProgressView(value: active.progress)
                                    .frame(width: 46)
                                Text("\(Int(active.progress * 100))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            } else {
                                ProgressView().controlSize(.mini)
                                Text("下载中")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if checkingUpdate {
                        ProgressView().controlSize(.mini)
                    } else if let newVersion {
                        Text(readyPackage == nil ? "有新版本 \(newVersion)" : "有新版本 \(newVersion) · 已下载")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.orange)
                    } else {
                        Text(UpdateChecker.currentDisplay)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } footer: {
            Text("每次重新打开 App 自动查最新版，有新版本会弹窗；点这行随时再查。")
        }
    }

    private var downloadsSection: some View {
        Section {
            NavigationLink {
                DownloadsView()
                    .toolbar(.hidden, for: .tabBar)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.orange)
                        .frame(width: 22)
                    Text("已下载")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(downloads.storedCount > 0 ? "\(downloads.storedCount) 个文件" : "空")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        } footer: {
            Text("应用内下载的 IPA 都存在这里。")
        }
    }

    private var activePercentText: String {
        guard let active = downloads.active else { return "刚开始" }
        return active.progress >= 0 ? "\(Int(active.progress * 100))%" : "正在连接"
    }

    private var readyAlertMessage: String {
        guard let item = readyPackage else { return "" }
        return "最新版本 \(newVersion ?? "")（当前 \(UpdateChecker.currentDisplay)）的安装包已经在「已下载」里：\(item.name)（\(item.sizeText)，\(item.dateText)）。\n\n点「分享到 SideStore 安装」会弹出分享面板，选 SideStore 就会用这个包覆盖安装，账号和记录都保留。想重新下一次也可以。"
    }

    private var updateAlertMessage: String {
        let head = "最新版本 \(newVersion ?? "")，当前 \(UpdateChecker.currentDisplay)。"
        let busy = downloads.isDownloading
            ? "\n\n注意：现在正在下 \(downloads.active?.name ?? "另一个包")（\(activePercentText)），点下载会先问你要不要打断它。"
            : ""
        return head + busy + "\n\n下载到本地：包存进本机，下完弹分享面板，选「SideStore」就能装上。直接跳 SideStore 下载那条路在 SideStore 0.7 上会报 bundle id 不符，已经不走了。"
    }

    /// 下载入口：正在下载就先问一句，别把没下完的包默默顶掉。
    private func beginUpdateDownload() {
        if downloads.isDownloading {
            showInterruptAlert = true
        } else {
            startUpdateDownload()
        }
    }

    /// 本地是否已经有这个版本的包：下载时用的是 Release 资源原名，文件名里带版本号。
    private func localPackage(for version: String) -> DownloadItem? {
        let token = version.lowercased()
        guard !token.isEmpty else { return nil }
        return DownloadStore.items().first { $0.name.lowercased().contains(token) }
    }

    /// 直接拿本地这个包去分享，交给 SideStore 覆盖安装。
    private func shareReadyPackage() {
        guard let item = readyPackage else { return }
        LogStore.info("update", "分享已下载的包去安装：\(item.name)")
        // 等弹窗收完再弹分享面板，不然面板会顶在弹窗上面。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            shareFile = ShareTarget(url: item.url)
        }
    }

    /// 用户确认打断：先取消，等旧任务的回调把 active 清掉再开始新的。
    private func interruptAndDownload(retry: Int = 0) {
        guard retry < 6 else {
            flash("上一个下载没停下来，稍后再试")
            return
        }
        if downloads.isDownloading {
            if retry == 0 { downloads.cancel() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                interruptAndDownload(retry: retry + 1)
            }
        } else {
            startUpdateDownload()
        }
    }

    private func runUpdateCheck(manual: Bool) async {
        guard !checkingUpdate else { return }
        checkingUpdate = true
        defer { checkingUpdate = false }

        let status = manual ? await UpdateChecker.check() : await UpdateChecker.checkIfStale()
        guard let status else {
            // 今天启动时已经查过了：用本地缓存把「有新版本」亮出来，不用再打网络。
            if !manual, let cached = UpdateChecker.cachedNewer {
                newVersion = cached.version
                newVersionURL = cached.pageURL
                newIPAURL = cached.ipaURL
                readyPackage = localPackage(for: cached.version)
            }
            return
        }

        switch status {
        case .upToDate:
            newVersion = nil
            newVersionURL = nil
            newIPAURL = nil
            readyPackage = nil
            if manual { flash("已是最新版本 \(UpdateChecker.currentDisplay)") }
        case .newer(let version, let url, let ipa):
            newVersion = version
            newVersionURL = url
            newIPAURL = ipa
            LogStore.info("update", "发现新版本 \(version)，当前 \(UpdateChecker.currentDisplay)")
            let local = localPackage(for: version)
            readyPackage = local
            if manual {
                if local != nil {
                    LogStore.info("update", "最新包的 IPA 已经在本地：\(local?.name ?? "")，问一句要不要直接装")
                    showReadyAlert = true
                } else {
                    showUpdateAlert = true
                }
            }
        case .failed(let message):
            LogStore.warn("update", "检查更新失败：\(message)")
            LogStore.warn("update", "检查更新失败，已弹窗告知")
            errorText = "检查更新失败：\(message)"
        }
    }

    /// 先把包下到本机，下完弹分享面板，让用户自己选存哪儿或用什么装。
    private func startUpdateDownload() {
        guard !downloads.isDownloading else {
            showInterruptAlert = true
            return
        }
        guard let ipa = newIPAURL else {
            if let newVersionURL { openURL(newVersionURL) }
            flash("这个版本没找到 IPA，已打开下载页")
            return
        }
        DownloadCenter.shared.download(from: ipa, filename: ipa.lastPathComponent) { result in
            switch result {
            case .success(let url):
                flash("下载好了：\(url.lastPathComponent)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    shareFile = ShareTarget(url: url)
                }
            case .failure(let error):
                errorText = "下载失败：\(error.localizedDescription)"
            }
        }
    }

    private func flash(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if toast == text { toast = nil }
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

    /// 单行上限：日志动辄十几万字符，塞进一个 Text 在 iOS 26 上会渲染成一片空白。
    /// 拆成逐行 LazyVStack，既不会整体空白，也不会一次性排版几万字符。
    private static let maxLines = 800

    private var rows: [String] {
        guard !text.isEmpty else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return lines.count > Self.maxLines ? Array(lines.suffix(Self.maxLines)) : lines
    }

    private var totalLines: Int {
        text.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if rows.isEmpty {
                        Text("（空）")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else {
                        if totalLines > Self.maxLines {
                            Text("只显示最近 \(Self.maxLines) 行，共 \(totalLines) 行；完整内容用右上角「复制」或「分享」文件。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 6)
                        }
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, line in
                            Text(line.isEmpty ? " " : line)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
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
