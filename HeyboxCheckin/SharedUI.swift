import SwiftUI

/// 各页共用的卡片底、平台图标、时间格式和统计口径。
enum CardStyle {
    static var background: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color(.separator).opacity(0.35), lineWidth: 1)
            )
    }
}

/// 小黑盒的盒子图标（用 SF Symbol 拼出接近原版的样子）。
struct PlatformIcon: View {
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(Color(red: 0.94, green: 0.62, blue: 0.28).opacity(0.18))
            Image(systemName: "shippingbox.fill")
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(Palette.accent)
        }
        .frame(width: size, height: size)
    }
}

enum TodayFormat {

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "E"
        return f
    }()

    private static let dateLineFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    private static let shortFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "M/d"
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func dateLine(_ date: Date = Date()) -> String {
        dateLineFormatter.string(from: date)
    }

    /// 「周二」
    static func weekday(_ date: Date) -> String {
        weekdayFormatter.string(from: date)
    }

    /// 「12/22」
    static func shortMD(_ date: Date) -> String {
        shortFormatter.string(from: date)
    }

    static func time(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }
}

/// 记录的统计口径：连续天数、本月完成天数、今日记录。
enum RecordStats {

    static func todayRecord(_ account: String, records: [DayRecord]) -> DayRecord? {
        let key = RecordStore.todayKey()
        return records.first { $0.account == account && $0.day == key }
    }

    /// 连续「四件全完成」的天数。今天还没完成时从昨天往前数，不打断连击。
    static func streak(_ account: String, records: [DayRecord]) -> Int {
        let doneDays = Set(records
            .filter { $0.account == account && TaskPrefs.isComplete($0, account: account) }
            .map { $0.day })
        guard !doneDays.isEmpty else { return 0 }

        var count = 0
        var day = Date()
        var skippedToday = false

        while count < 400 {
            let key = RecordStore.todayKey(day)
            if doneDays.contains(key) {
                count += 1
            } else if !skippedToday && Calendar.current.isDateInToday(day) {
                skippedToday = true   // 今天还没做完，不算断
            } else {
                break
            }
            day = day.addingTimeInterval(-86_400)
        }
        return count
    }

    /// 本月四件全完成的天数。
    static func monthDone(_ account: String, records: [DayRecord]) -> Int {
        let prefix = RecordStore.todayKey().prefix(7)   // yyyy-MM
        return records.filter {
            $0.account == account && $0.day.hasPrefix(prefix) && TaskPrefs.isComplete($0, account: account)
        }.count
    }
}

/// 记录页与账号详情页共用的「最近七天」格子。
struct WeekStrip: View {

    let accountId: String
    let records: [DayRecord]

    private var days: [Date] {
        (0..<7).reversed().map { Date().addingTimeInterval(-Double($0) * 86_400) }
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(days, id: \.self) { day in
                let key = RecordStore.todayKey(day)
                let done = records
                    .first { $0.account == accountId && $0.day == key }
                    .map { TaskPrefs.isComplete($0, account: accountId) } ?? false
                let isToday = Calendar.current.isDateInToday(day)

                VStack(spacing: 7) {
                    Text(TodayFormat.weekday(day))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)

                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(done
                                  ? Color.green.opacity(0.14)
                                  : (isToday ? Color(.tertiarySystemFill) : Color.clear))
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(done ? Color.green.opacity(0.45) : Color(.separator).opacity(0.6),
                                    lineWidth: 1)
                        if done {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.green)
                        } else {
                            Circle()
                                .stroke(Color(.tertiaryLabel), lineWidth: 1.5)
                                .frame(width: 13, height: 13)
                        }
                    }
                    .frame(height: 56)

                    Text(TodayFormat.shortMD(day))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// 单个任务的完成标记：完成是勾，没完成是圈。
struct TaskMark: View {
    let done: Bool
    var size: CGFloat = 12

    var body: some View {
        Image(systemName: done ? "checkmark.circle.fill" : "circle")
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(done ? Color.green : Color(.tertiaryLabel))
    }
}


/// 首页 / 记录页 / 账号页的平台分组标题：小徽标 + 平台名。
struct PlatformSectionTitle: View {

    let platform: PlatformKind
    /// 需要补一句时写在这里（比如「1 个已停用」），和平台名拼成一段文字，避免两段字基线错位。
    var detail: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            PlatformBadge(platform: platform, size: 18)
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private var title: String {
        guard let detail, !detail.isEmpty else { return platform.label }
        return "\(platform.label) · \(detail)"
    }
}
