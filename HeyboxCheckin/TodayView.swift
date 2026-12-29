import SwiftUI

/// 「今天」页：总进度 + 已登录账号列表。点账号进二级页看明细。
/// 每次打开 App 都会自动刷一遍每个账号的今日完成情况；完成的打勾，没完成的画圈。
@MainActor
struct TodayView: View {

    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var stepPhases: StepPhases
    @Environment(\.scenePhase) private var scenePhase

    @State private var accounts: [StoredAccount] = []
    @State private var records: [DayRecord] = []
    @State private var platformAccounts: [PlatformAccount] = []
    @State private var platformRecords: [String: PlatformDailyRecord] = [:]
    @State private var running = false
    /// 全量刷新单飞：同一时刻只允许一轮在跑。
    @State private var refreshingAll = false
    @State private var showAdd = false
    @State private var pendingAdded: String?
    /// 今天页只有一个弹窗出口：加号成功、或者一键执行时有人被挡下，都走它。
    /// SwiftUI 同一个视图上挂多个 `.alert` 会互相抢，所以合成一个枚举驱动。
    @State private var notice: TodayNotice?
    @State private var message: String?
    /// 点「去扫码」时选中的米游社账号，非 nil 就弹扫码页。
    @State private var stokenTarget: PlatformAccount?
    /// 一键执行时被 in-flight 挡下的账号（同账号正在跑）：结束后弹窗说一声，不静默跳过。
    @State private var skippedLabels: [String] = []

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    progressCard

                    ForEach(stokenNeeds) { account in
                        stokenCard(account)
                    }

                    if accounts.isEmpty && platformAccounts.isEmpty {
                        emptyCard
                    } else {
                        if !accounts.isEmpty {
                            PlatformSectionTitle(platform: .heybox)
                            ForEach(accounts) { account in
                                NavigationLink {
                                    AccountDetailView(accountId: account.id, fromToday: true)
                                } label: {
                                    AccountRowCard(
                                        account: account,
                                        done: heyboxDone(account),
                                        total: heyboxTotal(account),
                                        time: recordTime(account.id),
                                        refreshing: state.refreshing.contains(account.id),
                                        phase: rowPhase(account.id)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        ForEach(otherPlatforms, id: \.self) { kind in
                            PlatformSectionTitle(platform: kind)
                                .padding(.top, 6)
                            ForEach(platformAccounts.filter { $0.platform == kind }) { account in
                                NavigationLink {
                                    PlatformDetailView(accountId: account.id, fromToday: true)
                                } label: {
                                    PlatformAccountRow(
                                        account: account,
                                        done: platformDone(account),
                                        total: platformTotal(account),
                                        time: platformTime(account.id),
                                        refreshing: state.refreshing.contains(account.id),
                                        phase: rowPhase(account.id)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(CardStyle.background)
                    }

                    scheduleShortcut
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("今天")
            .refreshable {
                // 用独立任务跑，别让刷新手势的取消把网络请求一起掐掉。
                // 整个刷新在主线程上跑：`reload()` 写的是 @State，跑到后台线程会被丢掉，
                // 表现就是「签完了不下数，退出页面再进来才对」。
                let work = Task { @MainActor in await fullRefresh() }
                await work.value
            }
            .onAppear {
                reload()
                // 一天只自动检测一次：今天已经刷过就直接用缓存，跨天才重新打接口。
                guard DailyCache.needsAutoRefresh else { return }
                Task { @MainActor in await fullRefresh() }
            }
            .onChange(of: state.accountVersion) { _ in
                reload()
                // 增删账号 / 切换启用状态，缓存不完整，必须重扫一次。
                Task { await fullRefresh() }
            }
            .onChange(of: state.recordVersion) { _ in
                // 只是本地重读：另一个页面改了任务开关 / 记录，分母要立刻跟着变。
                reload()
            }
            .sheet(item: $stokenTarget) { account in
                QRLoginSheet(platform: .mihoyo, allowsExisting: true) {
                    let result = MiHoYoStokenNeed.mergeScanned(into: account)
                    message = result.message
                    reload()
                    // accountVersion 变化会触发 onChange 里的全量刷新，不再额外显式调用一次。
                    state.accountVersion += 1
                }
            }
            .onChange(of: scenePhase) { phase in
                // 快捷指令在后台跑完会写「要补 stoken」的标记，回前台先把本地状态重读一遍，
                // 不用用户手动下拉刷新才看到提示。
                if phase == .active { reload() }
            }
            .sheet(isPresented: $showAdd, onDismiss: {
                if let name = pendingAdded {
                    pendingAdded = nil
                    notice = .added(name)
                }
            }) {
                AddAccountView { name in
                    reload()
                    state.accountVersion += 1
                    pendingAdded = name
                }
            }
            .alert(notice?.title ?? "", isPresented: Binding(
                get: { notice != nil },
                set: { if !$0 { notice = nil } }
            )) {
                Button("好") { notice = nil }
            } message: {
                Text(notice?.message ?? "")
            }
        }
    }

    // MARK: - 头部

    /// 定时签到入口：只留一个图标 + 名字，细节（怎么加自动化、跨零点）在设置页里讲。
    /// 首页不重复那段说明，把空间留给账号列表。
    private var scheduleShortcut: some View {
        Button {
            state.tab = 3
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 12, weight: .semibold))
                Text("定时签到")
                    .font(.caption.weight(.medium))
                Spacer(minLength: 6)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.xs)
            .frame(maxWidth: .infinity)
            .background(CardStyle.background)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("到设置里看怎么用快捷指令定时")
    }
    private var header: some View {
        Text(TodayFormat.dateLine())
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.bottom, 4)
    }

    /// 所有启用账号都做完了。
    private var allAccountsDone: Bool {
        totalAccounts > 0 && doneAccounts >= totalAccounts
    }

    private var buttonTitle: String {
        if running { return "执行中…" }
        return allAccountsDone ? "今日已完成所有项目" : "一键执行"
    }

    private var doneAccounts: Int {
        let heybox = enabledAccounts.filter { account in
            let total = heyboxTotal(account)
            return total > 0 && heyboxDone(account) >= total
        }.count
        let others = enabledPlatformAccounts.filter { account in
            let total = platformTotal(account)
            return total > 0 && platformDone(account) >= total
        }.count

        return heybox + others
    }

    /// 首页要按平台分组显示，这里给出「有账号的其它平台」，顺序固定。
    private var otherPlatforms: [PlatformKind] {
        PlatformKind.allCases.filter { kind in
            kind != .heybox && platformAccounts.contains { $0.platform == kind }
        }
    }

    /// 总进度只算启用中的账号：停用的账号不参与一键执行，也不该永远拖着「还差几个」。
    private var enabledAccounts: [StoredAccount] { accounts.filter { $0.enabled } }
    private var enabledPlatformAccounts: [PlatformAccount] { platformAccounts.filter { $0.enabled } }

    private var totalAccounts: Int { enabledAccounts.count + enabledPlatformAccounts.count }

    // MARK: - 进度卡

    private var progressCard: some View {
        VStack(spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(doneAccounts)")
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle(doneAccounts > 0 ? Color.green : Color.primary)
                    Text("/ \(totalAccounts)")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("已完成")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                Button {
                    runAll()
                } label: {
                    Text(buttonTitle)
                        .font(.subheadline.bold())
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(allAccountsDone ? Color.green.opacity(0.16) : Color(.label))
                        .foregroundStyle(allAccountsDone ? Color.green : Color(.systemBackground))
                        .clipShape(Capsule())
                }
                .disabled(running || totalAccounts == 0 || allAccountsDone)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill))
                    if totalAccounts > 0 {
                        Capsule()
                            .fill(Color.green)
                            .frame(width: geo.size.width * CGFloat(doneAccounts) / CGFloat(totalAccounts))
                    }
                }
            }
            .frame(height: 6)
        }
        .padding(18)
        .background(CardStyle.background)
    }

    /// 需要补 stoken 的米游社账号（启用中的）。
    private var stokenNeeds: [PlatformAccount] {
        enabledPlatformAccounts.filter { MiHoYoStokenNeed.needs($0) }
    }

    /// 首页最显眼的一条提示：直接说明哪个号、为什么、点哪里。
    private func stokenCard(_ account: PlatformAccount) -> some View {
        Button {
            stokenTarget = account
        } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .frame(width: 38, height: 38)
                    .background(Palette.accent.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text("米游社 · \(account.display) 要补 stoken")
                        .font(.subheadline.weight(.semibold))
                    Text("原神酒馆打卡已经掉线，游戏签到也受影响")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                Text("去扫码")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Palette.accent, in: Capsule())
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.accent.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Palette.accent.opacity(0.35), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 空态

    private var emptyCard: some View {
        EmptyStateCard(
            icon: "person.crop.circle.badge.plus",
            title: "还没有账号",
            message: "小黑盒用手机号收验证码；哔哩哔哩扫码或网页登录；米游社、库街区走网页登录。登录后这里按账号显示今天的进度。",
            actionTitle: "登录账号"
        ) {
            showAdd = true
        }
        .background(CardStyle.background)
    }

    // MARK: - 动作

    private func reload() {
        accounts = AccountStore.all()
        records = RecordStore.all()
        platformAccounts = PlatformAccountStore.all()
        // 一次全量解码，再按当前账号和今天的 key 过滤，别每个账号都重读一遍存储。
        let today = PlatformRecordStore.todayKey()
        let ids = Set(platformAccounts.map(\.id))
        var map: [String: PlatformDailyRecord] = [:]
        for record in PlatformRecordStore.all() where record.day == today && ids.contains(record.account) {
            map[record.account] = record
        }
        platformRecords = map
    }

    private func recordTime(_ id: String) -> String? {
        guard let record = RecordStats.todayRecord(id, records: records) else { return nil }
        return TodayFormat.time(record.updatedAt)
    }

    /// 小黑盒：签到永远算，三个分享按账号的任务开关决定是否计入分母。
    private func heyboxTotal(_ account: StoredAccount) -> Int {
        1 + TaskKind.allCases.filter { $0 != .sign && TaskPrefs.isEnabled($0, account: account.id) }.count
    }

    private func heyboxDone(_ account: StoredAccount) -> Int {
        let done = state.taskDone[account.id] ?? []
        return done.filter { $0 == .sign || TaskPrefs.isEnabled($0, account: account.id) }.count
    }

    /// 其他平台：开了几个任务，分母就是几。
    /// 关掉的槽不算；今天判定不适用（没开大会员、没绑角色）的槽也不占格子，
    /// 否则「明明全做完了还差一项」。
    private func platformProgress(_ account: PlatformAccount) -> (done: Int, total: Int) {
        // 今天判定「不适用」的槽（没开会员 / 没绑角色）和暂停中的槽不占格子：
        // 不剔的话没开大会员 / 风控暂停的号会永远差一项。
        let notEligible = state.platformEligibility[account.id]?.notEligibleSlots ?? []
        let base = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
            .subtracting(notEligible)
        let record = platformRecords[account.id]
        var done = Set(
            (record?.tasks ?? [:])
                .filter { $0.value == PlatformTaskState.finish.rawValue }
                .map { $0.key }
        )
        done.formUnion(state.platformDone[account.id] ?? [])
        let paused = TaskPauseStore.pausedSlots(accountId: account.id, platform: account.platform)
            .subtracting(done)
        let slots = TaskPauseStore.countableSlots(base, excluding: paused)
        guard let record else {
            return (done.intersection(slots).count, slots.count)
        }
        let counted = record.countedSlots(slots)
        return (done.intersection(counted).count, counted.count)
    }

    private func platformTotal(_ account: PlatformAccount) -> Int {
        platformProgress(account).total
    }

    private func platformDone(_ account: PlatformAccount) -> Int {
        platformProgress(account).done
    }

    /// 整个首页扫一遍：小黑盒任务列表 + 平台登录态与可确认的完成项。
    /// 下拉刷新和每天的首次打开都走这里。
    private func fullRefresh() async {
        guard !refreshingAll else { return }
        refreshingAll = true
        defer { refreshingAll = false }
        await TodayRefresher.refreshAll(state, force: true)
        await refreshPlatforms()
        reload()
        DailyCache.markAutoRefreshed()
    }

    /// 平台账号也探一遍：登录态 + 服务端能确认的完成项。
    private func refreshPlatforms() async {
        for var current in PlatformAccountStore.all() {
            let result = await PlatformCheckinService.inspect(current)
            // 账号正忙（执行中）时 inspect 返回 .checking：不覆盖状态、不写回凭据，也不做资格检测。
            if result.status == .checking { continue }
            if let fresh = result.refreshed {
                PlatformAccountStore.setCookies(current.id, fresh)
                // 资格检测要用刷新后的新 Cookie，不能拿旧 account。
                current.cookies = fresh
            }
            state.platformStatus[current.id] = result.status
            state.platformDone[current.id] = result.done
            DailyCache.setPlatformDone(current.id, result.done)
            // 顺带做只读资格检测：今天哪些槽「不适用」，今天页的分母马上就能对上。
            if current.platform.hasEligibilityCheck {
                let report = await PlatformCheckinService.eligibility(current)
                let previous = state.platformEligibility[current.id]
                if report.hasVerdicts || previous == nil {
                    state.platformEligibility[current.id] = report
                    DailyCache.setPlatformEligibility(current.id, report)
                }
            }
        }
    }

    private func platformTime(_ id: String) -> String? {
        guard let record = platformRecords[id] else { return nil }
        return TodayFormat.time(record.updatedAt)
    }

    /// 一眼看账号此刻在干什么：正在跑 / 排队 / 空闲。
    private func rowPhase(_ id: String) -> AccountRunPhase {
        if state.executingAccounts.contains(id) { return .running }
        if state.waitingAccounts.contains(id) { return .waiting }
        return .idle
    }

    private func runAll() {
        // 点击时同步占位，预检 await 期间按钮和状态已经进入执行态，连点不会并发跑多轮。
        guard !running else { return }
        running = true
        // 断网就别往下跑了：按钮不进执行态、不刷一排平台错误。
        // 同一段离线只弹一次；已经弹过就把话留在页面里，不刷屏。
        Task { @MainActor in
            guard await NetworkGate.preflightCached() else {
                running = false
                // 用户主动点的一键执行：命中没网就弹窗，不占「整段离线只弹一次」的配额。
                // 以前这里会退化成页面最下面一行小字，用户点了执行只看到一行字，等于没反馈。
                if OfflinePrompt.needsAlertForUserAction() {
                    notice = .offline
                } else {
                    message = NetworkGate.offlineRunAllText
                }
                return
            }
            performRunAll()
        }
    }

    /// 真的开始跑：预检通过后才进来（`runAll` 负责挡断网并已把 running 置为 true）。
    private func performRunAll() {
        guard running else { return }
        message = nil

        // 先把所有要跑的槽都标成「等待」，进详情页就能看到排队状态
        let phases = stepPhases
        let heyboxAccounts = AccountStore.enabled()
        for account in heyboxAccounts {
            phases.prepareSteps(account.id, slots: TaskKind.allCases.map(\.rawValue))
        }
        let platformAccounts = PlatformAccountStore.enabled()
        for account in platformAccounts {
            let notEligible = state.platformEligibility[account.id]?.notEligibleSlots ?? []
            let paused = TaskPauseStore.pausedSlots(accountId: account.id, platform: account.platform)
                .subtracting(state.platformDone[account.id] ?? [])
            let slots = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
                .subtracting(notEligible)
                .subtracting(paused)
            phases.prepareSteps(account.id, slots: Array(slots))
        }

        let appState = state
        // 排队集合只放「还没做完」的账号，已经全部完成的账号不进队列，也不显示「等待」。
        let heyboxPending = heyboxAccounts.filter { account in
            let total = heyboxTotal(account)
            return total == 0 || heyboxDone(account) < total
        }
        let platformPending = platformAccounts.filter { account in
            let total = platformTotal(account)
            return total == 0 || platformDone(account) < total
        }
        state.beginQueue(heyboxPending.map(\.id) + platformPending.map(\.id))
        skippedLabels = []

        // 需要用户手动处理的账号（风控 / 人机验证）：执行完统一弹一次。
        var manualLabels: [String] = []

        Task { @MainActor in
            let heyboxText = await CheckinService.runAll(
                onAccountStart: { accountId in
                    Task { @MainActor in appState.markRunning(accountId) }
                },
                onAccountEnd: { accountId in
                    Task { @MainActor in
                        appState.markFinished(accountId)
                    }
                },
                onStep: { accountId, step in
                    Task { @MainActor in
                        phases.setStep(accountId, slot: step.kind.rawValue, status: step.status)
                    }
                },
                onSkipped: { accountId, display in
                    Task { @MainActor in
                        appState.markFinished(accountId)
                        skippedLabels.append("小黑盒｜\(display)")
                    }
                }
            )
            let platformText = await PlatformCheckinService.runAll(
                onAccount: { accountId in
                    Task { @MainActor in appState.markRunning(accountId) }
                },
                onAccountEnd: { accountId in
                    Task { @MainActor in appState.markFinished(accountId) }
                },
                onStep: { accountId, slot, status in
                    Task { @MainActor in
                        phases.setStep(accountId, slot: slot, status: status)
                    }
                },
                onSkipped: { accountId, display in
                    Task { @MainActor in
                        appState.markFinished(accountId)
                        skippedLabels.append(display)
                    }
                },
                onNeedsManual: { _, guidance in
                    Task { @MainActor in manualLabels.append(guidance) }
                }
            )
            records = RecordStore.all()
            state.recordVersion += 1
            reload()
            await TodayRefresher.refreshAll(state, force: true)
            DailyCache.markAutoRefreshed()
            // 正常跑完不再往今天页贴全账号结果大卡：各账号结果在账号行和详情页看，
            // 需要手动处理的事在对应账号详情页「每日任务」下方有小卡片。
            // 只有跑到一半断网这种异常中止才把摘要留在页面上（下面 offline 分支）。
            let parts = [heyboxText, platformText].filter { !$0.isEmpty }

            // 跑完就把锁屏 / 灵动岛对齐一次：全完成直接收掉，还有没做完的就更新成最新数字。
            let missed = await MissedReminder.check()
            if missed.isEmpty {
                await MissedActivityController.end()
                await ReminderScheduler.cancelToday()
                await ReminderScheduler.reschedule(completedToday: true)
            } else {
                // 没到设定时间就不挂实时活动，交给到点那条通知；到点了才在锁屏留「还差几个」。
                await MissedReminder.showActivity(missed)
            }
            state.endQueue()
            running = false
            // 弹窗优先级：断网整批没跑 > 需要手动处理（风控 / 验证码）> 因「已经在跑」被跳过 > 不弹。
            // 中途断网由两处 runAll 内部判定，返回的句子都以「网络未连接」开头（整批没跑 / 已中止剩余 N 个）。
            let offline = [heyboxText, platformText].contains { $0.hasPrefix("网络未连接") }
            if offline {
                // 跑到一半断网属于「执行结果」：已经跑了一部分，摘要（含「已中止剩余 N 个」）
                // 留在页面里，不弹窗。弹窗只留给「这次压根没开始」。
                message = parts.joined(separator: "\n")
            } else if !manualLabels.isEmpty {
                notice = .needsManual(manual: manualLabels, skipped: skippedLabels)
            } else if !skippedLabels.isEmpty {
                notice = .skipped(skippedLabels)
            }
        }
    }
}

/// 今天页的账号行：左边竖条表示完成度，右边是勾或圈 + 今日执行时间。
/// 一键执行时账号行的状态：排队 / 正在跑 / 空闲。
enum AccountRunPhase {
    case idle, waiting, running
}

struct AccountRowCard: View {

    let account: StoredAccount
    let done: Int
    /// 只算启用中的任务：关掉的任务不该拖累分母。
    let total: Int
    let time: String?
    let refreshing: Bool
    var phase: AccountRunPhase = .idle

    private var barColor: Color {
        if total > 0 && done >= total { return .green }
        if done > 0 { return .orange }
        return Color(.tertiaryLabel)
    }

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(barColor)
                .frame(width: 3, height: 34)

            PlatformIcon(size: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(account.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(account.enabled ? .primary : .secondary)
                    if !account.enabled {
                        // 停用状态用图标 + 灰度表达，不再占一颗胶囊写两个字。
                        Image(systemName: "pause.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .accessibilityLabel("已停用")
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 10, weight: .medium))
                    Text("\(done)/\(total)")
                        .font(.caption.monospacedDigit())
                }
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            if refreshing || phase == .running {
                ProgressView().controlSize(.mini)
            } else if phase == .waiting {
                Text("等待")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if total > 0 && done >= total {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.green)
                    .padding(6)
                    .background(Circle().fill(Color.green.opacity(0.15)))
            } else {
                Circle()
                    .stroke(Color(.tertiaryLabel), lineWidth: 1.5)
                    .frame(width: 18, height: 18)
            }

            if let time {
                Text(time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, Space.md)
        .padding(.horizontal, Space.md)
        .background(CardStyle.background)
    }
}

/// 今天页的弹窗内容。合成一个枚举是因为 SwiftUI 同一个视图挂多个 `.alert` 会互相抢。
enum TodayNotice: Identifiable {
    case added(String)
    case skipped([String])
    /// 风控 / 人机验证：这些账号今天不再自动重试，需要用户去官方 App 手动处理一次。
    /// `skipped` 一起带进来，是因为 SwiftUI 一个视图只挂一个 alert，分开弹会互相抢。
    case needsManual(manual: [String], skipped: [String])
    /// 整批因为断网没有执行：不写失败记录、不进分母。
    case offline

    var id: String {
        switch self {
        case .added(let name): return "added-\(name)"
        case .skipped(let labels): return "skipped-\(labels.joined(separator: ","))"
        case .needsManual(let manual, let skipped):
            return "manual-\(manual.joined(separator: ","))-\(skipped.count)"
        case .offline: return "offline"
        }
    }

    var title: String {
        switch self {
        case .added: return "添加成功"
        case .skipped: return "这些账号正在执行"
        case .needsManual: return "这些账号需要你手动处理一次"
        case .offline: return "网络未连接"
        }
    }

    var message: String {
        switch self {
        case .added(let name):
            return Copy.added(name)
        case .skipped(let labels):
            return "已跳过本次重复触发：\n" + labels.joined(separator: "\n")
                + "\n\n等它跑完再看结果，不用重复点。"
        case .needsManual(let manual, let skipped):
            var text = manual.joined(separator: "\n\n")
            if !skipped.isEmpty {
                text += "\n\n另外这些账号正在执行，已跳过本次重复触发：\n"
                    + skipped.joined(separator: "\n")
            }
            return text
        case .offline:
            return NetworkGate.offlineRunAllText
        }
    }
}
