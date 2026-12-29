import SwiftUI

/// 记录页 → 平台账号：和小黑盒的 `AccountRecordView` 一套版式。
/// 只讲历史：统计、最近七天、每日明细。要动任务开关或执行，去账号页点进去。
struct PlatformRecordView: View {

    let accountId: String

    @State private var account: PlatformAccount?
    @State private var records: [PlatformDailyRecord] = []

    private var mine: [PlatformDailyRecord] {
        records.filter { $0.account == accountId }.sorted { $0.day > $1.day }
    }

    /// 分母只算启用中的槽，和账号详情页口径一致。
    private var slots: Set<String> {
        guard let account else { return [] }
        return PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
    }

    private var total: Int { slots.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(account?.display ?? "账号")
                    .font(.system(size: 38, weight: .bold))
                    .padding(.top, 4)

                statsCard

                VStack(alignment: .leading, spacing: 10) {
                    GroupLabel("最近七天")
                    if let account {
                        PlatformWeekStrip(account: account.id, platform: account.platform)
                    }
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
                    PlatformBadge(platform: account?.platform ?? .bilibili, size: 24)
                    Text(account?.platform.label ?? "记录")
                        .font(.subheadline.weight(.medium))
                }
            }
        }
        .onAppear(perform: load)
        .toolbar(.hidden, for: .tabBar)
    }

    private func load() {
        account = PlatformAccountStore.find(accountId)
        records = PlatformRecordStore.all()
    }

    // MARK: - 统计

    private var statsCard: some View {
        HStack(spacing: 0) {
            stat("连续", "\(PlatformRecordStore.streak(account: accountId, slots: slots)) 天")
            divider
            stat("本月", "\(monthDone) 天")
            divider
            stat("今日", todayStat)
        }
        .padding(.vertical, 18)
        .background(CardStyle.background)
    }

    /// 本月「所有启用任务都完成」的天数。
    private var monthDone: Int {
        let prefix = String(PlatformRecordStore.todayKey().prefix(7))
        guard total > 0 else { return 0 }
        return mine.filter { record in
            let p = record.progress(in: slots)
            return record.day.hasPrefix(prefix) && p.total > 0 && p.done >= p.total
        }.count
    }

    private var todayStat: String {
        // 今天「不适用」的槽（没开会员 / 没绑角色）和暂停中的槽都不占分母，和今天页口径一致。
        let base = slots.subtracting(DailyCache.platformEligibility(accountId)?.notEligibleSlots ?? [])
        let today = PlatformRecordStore.today(account: accountId)
        let doneSlots = Set(
            (today?.tasks ?? [:])
                .filter { $0.value == PlatformTaskState.finish.rawValue }
                .map { $0.key }
        )
        let paused: Set<String> = account.map {
            TaskPauseStore.pausedSlots(accountId: $0.id, platform: $0.platform).subtracting(doneSlots)
        } ?? []
        let todaySlots = TaskPauseStore.countableSlots(base, excluding: paused)
        let p = today?.progress(in: todaySlots) ?? (done: 0, total: todaySlots.count)
        return "\(p.done)/\(p.total)"
    }

    private func dayProgressText(_ record: PlatformDailyRecord) -> String {
        let p = record.progress(in: slots)
        return "\(p.done)/\(p.total) 已完成"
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
        let ordered = Array(mine.prefix(30))
        let slotList = slots.sorted()

        return VStack(spacing: 0) {
            ForEach(ordered) { record in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.day)
                            .font(.subheadline.weight(.medium))
                        Text(dayProgressText(record))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 6)

                    HStack(spacing: 5) {
                        ForEach(slotList, id: \.self) { slot in
                            Circle()
                                .fill(record.isDone(slot) && !record.isSkipped(slot)
                                      ? Color.green
                                      : Color(.tertiaryLabel).opacity(0.45))
                                .frame(width: 7, height: 7)
                        }
                    }

                    if let balance = record.balance, balance != 0 {
                        Text("\(balance)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 12)

                if record.id != ordered.last?.id {
                    Divider().opacity(0.4)
                }
            }
        }
        .padding(.horizontal, 18)
        .background(CardStyle.background)
    }
}
