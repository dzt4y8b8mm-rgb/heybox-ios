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

    /// 旧版本写下的记录可能少字段，缺的按默认值补上，别让整批历史因为一条解码失败全丢掉。
    init(account: String, day: String, signDone: Bool, postDone: Bool, commentDone: Bool,
         gameDone: Bool, coin: Int64, exp: Int64, streak: Int64, message: String, updatedAt: Date) {
        self.account = account
        self.day = day
        self.signDone = signDone
        self.postDone = postDone
        self.commentDone = commentDone
        self.gameDone = gameDone
        self.coin = coin
        self.exp = exp
        self.streak = streak
        self.message = message
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case account, day, signDone, postDone, commentDone, gameDone
        case coin, exp, streak, message, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        account = try c.decodeIfPresent(String.self, forKey: .account) ?? ""
        day = try c.decodeIfPresent(String.self, forKey: .day) ?? ""
        signDone = try c.decodeIfPresent(Bool.self, forKey: .signDone) ?? false
        postDone = try c.decodeIfPresent(Bool.self, forKey: .postDone) ?? false
        commentDone = try c.decodeIfPresent(Bool.self, forKey: .commentDone) ?? false
        gameDone = try c.decodeIfPresent(Bool.self, forKey: .gameDone) ?? false
        coin = try c.decodeIfPresent(Int64.self, forKey: .coin) ?? 0
        exp = try c.decodeIfPresent(Int64.self, forKey: .exp) ?? 0
        streak = try c.decodeIfPresent(Int64.self, forKey: .streak) ?? 0
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        updatedAt = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)).flatMap { $0 } ?? Date()
    }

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

    /// 串行队列：见 `AccountStore` 的说明。快捷指令并发跑多账号时会同时 merge，
    /// 没有这把锁就是「后写的整段覆盖先写的」。
    private static let queue = DispatchQueue(label: "cn.heybox.store.record")
    /// 存储后端：生产是 UserDefaults（和改造前一致），测试换 `MemoryBackend`。
    static var backend: StoreBackend = UserDefaultsBackend()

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

    static func all() -> [DayRecord] { queue.sync { allLocked() } }

    /// 无锁读：只允许在 `queue` 内部调用。
    private static func allLocked() -> [DayRecord] {
        guard let data = backend.read(key),
              let list = try? JSONDecoder().decode([DayRecord].self, from: data) else {
            return []
        }
        // 账号或日期为空的记录是坏数据，留着会干扰排序和统计。
        return list.filter { !$0.account.isEmpty && !$0.day.isEmpty }.sorted { $0.day > $1.day }
    }

    /// 把一次执行结果合并进当天的记录。
    @discardableResult
    static func merge(outcome: CheckinOutcome, account: String) -> DayRecord {
        queue.sync {
            let day = todayKey()
            var list = allLocked()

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
            saveLocked(list)
            return record
        }
    }

    static func save(_ list: [DayRecord]) {
        queue.sync { saveLocked(list) }
    }

    /// 无锁写：只允许在 `queue` 内部调用。
    private static func saveLocked(_ list: [DayRecord]) {
        // 按日期保留最近 keepDays 天；之前截的是总条数，多账号时每个账号保留不到 120 天。
        let cutoff = todayKey(Date().addingTimeInterval(-Double(keepDays - 1) * 86_400))
        let trimmed = list.filter { $0.day >= cutoff }.sorted { $0.day > $1.day }
        if let data = try? JSONEncoder().encode(trimmed) {
            _ = backend.write(data, account: key)
        }
    }

    static func clear() {
        backend.delete(key)
    }
}
