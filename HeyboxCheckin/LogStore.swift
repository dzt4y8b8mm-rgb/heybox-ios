import Foundation

/// 本机运行日志：内存里留最近若干行，同时往 Documents 里追加一份文本文件。
/// 只记接口路径、返回状态和错误摘要，**不记** pkey、手机号、验证码、完整 URL 查询串。
/// 供「设置 → 诊断 → 查看运行日志」读取。
enum LogStore {

    private static let lock = NSLock()
    private static let writer = DispatchQueue(label: "cn.heybox.checkin.log")
    private static let maxLines = 2000
    private static let maxFileBytes = 1_500_000

    /// 日志保留天数，0 表示不自动清理。默认 7 天。
    private static let retentionKey = "log-retention-days"
    private static let lastPruneKey = "log-last-prune"

    private static var lines: [String] = []

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// Documents/盒签/logs/app.log
    static var fileURL: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("盒签/logs/app.log")
    }

    // MARK: - 写入

    static func info(_ tag: String, _ message: String) { append("I", tag, message) }
    static func warn(_ tag: String, _ message: String) { append("W", tag, message) }
    static func error(_ tag: String, _ message: String) { append("E", tag, message) }

    private static func append(_ level: String, _ tag: String, _ message: String) {
        let oneLine = message
            .replacingOccurrences(of: "\n", with: " ⏎ ")
            .prefix(800)
        let line = "\(formatter.string(from: Date())) [\(level)] \(tag) | \(oneLine)"

        lock.lock()
        lines.append(line)
        if lines.count > maxLines { lines.removeFirst(lines.count - maxLines) }
        lock.unlock()

        // 写盘和「按天清理」都丢到后台串行队列，别在主线程读整个日志文件。
        writer.async {
            writeToFile(line)
            prune()
        }
    }

    private static func writeToFile(_ line: String) {
        let url = fileURL
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int, size > maxFileBytes {
            try? fm.removeItem(at: url)
        }

        guard let data = (line + "\n").data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    // MARK: - 读取

    /// 内存里的最近日志（本次启动以来）。
    static func recentText() -> String {
        lock.lock()
        let copy = lines
        lock.unlock()
        return copy.joined(separator: "\n")
    }

    /// 磁盘上的完整日志，读失败就退回内存里的。
    static func fileText() -> String {
        if let text = try? String(contentsOf: fileURL, encoding: .utf8), !text.isEmpty {
            return text
        }
        return recentText()
    }

    /// 抓取：最近 N 行，够定位问题又不至于太长。
    static func capture(maxLines limit: Int = 1200) -> String {
        let all = fileText().split(separator: "\n", omittingEmptySubsequences: false)
        let tail = all.suffix(limit).joined(separator: "\n")
        if all.count > limit {
            return "（共 \(all.count) 行，以下是最近 \(limit) 行）\n" + tail
        }
        return tail
    }

    // MARK: - 保留时间

    /// 可选的保留天数，0 = 永久（不自动清理）。
    static let retentionOptions = [1, 7, 15, 30, 0]

    /// 保留几天。0 = 不自动清理。旧版本存过 3 / 14 这类值，读的时候归一成 7。
    static var retentionDays: Int {
        get {
            if UserDefaults.standard.object(forKey: retentionKey) == nil { return 7 }
            let value = UserDefaults.standard.integer(forKey: retentionKey)
            return retentionOptions.contains(value) ? value : 7
        }
        set {
            UserDefaults.standard.set(newValue, forKey: retentionKey)
            _ = prune(force: true)
        }
    }

    static var lineCount: Int {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return 0 }
        return text.split(separator: "\n", omittingEmptySubsequences: true).count
    }

    /// 按保留天数删掉超期行，返回删掉的行数。
    /// 默认一天最多跑一次（启动时 + 写日志时顺手检查），force 时立即执行。
    @discardableResult
    static func prune(force: Bool = false) -> Int {
        let days = retentionDays
        guard days > 0 else { return 0 }

        let today = dayKey(Date())
        if !force, UserDefaults.standard.string(forKey: lastPruneKey) == today { return 0 }

        let url = fileURL
        guard let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty else {
            UserDefaults.standard.set(today, forKey: lastPruneKey)
            return 0
        }

        let calendar = Calendar.current
        let cutoff = calendar.date(byAdding: .day, value: -(days - 1),
                                   to: calendar.startOfDay(for: Date())) ?? Date()

        var kept: [Substring] = []
        var removed = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if let date = stampDate(raw), date < cutoff {
                removed += 1
            } else {
                kept.append(raw)
            }
        }

        if removed > 0 {
            let out = kept.isEmpty ? "" : kept.joined(separator: "\n") + "\n"
            let tmp = url.appendingPathExtension("tmp")
            if (try? out.write(to: tmp, atomically: true, encoding: .utf8)) != nil {
                _ = try? FileManager.default.removeItem(at: url)
                try? FileManager.default.moveItem(at: tmp, to: url)
            }
        }

        UserDefaults.standard.set(today, forKey: lastPruneKey)
        if removed > 0 { info("log", "清理 \(removed) 行超期日志（保留 \(days) 天）") }
        return removed
    }

    private static func dayKey(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// 行首是 `MM-dd HH:mm:ss.SSS`，没写年份，跨年时靠比较今天来倒推。
    private static func stampDate(_ line: Substring) -> Date? {
        guard let space = line.firstIndex(of: " ") else { return nil }
        let parts = line[line.startIndex..<space].split(separator: "-")
        guard parts.count == 2, let month = Int(parts[0]), let day = Int(parts[1]) else { return nil }

        let calendar = Calendar.current
        let now = Date()
        var comps = calendar.dateComponents([.year], from: now)
        comps.month = month
        comps.day = day
        comps.hour = 12
        comps.minute = 0
        comps.second = 0
        guard var date = calendar.date(from: comps) else { return nil }
        if date > calendar.startOfDay(for: now) {
            comps.year = (comps.year ?? 2025) - 1
            date = calendar.date(from: comps) ?? date
        }
        return date
    }

    static func clear() {
        lock.lock()
        lines.removeAll()
        lock.unlock()
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - 脱敏

    /// 只保留 host + path + 查询参数的键名，值一律丢掉。
    /// 排查时只关心"打了哪个接口"，不打 URL 里的 token / qrcode_key。
    static func safePath(_ raw: String) -> String {
        guard let url = URL(string: raw) else { return raw }
        var text = (url.host ?? "") + url.path
        if let query = url.query, !query.isEmpty {
            let keys = query.split(separator: "&").compactMap { part -> String? in
                guard let key = part.split(separator: "=").first else { return nil }
                return String(key)
            }
            if !keys.isEmpty { text += "?" + keys.joined(separator: "&") }
        }
        return text
    }

    /// 响应体里的凭证字段打码，保留结构和错误码，方便对账又不会泄漏。
    /// 不用正则：JSON 的转义和 Swift 字符串转义叠在一起太容易写错。
    static func redact(_ text: String) -> String {
        var out = text
        for key in ["SESSDATA", "bili_jct", "DedeUserID", "access_key", "refresh_token",
                    "pkey", "token", "cookie", "session_key", "device_id"] {
            out = redactValue(of: key, in: out)
        }
        return out
    }

    /// 把 `"KEY":"任意值"` 里的值换成 ***，键名和结构保留。
    private static func redactValue(of key: String, in text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while let found = rest.range(of: "\"" + key + "\"") {
            result += rest[rest.startIndex..<found.upperBound]
            rest = rest[found.upperBound...]
            // 跳过冒号与空白
            while let first = rest.first, first == ":" || first == " " { rest = rest.dropFirst() }
            if rest.first == "\"" {
                rest = rest.dropFirst()
                if let end = rest.firstIndex(of: "\"") {
                    result += ":\"***\""
                    rest = rest[rest.index(after: end)...]
                } else {
                    result += ":\"***"
                }
            }
        }
        result += rest
        return result
    }

    /// 账号 ID 只留前 2 后 2，中间打码。
    static func maskId(_ id: String) -> String {
        guard id.count > 4 else { return String(repeating: "*", count: max(id.count, 1)) }
        return id.prefix(2) + String(repeating: "*", count: id.count - 4) + id.suffix(2)
    }
}
