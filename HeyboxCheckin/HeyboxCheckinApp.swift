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
    /// 当前压在 Tab 之上的二级页层数（0 表示在一级页）。
    /// 底部导航栏靠它决定是收起还是滑出来。
    @Published var detailDepth = 0
    /// 账号页 / 今天页刷新信号（新增、删除、切换账号后自增）
    @Published var accountVersion = 0
    /// 各账号的在线状态，key 是 heybox_id
    @Published var accountStatus: [String: AccountStatus] = [:]
    /// 其它平台账号的在线状态，key 是 "平台:ID"
    @Published var platformStatus: [String: AccountStatus] = [:]
    /// 其它平台账号今天能由服务端确认完成的任务槽，key 是 "平台:ID"
    @Published var platformDone: [String: Set<String>] = [:]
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

/// 自绘的底部导航：系统 TabView 的底栏动画没法控制，
/// 自己画一条才能做到「进二级页向下滑走、退回来向上滑入」。
struct BottomBar: View {

    @EnvironmentObject private var state: AppState

    private let items: [(tag: Int, title: String, symbol: String)] = [
        (0, "今天", "checkmark.seal.fill"),
        (1, "记录", "list.bullet.rectangle"),
        (2, "账号", "person.crop.circle"),
        (3, "设置", "gearshape")
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.tag) { item in
                let selected = state.tab == item.tag
                Button {
                    state.tab = item.tag
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 19, weight: .semibold))
                        Text(item.title)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(selected ? Palette.accent : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .fill(Palette.accent.opacity(0.12))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial,
                    in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color(.separator).opacity(0.5), lineWidth: 0.5)
        )
        .padding(.horizontal, 20)
        .padding(.bottom, 2)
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
    }

    private var mainTabs: some View {
        TabView(selection: $state.tab) {
            // 每页都保留 tabItem 定义，但系统底栏一律隐藏，
            // 真正显示的是下面自绘的 BottomBar（只有它能控制滑入滑出）。
            TodayView()
                .tabItem { Label("今天", systemImage: "checkmark.seal.fill") }
                .toolbar(.hidden, for: .tabBar)
                .tag(0)

            RecordView()
                .tabItem { Label("记录", systemImage: "list.bullet.rectangle") }
                .toolbar(.hidden, for: .tabBar)
                .tag(1)

            AccountView()
                .tabItem { Label("账号", systemImage: "person.crop.circle") }
                .toolbar(.hidden, for: .tabBar)
                .tag(2)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .toolbar(.hidden, for: .tabBar)
                .tag(3)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // 一级页显示，进二级页向下滑走，退回来向上滑入。
            if state.detailDepth == 0 {
                BottomBar()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.26), value: state.detailDepth)
        .environmentObject(state)
        .tint(.orange)
        .onAppear {
            // 免责声明 + 权限引导都过完才启动后台动作。
            guard stage == .done else { return }
            bootstrap()
        }
        .onReceive(NotificationCenter.default.publisher(for: .replayOnboarding)) { _ in
            // 诊断页里点了「重看首次开屏提示」：标记已被清掉，这里直接把流程拉回第一步。
            withAnimation(.easeInOut(duration: 0.25)) { stage = .disclaimer }
        }
        .onChange(of: state.tab) { _ in
            // 换 Tab 一定回到一级页，层数归零，底栏必现。
            state.detailDepth = 0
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
    }
}
