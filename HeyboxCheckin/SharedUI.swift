import SwiftUI

/// 各页共用的卡片底、平台图标、时间格式和统计口径。
/// 跨页面共用的一句文案：同一件事只在这里写一次，改口径改这里。
enum Copy {
    /// 添加账号成功：今天页与账号页两个入口都用这一句。
    static func added(_ name: String) -> String {
        "\(name) 已添加，可在「今天」直接执行"
    }
}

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

/// 周条里的一天：id 用稳定的日期 key，避免每次重绘按 `Date()` 重新生成 id 导致七格全重建。
struct WeekDay: Identifiable {
    let id: String
    let date: Date

    /// 最近七天（今天在最后），从当天零点开始按自然日倒推。
    static func lastSevenDays() -> [WeekDay] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<7).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return WeekDay(id: RecordStore.todayKey(date), date: date)
        }
    }
}

/// 记录页与账号详情页共用的「最近七天」格子。
struct WeekStrip: View {

    let accountId: String
    let records: [DayRecord]

    private var days: [WeekDay] { WeekDay.lastSevenDays() }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(days) { item in
                let day = item.date
                let key = item.id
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
/// 任务行右侧的实时状态：正在签到转圈、已签打勾、失败橙叹号、没签空心圈。
/// 首页一键执行时会逐项写 StepPhases，这里直接读，所以二级页和首页同步。
/// `.skipped`（今天不适用）不算完成，这里**不**画勾——它不进分母，
/// 画成绿勾会和「今日已完成 2/2」打架（0.25.1 修；0.26.0 起统一叫「不适用」）。
struct TaskStateMark: View {

    /// 这一项此刻的阶段（nil 表示今天没跑过）。
    let phase: TaskStatus?
    /// 今天是否已经确认完成（服务端或本地记录）。
    let done: Bool
    /// 这一项是否参与今天的签到。关掉的项画一道横线，不画空心圈，免得误读成「还没签」。
    var enabled: Bool = true

    var body: some View {
        Group {
            if !enabled {
                Image(systemName: "minus.circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color(.tertiaryLabel))
            } else if phase == .running {
                ProgressView().controlSize(.mini)
            } else if phase == .failed {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.orange)
            } else if done || phase == .done {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.green)
            } else {
                Image(systemName: "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color(.tertiaryLabel))
            }
        }
        // 固定宽度，四种状态切换时右边的内容不会左右跳。
        .frame(width: 20)
    }
}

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


// MARK: - 统一报错弹窗

/// App 里所有「报错」都走这里：弹窗说明，不再用行内小字。
/// 进度、成功摘要这类「结果」仍然留页面里，因为这些不是错误。
private struct ErrorAlertModifier: ViewModifier {
    @Binding var text: String?

    func body(content: Content) -> some View {
        content.alert("出错了", isPresented: Binding(
            get: { text != nil },
            set: { if !$0 { text = nil } }
        )) {
            Button("知道了", role: .cancel) { text = nil }
        } message: {
            Text(text ?? "")
        }
    }
}

/// 断网提示：标题就是「网络未连接」。
///
/// 和 `errorAlert` 分开，是因为断网**不是错误**：写「出错了」会让用户以为账号或接口坏了，
/// 还会被当成一次失败去查记录。同一段离线只弹一次（`OfflinePrompt`），
/// 第二次以后的反馈由页面里的摘要承担，不刷屏。
private struct OfflineAlertModifier: ViewModifier {
    @Binding var isPresented: Bool
    var title: String
    var text: String

    func body(content: Content) -> some View {
        content.alert(title, isPresented: $isPresented) {
            Button("知道了", role: .cancel) { }
        } message: {
            Text(text)
        }
    }
}

/// 一个视图只挂一个「说明类」弹窗。
///
/// 断网、重登成功、跑完汇总这些都不是错误，但以前各挂一个 `.alert`：断网一个、结果一个，
/// 两边同时要弹时谁先谁后不确定，真机上就出现过「只看到一个，另一个不再冒出来」。
/// 现在同一份数据承载，同一时刻最多一个，关掉就清空。
struct ViewNotice: Equatable {
    var title: String
    var message: String
}

private struct NoticeAlertModifier: ViewModifier {
    @Binding var notice: ViewNotice?

    func body(content: Content) -> some View {
        content.alert(notice?.title ?? "", isPresented: Binding(
            get: { notice != nil },
            set: { if !$0 { notice = nil } }
        )) {
            Button("知道了", role: .cancel) { notice = nil }
        } message: {
            Text(notice?.message ?? "")
        }
    }
}

extension View {
    /// 说明类弹窗：标题 + 正文 + 「知道了」，关掉留在当前页。
    func noticeAlert(_ notice: Binding<ViewNotice?>) -> some View {
        modifier(NoticeAlertModifier(notice: notice))
    }

    /// 把 String? 绑成弹窗：赋非空值就弹，点「知道了」清空。
    func errorAlert(_ text: Binding<String?>) -> some View {
        modifier(ErrorAlertModifier(text: text))
    }

    /// 断网弹窗：只说明问题，点「知道了」留在当前页，已填内容与进行中的操作都不清空。
    func offlineAlert(
        _ isPresented: Binding<Bool>,
        text: String = NetworkGate.offlineText,
        title: String = "网络未连接"
    ) -> some View {
        modifier(OfflineAlertModifier(isPresented: isPresented, title: title, text: text))
    }
}

extension Error {
    /// 下拉刷新时 SwiftUI 会取消刷新任务，URLSession 随之抛 NSURLErrorCancelled。
    /// 这不是用户的错，也不该弹「出错了」，直接当没发生。
    var isCancellation: Bool {
        if self is CancellationError { return true }
        let ns = self as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return true }
        return localizedDescription.lowercased() == "cancelled"
    }
}
