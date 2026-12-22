import Foundation

/// 一天一个账号的一条签到记录。同一天多次执行会合并，取并集。
struct DayRecord: Codable, Identifiable {
    let account: String
    let day: String
    var signDone: Bool
    var postDone: Bool
    var commentDone: Bool
    var gameDone: Bool
    var coin: Int64
    var exp: Int64
    var streak: Int64
    var message: String
    var updatedAt: Date

    var id: String { "\(account)-\(day)" }

    func done(_ kind: TaskKind) -> Bool {
        switch kind {
        case .sign: return signDone
        case .sharePost: return postDone
        case .shareComment: return commentDone
        case .shareGame: return gameDone
        }
    }

    var doneCount: Int {
        TaskKind.allCases.filter { done($0) }.count
    }

    var allDone: Bool { doneCount == TaskKind.allCases.count }
}

/// 记录页的数据源。纯本地，不涉及账号凭据，放 UserDefaults 即可。
enum RecordStore {

    private static let key = "heybox-day-records"
    private static let keepDays = 120

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func todayKey(_ date: Date = Date()) -> String {
        dayFormatter.string(from: date)
    }

    static func all() -> [DayRecord] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([DayRecord].self, from: data) else {
            return []
        }
        return list.sorted { $0.day > $1.day }
    }

    /// 把一次执行结果合并进当天的记录。
    @discardableResult
    static func merge(outcome: CheckinOutcome, account: String) -> DayRecord {
        let day = todayKey()
        var list = all()

        var record = list.first { $0.account == account && $0.day == day } ?? DayRecord(
            account: account,
            day: day,
            signDone: false,
            postDone: false,
            commentDone: false,
            gameDone: false,
            coin: 0,
            exp: 0,
            streak: 0,
            message: "",
            updatedAt: Date()
        )

        for kind in TaskKind.allCases {
            guard outcome.results[kind] == .done else { continue }
            switch kind {
            case .sign: record.signDone = true
            case .sharePost: record.postDone = true
            case .shareComment: record.commentDone = true
            case .shareGame: record.gameDone = true
            }
        }
        if outcome.coin != 0 { record.coin = outcome.coin }
        if outcome.exp != 0 { record.exp = outcome.exp }
        if outcome.streak != 0 { record.streak = outcome.streak }
        record.message = outcome.message
        record.updatedAt = Date()

        list.removeAll { $0.account == account && $0.day == day }
        list.append(record)
        save(list)
        return record
    }

    static func save(_ list: [DayRecord]) {
        var trimmed = list.sorted { $0.day > $1.day }
        if trimmed.count > keepDays { trimmed = Array(trimmed.prefix(keepDays)) }
        if let data = try? JSONEncoder().encode(trimmed) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
