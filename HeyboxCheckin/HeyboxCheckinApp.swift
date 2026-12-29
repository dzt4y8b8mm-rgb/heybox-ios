import SwiftUI
import UIKit

/// 外观偏好：跟随系统 / 强制浅色 / 强制深色。存的是一个字符串，方便 @AppStorage 用。
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    /// nil 表示跟随系统，交给系统自己决定。
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    static let storageKey = "appearance-mode"
}

@main
struct HeyboxCheckinApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// 「账号」页的二级详情路由：今天页详情底部「去调整任务开关」可跨 Tab 直达对应详情。
enum AccountRoute: Hashable {
    case heybox(String)
    case platform(String)
}

/// 全局状态：主页的四个任务状态 + 跨页刷新信号。
@MainActor
final class AppState: ObservableObject {
    @Published var statuses: [TaskKind: TaskStatus] = [:]
    @Published var notes: [TaskKind: String] = [:]
    @Published var running = false
    @Published var message: String?
    @Published var isError = false
    /// 记录页刷新信号
    @Published var recordVersion = 0
    /// 当前选中的标签页（0 今天 / 1 记录 / 2 账号 / 3 设置），空态里的按钮靠它跳页。
    @Published var tab = 0
    /// 「账号」页的导航栈（可跨 Tab 直达某个账号详情）。
    @Published var accountPath: [AccountRoute] = []
    /// 账号页 / 今天页刷新信号（新增、删除、切换账号后自增）
    @Published var accountVersion = 0
    /// 各账号的在线状态，key 是 heybox_id
    @Published var accountStatus: [String: AccountStatus] = [:]
    /// 其它平台账号的在线状态，key 是 "平台:ID"
    @Published var platformStatus: [String: AccountStatus] = [:]
    /// 其它平台账号今天能由服务端确认完成的任务槽，key 是 "平台:ID"
    @Published var platformDone: [String: Set<String>] = [:]
    /// 其它平台账号今天的资格检测结果，key 是 "平台:ID"
    /// （没开会员 / 没绑角色 → 不适用，不进分母、自动跳过）。
    @Published var platformEligibility: [String: EligibilityReport] = [:]
    /// 各账号今天四个任务里已完成的那些，key 是 heybox_id。
    /// 来源是服务端任务列表，不是本地记录，所以官网签过也能认。
    @Published var taskDone: [String: Set<TaskKind>] = [:]
    /// 各账号的任务列表快照（H 币余额、经验、等级）
    @Published var snapshots: [String: TaskSnapshot] = [:]
    /// 正在刷新的账号
    @Published var refreshing: Set<String> = []
    /// 每项任务的实时阶段，key 是账号 id（小黑盒是 heybox id，平台账号是「平台:ID」），
    /// 第二层 key 是任务槽：小黑盒用 TaskKind.rawValue，平台用 slot。
    /// 一键执行开始时先把要跑的槽全置成 pending（界面显示「等待」），跑到哪一项就改哪一项。
    @Published var stepPhases: [String: [String: TaskStatus]] = [:]

    /// 一键执行时「正在跑」的账号（右侧转圈）。
    @Published var executingAccounts: Set<String> = []
    /// 一键执行时还在排队、没轮到的账号（右侧显示「等待」）。
    @Published var waitingAccounts: Set<String> = []

    func beginQueue(_ ids: [String]) {
        waitingAccounts = Set(ids)
        executingAccounts = []
    }

    func markRunning(_ id: String) {
        waitingAccounts.remove(id)
        executingAccounts.insert(id)
    }

    func markFinished(_ id: String) {
        executingAccounts.remove(id)
        waitingAccounts.remove(id)
    }

    func endQueue() {
        executingAccounts = []
        waitingAccounts = []
    }

    func prepareSteps(_ accountId: String, slots: [String]) {
        var map = stepPhases[accountId] ?? [:]
        for slot in slots { map[slot] = .pending }
        stepPhases[accountId] = map
    }

    func setStep(_ accountId: String, slot: String, status: TaskStatus) {
        var map = stepPhases[accountId] ?? [:]
        map[slot] = status
        stepPhases[accountId] = map
    }

    func stepPhase(_ accountId: String, slot: String) -> TaskStatus? {
        stepPhases[accountId]?[slot]
    }

    /// 冷启动时先把「今天已经确认完成」的缓存读进来，
    /// 这样首页不必为了显示勾而每次都打接口。
    init() {
        for account in AccountStore.all() {
            let cached = DailyCache.heyboxDone(account.id)
            if !cached.isEmpty { taskDone[account.id] = cached }
        }
        for account in PlatformAccountStore.all() {
            let cached = DailyCache.platformDone(account.id)
            if !cached.isEmpty { platformDone[account.id] = cached }
            if let cachedEligibility = DailyCache.platformEligibility(account.id) {
                platformEligibility[account.id] = cachedEligibility
            }
        }
    }

    func reset() {
        statuses = [:]
        notes = [:]
        message = nil
        isError = false
    }

    /// 某个账号今天完成了几件。
    func doneCount(_ id: String) -> Int {
        taskDone[id]?.count ?? 0
    }

    func isDone(_ kind: TaskKind, account id: String) -> Bool {
        taskDone[id]?.contains(kind) ?? false
    }

    func apply(_ step: CheckinStep) {
        statuses[step.kind] = step.status
        if !step.note.isEmpty { notes[step.kind] = step.note }
    }
}

struct RootView: View {

    @StateObject private var state = AppState()
    @Environment(\.scenePhase) private var scenePhase
    /// 外观设置改一下就整棵树重绘，不需要重启 App。
    @AppStorage(AppearanceMode.storageKey) private var appearanceRaw = AppearanceMode.system.rawValue
    /// 首次启动流程：免责声明 → 权限引导 → 主界面。
    enum LaunchStage { case disclaimer, permissions, done }

    @State private var stage: LaunchStage = {
        if !FirstLaunchView.hasAccepted { return .disclaimer }
        if !PermissionOnboardingView.hasSeen { return .permissions }
        return .done
    }()
    /// 打开 App 就没网：根级弹一次，任何 tab 都盖得住。
    @State private var offlineAlert = false
    /// 打开 App 查到的「有新版本」：根级弹三选项（下载到本地 / 跳过此版本 / 稍后）。
    @State private var updatePrompt: UpdateChecker.Prompt?
    /// 本次冷启动是否已经查过更新：保证只查一次（从后台回前台不再查）。
    @State private var didCheckUpdateOnLaunch = false
    /// 更新包下载完：弹分享面板交给 SideStore 安装。
    @State private var updateShare: ShareTarget?
    /// 更新包下载失败等报错：一律弹窗。
    @State private var updateErrorText: String?

    var body: some View {
        ZStack {
            mainTabs

            switch stage {
            case .disclaimer:
                FirstLaunchView { withAnimation(.easeInOut(duration: 0.3)) { stage = .permissions } }
                    .transition(.opacity)
                    .zIndex(1)
            case .permissions:
                PermissionOnboardingView { withAnimation(.easeInOut(duration: 0.3)) { stage = .done } }
                    .transition(.opacity)
                    .zIndex(2)
            case .done:
                EmptyView()
            }
        }
        .animation(.easeInOut(duration: 0.25), value: stage)
        .preferredColorScheme(AppearanceMode(rawValue: appearanceRaw)?.colorScheme)
        .offlineAlert($offlineAlert, text: NetworkGate.offlineLaunchText)
    }

    private var mainTabs: some View {
        TabView(selection: $state.tab) {
            TodayView()
                .tabItem { Label("今天", systemImage: "checkmark.seal.fill") }
                .tag(0)

            RecordView()
                .tabItem { Label("记录", systemImage: "list.bullet.rectangle") }
                .tag(1)

            AccountView()
                .tabItem { Label("账号", systemImage: "person.crop.circle") }
                .tag(2)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .environmentObject(state)
        .tint(.orange)
        .alert("发现新版本 \(updatePrompt?.version ?? "")", isPresented: updateAlertShown, presenting: updatePrompt) { prompt in
            Button("下载到本地") { startUpdateDownload(prompt) }
            Button("跳过此版本") {
                UpdateChecker.skip(version: prompt.version)
                LogStore.info("update", "用户跳过版本 \(prompt.version)，这一版以后不再提示")
            }
            Button("稍后", role: .cancel) {}
        } message: { prompt in
            Text("当前版本 \(UpdateChecker.currentDisplay)。\n\n下载到本地：包存进本机，下完弹分享面板，选「SideStore」就能覆盖安装，账号和记录都保留。\n跳过此版本：这一版以后不再提示（设置里仍可手动检查）。\n稍后：下次重新打开 App 再提醒。")
        }
        .sheet(item: $updateShare) { target in
            ShareSheet(items: [target.url])
        }
        .errorAlert($updateErrorText)
        .onAppear {
            // 免责声明 + 权限引导都过完才启动后台动作。
            guard stage == .done else { return }
            bootstrap()
        }
        .onReceive(NotificationCenter.default.publisher(for: .replayOnboarding)) { _ in
            // 诊断页里点了「重看首次开屏提示」：标记已被清掉，这里直接把流程拉回第一步。
            withAnimation(.easeInOut(duration: 0.25)) { stage = .disclaimer }
        }
        .onChange(of: stage) { value in
            // 引导流程刚走完：补跑一次启动动作（写版本头、排提醒）。
            if value == .done { bootstrap() }
        }
        .onChange(of: scenePhase) { phase in
            // 回到前台时补一次「到点还没签完」的检查，同一天只提醒一次。
            guard stage == .done, phase == .active else { return }
            Task {
                // 先按本地状态把今天的提醒对齐（签完了就撤掉），再补一次网络判定。
                await ReminderScheduler.reschedule(completedToday: ReminderScheduler.completedTodayLocally())
                await MissedReminder.autoCheckIfDue()
            }
            // 回前台也探一次：只有「在线 → 离线」的转变才会弹（配额在 OfflinePrompt 里）。
            checkNetwork(promptOnOffline: true)
            // 更新提示只在冷启动查：从后台回到前台不算冷启动，这里不检测、不弹窗。
        }
    }

    /// 每次冷启动问一句有没有新版本（每次重新打开 App 都查、都弹，除非用户选了「跳过此版本」），
    /// 有新版就在根级弹「下载到本地 / 跳过此版本 / 稍后」。本次进程只查一次。
    private func checkUpdateOnLaunch() {
        guard !didCheckUpdateOnLaunch else { return }
        didCheckUpdateOnLaunch = true
        Task { @MainActor in
            guard let prompt = await UpdateChecker.promptIfNeeded() else { return }
            LogStore.info("update", "冷启动检查到新版本 \(prompt.version)，当前 \(UpdateChecker.currentDisplay)，弹更新提示")
            updatePrompt = prompt
        }
    }

    /// 更新弹窗的绑定：点任意选项（或划掉）都清掉 prompt。
    private var updateAlertShown: Binding<Bool> {
        Binding(
            get: { updatePrompt != nil },
            set: { if !$0 { updatePrompt = nil } }
        )
    }

    /// 「下载到本地」：把新版 IPA 下进本机，下完弹分享面板交给 SideStore 覆盖安装。
    private func startUpdateDownload(_ prompt: UpdateChecker.Prompt) {
        guard let ipa = prompt.ipaURL else {
            // Release 里没有 IPA 资产：只能打开下载页。
            LogStore.warn("update", "版本 \(prompt.version) 的 Release 里没找到 IPA，改开下载页")
            UIApplication.shared.open(prompt.pageURL)
            return
        }
        let downloads = DownloadCenter.shared
        if downloads.isDownloading {
            updateErrorText = "现在正在下 \(downloads.active?.name ?? "另一个包")，等它下完再点「下载到本地」；也可以去「设置 → 检查更新」里看进度。"
            return
        }
        LogStore.info("update", "开始下载新版 \(prompt.version)：\(ipa.lastPathComponent)")
        downloads.download(from: ipa, filename: ipa.lastPathComponent) { result in
            switch result {
            case .success(let url):
                LogStore.info("update", "新版已下载到本机：\(url.lastPathComponent)，弹分享面板")
                // 等弹窗收完再弹分享面板，不然面板会顶在弹窗上面。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    updateShare = ShareTarget(url: url)
                }
            case .failure(let error):
                LogStore.warn("update", "下载新版失败：\(error.localizedDescription)")
                updateErrorText = "下载失败：\(error.localizedDescription)"
            }
        }
    }

    /// 启动/同意之后要跑的一次性动作。
    private func bootstrap() {
        // 每次启动落一条版本头，看日志就能确认装的是哪一版、什么系统。
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let system = UIDevice.current.systemVersion
        let model = UIDevice.current.model
        LogStore.info("app", "启动 v\(version)(\(build)) · iOS \(system) · \(model)")
        // 顺手按「日志保留时间」清一次超期日志（每天最多一次）。
        _ = LogStore.prune()
        // 重排未来一个月的提醒：今天签完了就不排今天那条。
        Task { await ReminderScheduler.reschedule(completedToday: ReminderScheduler.completedTodayLocally()) }
        // 进主界面就探一次网络：没网直接弹一句，别让用户点进执行才发现。
        // 免责声明与权限引导期间不探，避免两个弹窗叠在一起抢。
        checkNetwork(promptOnOffline: true)
        // 每次冷启动检查更新：有新版本弹「下载到本地 / 跳过此版本 / 稍后」。
        checkUpdateOnLaunch()
    }

    /// 探一次网络。没网且这段离线还没提示过（`OfflinePrompt.claim`）就弹根级弹窗。
    ///
    /// 后台入口（快捷指令）只探测、不 claim，所以不会把这里的提示配额用掉。
    private func checkNetwork(promptOnOffline: Bool) {
        Task { @MainActor in
            let ok = await NetworkGate.preflight()
            guard !ok, promptOnOffline, OfflinePrompt.claim() else { return }
            offlineAlert = true
        }
    }
}
