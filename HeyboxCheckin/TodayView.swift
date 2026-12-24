import SwiftUI

/// 「今天」页：总进度 + 已登录账号列表。点账号进二级页看明细。
/// 每次打开 App 都会自动刷一遍每个账号的今日完成情况；完成的打勾，没完成的画圈。
struct TodayView: View {

    @EnvironmentObject private var state: AppState

    @State private var accounts: [StoredAccount] = []
    @State private var records: [DayRecord] = []
    @State private var platformAccounts: [PlatformAccount] = []
    @State private var platformRecords: [String: PlatformDailyRecord] = [:]
    @State private var running = false
    @State private var showAdd = false
    @State private var pendingAdded: String?
    @State private var addedName: String?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    progressCard

                    if accounts.isEmpty && platformAccounts.isEmpty {
                        emptyCard
                    } else {
                        if !accounts.isEmpty {
                            PlatformSectionTitle(platform: .heybox)
                            ForEach(accounts) { account in
                                NavigationLink {
                                    AccountDetailView(accountId: account.id)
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
                                    PlatformDetailView(accountId: account.id)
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

                    Text("每日定时请在「快捷指令 → 自动化」里加一条个人自动化，动作选「一键签到」；只执行启用的账号。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .refreshable {
                await fullRefresh()
            }
            .onAppear {
                reload()
                // 一天只自动检测一次：今天已经刷过就直接用缓存，跨天才重新打接口。
                guard DailyCache.needsAutoRefresh else { return }
                Task { await fullRefresh() }
            }
            .onChange(of: state.accountVersion) { _ in
                reload()
                // 增删账号 / 切换启用状态，缓存不完整，必须重扫一次。
                Task { await fullRefresh() }
            }
            .onChange(of: state.recordVersion) { _ in
                records = RecordStore.all()
            }
            .sheet(isPresented: $showAdd, onDismiss: {
                if let name = pendingAdded {
                    pendingAdded = nil
                    addedName = name
                }
            }) {
                AddAccountView { name in
                    reload()
                    state.accountVersion += 1
                    pendingAdded = name
                }
            }
            .alert("添加成功", isPresented: Binding(
                get: { addedName != nil },
                set: { if !$0 { addedName = nil } }
            )) {
                Button("好") { addedName = nil }
            } message: {
                Text("\(addedName ?? "") 已加入账号列表，默认启用，可以直接在「今天」执行签到。")
            }
        }
    }

    // MARK: - 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("今天")
                .font(.largeTitle.bold())
            Text(TodayFormat.dateLine())
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 6)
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

    // MARK: - 空态

    private var emptyCard: some View {
        VStack(spacing: 12) {
            PlatformIcon(size: 44)
            Text("还没有账号").font(.headline)
            Text("小黑盒用手机号收验证码登录；哔哩哔哩、米游社用扫码登录。登录后这里会显示每个账号今天的任务进度。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                showAdd = true
            } label: {
                Text("登录账号")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Color.orange)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
        .padding(.horizontal, 18)
        .background(CardStyle.background)
    }

    // MARK: - 动作

    private func reload() {
        accounts = AccountStore.all()
        records = RecordStore.all()
        platformAccounts = PlatformAccountStore.all()
        var map: [String: PlatformDailyRecord] = [:]
        for account in platformAccounts {
            if let record = PlatformRecordStore.today(account: account.id) {
                map[account.id] = record
            }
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
        let slots = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
        guard let record = platformRecords[account.id] else {
            return ((state.platformDone[account.id] ?? []).intersection(slots).count, slots.count)
        }
        let counted = record.countedSlots(slots)
        var done = Set(record.tasks.filter { $0.value == PlatformTaskState.finish.rawValue }.keys)
        done.formUnion(state.platformDone[account.id] ?? [])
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
        await TodayRefresher.refreshAll(state, force: true)
        await refreshPlatforms()
        reload()
        DailyCache.markAutoRefreshed()
    }

    /// 平台账号也探一遍：登录态 + 服务端能确认的完成项。
    private func refreshPlatforms() async {
        for account in PlatformAccountStore.all() {
            let result = await PlatformCheckinService.inspect(account)
            state.platformStatus[account.id] = result.status
            state.platformDone[account.id] = result.done
            DailyCache.setPlatformDone(account.id, result.done)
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
        running = true
        message = nil

        // 先把所有要跑的槽都标成「等待」，进详情页就能看到排队状态
        let heyboxAccounts = AccountStore.enabled()
        for account in heyboxAccounts {
            state.prepareSteps(account.id, slots: TaskKind.allCases.map(\.rawValue))
        }
        let platformAccounts = PlatformAccountStore.enabled()
        for account in platformAccounts {
            let slots = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
            state.prepareSteps(account.id, slots: Array(slots))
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

        Task {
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
                        appState.setStep(accountId, slot: step.kind.rawValue, status: step.status)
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
                        appState.setStep(accountId, slot: slot, status: status)
                    }
                }
            )
            records = RecordStore.all()
            state.recordVersion += 1
            reload()
            await TodayRefresher.refreshAll(state, force: true)
            DailyCache.markAutoRefreshed()
            let parts = [heyboxText, platformText].filter { !$0.isEmpty }
            message = parts.joined(separator: "\n")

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
                    if !account.enabled {
                        Text("已停用")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.gray.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                HStack(spacing: 4) {
                    Text("小黑盒").font(.caption2).foregroundStyle(.secondary)
                    Text("·").font(.caption2).foregroundStyle(.secondary)
                    Text("\(done)/\(total)").font(.caption2).foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 6)

            if refreshing || phase == .running {
                ProgressView().controlSize(.mini)
            } else if phase == .waiting {
                Text("等待")
                    .font(.caption2)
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
        .padding(.vertical, 14)
        .padding(.horizontal, 14)
        .background(CardStyle.background)
    }
}
