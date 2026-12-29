import SwiftUI

/// 「记录」页：顶部按账号筛选，下面是每个账号一张卡片（连续天数）。
/// 点卡片进二级页，视觉与「今天」页的账号二级页一致。
struct RecordView: View {

    @EnvironmentObject private var state: AppState
    @Environment(\.scenePhase) private var scenePhase

    @State private var accounts: [StoredAccount] = []
    @State private var records: [DayRecord] = []
    @State private var platformAccounts: [PlatformAccount] = []
    /// 顶部按平台筛：nil 表示「全部」。
    @State private var pickedPlatform: PlatformKind?
    /// 连续天数与副标题在 reload 时预计算好，body 里只读字典，不再每次重绘重算。
    @State private var heyboxStreaks: [String: Int] = [:]
    @State private var heyboxSubtitles: [String: String] = [:]
    @State private var platformStreaks: [String: Int] = [:]
    @State private var platformSubtitles: [String: String] = [:]

    /// 筛选 chip 的平台顺序：小黑盒在前，其余按已有账号出现。
    private var availablePlatforms: [PlatformKind] {
        var kinds: [PlatformKind] = []
        if !accounts.isEmpty { kinds.append(.heybox) }
        for kind in PlatformKind.allCases where kind != .heybox {
            if platformAccounts.contains(where: { $0.platform == kind }) { kinds.append(kind) }
        }
        return kinds
    }

    private var showsHeybox: Bool {
        guard !accounts.isEmpty else { return false }
        guard let pickedPlatform else { return true }
        return pickedPlatform == .heybox
    }

    private var shownPlatforms: [PlatformKind] {
        guard let pickedPlatform else { return otherPlatforms }
        return pickedPlatform == .heybox ? [] : [pickedPlatform]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    chips

                    if accounts.isEmpty && platformAccounts.isEmpty {
                        emptyCard
                    } else {
                        if showsHeybox {
                            PlatformSectionTitle(platform: .heybox)
                                .padding(.top, 4)

                            ForEach(accounts) { account in
                                NavigationLink {
                                    AccountRecordView(accountId: account.id)
                                } label: {
                                    RecordAccountCard(
                                        account: account,
                                        streak: heyboxStreaks[account.id] ?? 0,
                                        subtitle: heyboxSubtitles[account.id] ?? ""
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        ForEach(shownPlatforms, id: \.self) { kind in
                            PlatformSectionTitle(platform: kind)
                                .padding(.top, 4)

                            ForEach(platformAccounts.filter { $0.platform == kind }) { account in
                                NavigationLink {
                                    PlatformRecordView(accountId: account.id)
                                } label: {
                                    PlatformRecordCard(
                                        account: account,
                                        streak: platformStreaks[account.id] ?? 0,
                                        subtitle: platformSubtitles[account.id] ?? ""
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("记录")
            .onAppear { reload() }
            .onChange(of: state.recordVersion) { _ in reload() }
            .onChange(of: state.accountVersion) { _ in reload() }
            .onChange(of: scenePhase) { phase in
                // 快捷指令在后台跑完也会落记录，回到前台时重新读一次。
                if phase == .active { reload() }
            }
        }
    }

    // MARK: - 筛选

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("全部", isOn: pickedPlatform == nil) { pickedPlatform = nil }
                ForEach(availablePlatforms, id: \.self) { kind in
                    chip(kind.label, isOn: pickedPlatform == kind) {
                        pickedPlatform = kind
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func chip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? Color.primary : Color.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(isOn ? Color(.tertiarySystemFill) : Color.clear)
                .clipShape(Capsule())
        }
    }

    // MARK: - 空态

    private var emptyCard: some View {
        EmptyStateCard(
            icon: "tray",
            title: "还没有账号",
            message: "登录一个账号、执行一次签到，这里就会开始记录每天的结果。",
            actionTitle: "去「今天」登录"
        ) {
            state.tab = 0
        }
        .background(CardStyle.background)
    }

    // MARK: - 数据

    private func reload() {
        let list = AccountStore.all()
        let allRecords = RecordStore.all()
        let platforms = PlatformAccountStore.all()
        accounts = list
        records = allRecords
        platformAccounts = platforms

        var newHeyboxStreaks: [String: Int] = [:]
        var newHeyboxSubtitles: [String: String] = [:]
        for account in list {
            newHeyboxStreaks[account.id] = RecordStats.streak(account.id, records: allRecords)
            newHeyboxSubtitles[account.id] = subtitle(account.id)
        }
        heyboxStreaks = newHeyboxStreaks
        heyboxSubtitles = newHeyboxSubtitles

        var newPlatformStreaks: [String: Int] = [:]
        var newPlatformSubtitles: [String: String] = [:]
        for account in platforms {
            let slots = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
            newPlatformStreaks[account.id] = PlatformRecordStore.streak(account: account.id, slots: slots)
            newPlatformSubtitles[account.id] = platformSubtitle(account)
        }
        platformStreaks = newPlatformStreaks
        platformSubtitles = newPlatformSubtitles

        if let pickedPlatform, !availablePlatforms.contains(pickedPlatform) {
            self.pickedPlatform = nil
        }
    }

    private var otherPlatforms: [PlatformKind] {
        PlatformKind.allCases.filter { kind in
            kind != .heybox && platformAccounts.contains { $0.platform == kind }
        }
    }

    /// 卡片副标题：今天有记录就说今天；今天还没跑就说最近一次是哪天，别把有历史写成「还没有记录」。
    private func platformSubtitle(_ account: PlatformAccount) -> String {
        let slots = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
        if let today = PlatformRecordStore.today(account: account.id) {
            // 今天分母和今天页同口径：资格检测判的「不适用」槽、暂停中的槽与记录里的 skip 都不占分母
            // （skip / paused 由 progress 里的 countedSlots 再兜一层）。
            let notEligible = DailyCache.platformEligibility(account.id)?.notEligibleSlots ?? []
            let doneSlots = Set(
                today.tasks.filter { $0.value == PlatformTaskState.finish.rawValue }.map { $0.key }
            )
            let paused = TaskPauseStore.pausedSlots(accountId: account.id, platform: account.platform)
                .subtracting(doneSlots)
            let counted = TaskPauseStore.countableSlots(
                slots.subtracting(notEligible), excluding: paused
            )
            let p = today.progress(in: counted)
            return (p.total > 0 && p.done >= p.total) ? "今天已完成 \(p.done)/\(p.total)" : "今天完成 \(p.done)/\(p.total)"
        }
        guard let latest = PlatformRecordStore.records(account: account.id).first else {
            return "还没有记录"
        }
        let p = latest.progress(in: slots)
        return "\(latest.day.suffix(5)) 完成 \(p.done)/\(p.total)"
    }

    private func subtitle(_ id: String) -> String {
        let total = TaskPrefs.taskTotal(account: id)
        if let today = RecordStats.todayRecord(id, records: records) {
            let done = TaskPrefs.doneCount(today, account: id)
            return (total > 0 && done >= total) ? "今天已完成 \(done)/\(total)" : "今天完成 \(done)/\(total)"
        }
        guard let latest = records.filter({ $0.account == id }).max(by: { $0.day < $1.day }) else {
            return "还没有记录"
        }
        let done = TaskPrefs.doneCount(latest, account: id)
        return "\(latest.day.suffix(5)) 完成 \(done)/\(total)"
    }
}

/// 记录页的账号卡片：图标 + 名字 + 最近状态 + 连续天数。
struct RecordAccountCard: View {

    let account: StoredAccount
    let streak: Int
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            PlatformIcon(size: 36)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(account.displayName)
                        .font(.headline)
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
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(streak)")
                    .font(.title2.weight(.semibold))
                Text("天")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(CardStyle.background)
    }
}

/// 记录的二级页：和账号详情页同一套视觉（大标题 + 卡片 + 最近七天），
/// 内容换成历史统计与每日明细。
struct AccountRecordView: View {

    let accountId: String

    @State private var account: StoredAccount?
    @State private var records: [DayRecord] = []

    private var mine: [DayRecord] {
        records.filter { $0.account == accountId }.sorted { $0.day > $1.day }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(account?.displayName ?? "账号")
                    .font(.system(size: 38, weight: .bold))
                    .padding(.top, 4)

                statsCard

                VStack(alignment: .leading, spacing: 10) {
                    GroupLabel("最近七天")
                    WeekStrip(accountId: accountId, records: records)
                }

                VStack(alignment: .leading, spacing: 10) {
                    GroupLabel("每日明细")
                    if mine.isEmpty {
                        Text("还没有记录")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(18)
                            .background(CardStyle.background)
                    } else {
                        dayList
                    }
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 7) {
                    PlatformIcon(size: 26)
                    Text("小黑盒").font(.subheadline.weight(.medium))
                }
            }
        }
        .onAppear {
            account = AccountStore.find(accountId)
            records = RecordStore.all()
        }
        .toolbar(.hidden, for: .tabBar)
    }

    // MARK: - 统计

    private var statsCard: some View {
        HStack(spacing: 0) {
            stat("连续", "\(RecordStats.streak(accountId, records: records)) 天")
            divider
            stat("本月", "\(RecordStats.monthDone(accountId, records: records)) 天")
            divider
            stat("今日", todayStat)
        }
        .padding(.vertical, 18)
        .background(CardStyle.background)
    }

    /// 今日完成度按「启用中的任务」算，关掉的任务不进分母。
    private var todayStat: String {
        let total = TaskPrefs.taskTotal(account: accountId)
        let done = RecordStats.todayRecord(accountId, records: records)
            .map { TaskPrefs.doneCount($0, account: accountId) } ?? 0
        return "\(done)/\(total)"
    }

    private var divider: some View {
        Rectangle()
            .fill(Color(.separator).opacity(0.5))
            .frame(width: 1, height: 32)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(spacing: 5) {
            Text(value)
                .font(.title3.weight(.semibold))
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 每日明细

    private var dayList: some View {
        VStack(spacing: 0) {
            ForEach(mine.prefix(30)) { record in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.day)
                            .font(.subheadline.weight(.medium))
                        Text("\(TaskPrefs.doneCount(record, account: accountId))/\(TaskPrefs.taskTotal(account: accountId)) 已完成")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 6)

                    HStack(spacing: 6) {
                        ForEach(TaskKind.allCases) { kind in
                            TaskMark(done: record.done(kind), size: 13)
                        }
                    }

                    if record.coin != 0 {
                        Text("+\(record.coin)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 12)

                if record.id != mine.prefix(30).last?.id {
                    Divider().opacity(0.4)
                }
            }
        }
        .padding(.horizontal, 18)
        .background(CardStyle.background)
    }
}

/// 记录页的平台账号卡片：平台徽标 + 名字 + 最近状态 + 连续天数。
struct PlatformRecordCard: View {

    let account: PlatformAccount
    let streak: Int
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            PlatformBadge(platform: account.platform, size: 36)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(account.display)
                        .font(.headline)
                    Text(account.platform.label)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(account.platform.tint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(account.platform.tint.opacity(0.14))
                        .clipShape(Capsule())
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text("\(streak)")
                    .font(.title2.weight(.semibold))
                Text("天")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(CardStyle.background)
    }
}
