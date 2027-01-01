import Foundation

/// 本机运行日志：内存里留最近若干行，同时往 Application Support 里追加一份文本文件。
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

    /// Library/Application Support/盒签/logs/app.log
    /// 不放 Documents：日志单独放 Application Support，不随文档共享或备份暴露。
    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("盒签/logs/app.log")
    }

    /// 旧版本写在 Documents 下的日志。升级后第一次读写时清掉，避免旧凭据残留。
    private static var legacyFileURL: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("盒签/logs/app.log")
    }

    private static func discardLegacyLog() {
        let fm = FileManager.default
        let legacy = legacyFileURL
        guard fm.fileExists(atPath: legacy.path) else { return }
        try? fm.removeItem(at: legacy)
    }

    // MARK: - 写入

    static func info(_ tag: String, _ message: String) { append("I", tag, message) }
    static func warn(_ tag: String, _ message: String) { append("W", tag, message) }
    static func error(_ tag: String, _ message: String) { append("E", tag, message) }

    private static func append(_ level: String, _ tag: String, _ message: String) {
        // 所有日志统一过一遍 redact：调用方不管拼了什么（响应片段、URL 参数、报错文案），
        // 落内存和落盘前都先把敏感键的值打成 ***。
        let oneLine = sanitize(message).prefix(800)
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
        discardLegacyLog()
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
        discardLegacyLog()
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

    private static let pruneDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func dayKey(_ date: Date) -> String {
        pruneDayFormatter.string(from: date)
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
        discardLegacyLog()
    }

    /// 每条日志落盘前的统一清洗：先脱敏，再把换行压成一行。
    static func sanitize(_ message: String) -> String {
        redact(message).replacingOccurrences(of: "\n", with: " ⏎ ")
    }

    // MARK: - 脱敏

    /// 只保留 host + path + 查询参数的键名，值一律丢掉。
    /// 排查时只关心"打了哪个接口"，不打 URL 里的 token / qrcode_key。
    static func safePath(_ raw: String) -> String {
        // 解析不了就只报长度：原文可能就是一条带 token 的坏 URL，绝不能落进日志。
        guard let url = URL(string: raw) else { return "<无法解析的路径，\(raw.count) 字符>" }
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

    /// 键名里只要带下面任何一个片段，值一律换成 ***。
    ///
    /// 以前的实现是拿 10 个固定键名精确匹配（SESSDATA、pkey、token…），
    /// 结果 `refreshToken`（驼峰）、`heybox_token`、`ltoken_v2`、`sessionid`
    /// 这类变体一个都拦不住——等于把凭据原样写进日志。现在改成按键名片段判断，
    /// 可能多打掉几个无害字段，但漏一个就是真泄漏。
    /// 精确键名：太短或太通用的词只能整名匹配，否则 `error_code`、`status_code`
    /// 这类排查必需的字段会被误打码。这份表对齐上游 AppLog 的敏感键清单。
    private static let sensitiveKeys: Set<String> = [
        "sessdata", "bili_jct", "dedeuserid", "access_key", "refresh_token",
        "pkey", "x_pkey", "heybox_id", "x_heybox_id", "x_xhh_tokenid",
        "hkey", "nonce", "_time", "_rnd", "imei", "device_id", "phone_num", "code",
        "login_ticket", "ticket", "stoken", "sess", "smzdm_id", "user_smzdm_id",
        "sessionkey", "accesstoken", "refreshtoken", "redirecturl", "uuid", "encryuuid",
        "lt", "paramid", "reqid", "session_key", "token", "cookie",
        "mid", "uid", "open_uid", "stuid", "ltuid", "account_id",
        "phone", "mobile",
        // WorkBuddy 国际版账号接口会带邮箱；邮箱属于个人信息，不落明文。
        "email", "e-mail", "mail", "邮箱",
        "bduss", "music_u", "musickey", "unikey", "cookie_token", "cookie_token_v2",
        "cred_token", "oauth_token", "device_token",
        // B 站扫码成功响应的 data.url 查询串里带着 SESSDATA / bili_jct，整段不能留。
        "url", "redirect_url", "redirecturl", "jump_url", "jumpurl", "callback_url",
    ]

    /// 字符串值里嵌了带查询串的 URL（如 `https://.../success?SESSDATA=...&bili_jct=...`）：
    /// 不管键名是什么，查询参数的值一律打成 ***，只留参数名。
    static func scrubURLQueryValues(_ value: String) -> String {
        guard value.contains("://"), let mark = value.firstIndex(of: "?") else { return value }
        let head = value[value.startIndex...mark]
        let afterMark = value.index(after: mark)
        let rest = value[afterMark...]
        var query = rest[...]
        var fragment = ""
        if let hash = rest.firstIndex(of: "#") {
            query = rest[..<hash]
            fragment = String(rest[hash...])
        }
        let pairs = query.split(separator: "&", omittingEmptySubsequences: false).map { part -> String in
            guard let eq = part.firstIndex(of: "=") else { return String(part) }
            return String(part[..<eq]) + "=***"
        }
        return String(head) + pairs.joined(separator: "&") + fragment
    }

    /// 片段匹配：键名里带这些词就打码，兜住驼峰、下划线和带版本号的变体
    /// （`refreshToken`、`ltoken_v2`、`MUSIC_U` 这类上游精确表容易漏的写法）。
    private static let sensitiveFragments = [
        "token", "cookie", "session", "secret", "auth", "pass", "ticket",
        "sign", "sess", "cred", "pkey", "jct", "key", "device", "uid",
        "mail", "邮箱",
    ]

    /// 响应体里的凭证字段打码，保留结构和错误码，方便对账又不会泄漏。
    /// 不用正则：JSON 的转义和 Swift 字符串转义叠在一起太容易写错。
    static func redact(_ text: String) -> String {
        var result = ""
        var rest = Substring(redactBareAssignments(text))

        while let quote = rest.firstIndex(of: "\"") {
            result += rest[rest.startIndex..<quote]
            let afterQuote = rest.index(after: quote)
            guard let keyEnd = rest[afterQuote...].firstIndex(of: "\"") else {
                // 引号没闭合：剩下的原样带走，不再猜结构。
                result += rest[quote...]
                return result
            }
            let key = rest[afterQuote..<keyEnd]
            result += "\"" + String(key) + "\""

            // 键名后面必须是冒号，才算一个键值对；否则只是普通字符串。
            var cursor = rest.index(after: keyEnd)
            while cursor < rest.endIndex, rest[cursor] == " " { cursor = rest.index(after: cursor) }
            guard cursor < rest.endIndex, rest[cursor] == ":" else {
                rest = rest[rest.index(after: keyEnd)...]
                continue
            }
            let colon = cursor
            cursor = rest.index(after: cursor)
            while cursor < rest.endIndex, rest[cursor] == " " { cursor = rest.index(after: cursor) }

            // 值不是字符串（数字、对象、数组、布尔）就原样往下走——
            // 但冒号要先补回去，否则 `"a":0` 会被压成 `"a"0`，JSON 就废了。
            guard cursor < rest.endIndex, rest[cursor] == "\"" else {
                result += rest[colon..<cursor]
                rest = rest[cursor...]
                continue
            }

            let valueStart = rest.index(after: cursor)
            guard let valueEnd = rest[valueStart...].firstIndex(of: "\"") else {
                // 值没闭合（响应被截断）：宁可截掉后面，也不能把值原样留下。
                result += isSensitive(key) ? ":\"***\"" : ":\(rest[valueStart...])"
                return result
            }

            if isSensitive(key) {
                result += ":\"***\""
            } else {
                // colon..<valueStart 含冒号、空白和值的起始引号；值本身先洗掉 URL 查询参数。
                let rawValue = String(rest[valueStart..<valueEnd])
                result += String(rest[colon..<valueStart]) + scrubURLQueryValues(rawValue) + "\""
            }
            rest = rest[rest.index(after: valueEnd)...]
        }

        result += rest
        return result
    }

    /// 处理 `cookie: "xxx"`、`pkey = "xxx"` 这种键名不带引号的形态——
    /// 原始响应被拼进日志、或者调用方自己拼字符串时很常见，只扫 JSON 会整段漏掉。
    private static func redactBareAssignments(_ text: String) -> String {
        var chars = Array(text)
        var i = chars.count - 1
        while i > 0 {
            guard chars[i] == ":" else { i -= 1; continue }

            var start = i
            while start > 0, isBareKeyCharacter(chars[start - 1]) { start -= 1 }
            let key = String(chars[start..<i])
            guard !key.isEmpty, isSensitive(Substring(key)) else { i -= 1; continue }

            var open = i + 1
            while open < chars.count, chars[open] == " " { open += 1 }
            guard open < chars.count, chars[open] == "\"" else { i -= 1; continue }

            var close = open + 1
            while close < chars.count, chars[close] != "\"" { close += 1 }
            guard close < chars.count else { i -= 1; continue }

            chars.replaceSubrange(open...close, with: "***")
            i = start - 1
        }
        return String(chars)
    }

    private static func isBareKeyCharacter(_ c: Character) -> Bool {
        c.isLetter || c.isNumber || c == "_" || c == "-" || c == "."
    }

    private static func isSensitive(_ key: Substring) -> Bool {
        let lower = key.lowercased()
        if sensitiveKeys.contains(lower) { return true }
        return sensitiveFragments.contains { lower.contains($0) }
    }

    /// 账号 ID 只留前 2 后 2，中间打码。
    static func maskId(_ id: String) -> String {
        guard id.count > 4 else { return String(repeating: "*", count: max(id.count, 1)) }
        return id.prefix(2) + String(repeating: "*", count: id.count - 4) + id.suffix(2)
    }
}
