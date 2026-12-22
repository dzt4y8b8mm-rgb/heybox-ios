import Foundation
import UIKit

/// 诊断信息汇总：「设置 → 遇到问题」里的三个动作都从这里出内容。
/// 账号 ID 一律脱敏，凭据（pkey / deviceId / tokenId）一个字都不写。
enum Diagnostics {

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    // MARK: - 环境

    static func environmentText() -> String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let platform = info?["DTPlatformVersion"] as? String ?? "未知"
        let sdk = info?["DTSDKName"] as? String ?? "未知"
        let os = UIDevice.current.systemVersion
        let model = UIDevice.current.model
        let lang = Locale.preferredLanguages.first ?? "?"
        let screen = UIScreen.main.bounds.size
        let scale = UIScreen.main.scale

        return """
        App：盒签 \(short)（build \(build)）
        编译 SDK：\(sdk)（平台 \(platform)）
        系统：\(model) iOS \(os)
        屏幕：\(Int(screen.width))×\(Int(screen.height)) @\(Int(scale))x
        语言：\(lang)
        """
    }

    /// 账号概况：数量、是否启用、在线状态，不写任何凭据。
    static func accountsText() -> String {
        let list = AccountStore.all()
        guard !list.isEmpty else { return "还没有账号" }

        let activeId = AccountStore.active()?.id
        var lines = ["共 \(list.count) 个账号，启用 \(list.filter { $0.enabled }.count) 个"]
        for (index, account) in list.enumerated() {
            let id = LogStore.maskId(account.id)
            let active = account.id == activeId ? " [当前]" : ""
            let enabled = account.enabled ? "启用" : "停用"
            lines.append("\(index + 1). \(id) \(enabled)\(active)")
        }
        return lines.joined(separator: "\n")
    }

    /// 今天 + 最近 7 天的记录摘要。
    static func recordsText(limit: Int = 7) -> String {
        let all = RecordStore.all()
        guard !all.isEmpty else { return "还没有签到记录" }

        let today = RecordStore.todayKey()
        var lines: [String] = []
        for record in all.prefix(limit) {
            let marks = TaskKind.allCases
                .map { "\($0.title)\(record.done($0) ? "✓" : "✗")" }
                .joined(separator: " ")
            let day = record.day == today ? "\(record.day)（今天）" : record.day
            lines.append("\(day) \(LogStore.maskId(record.account))：\(marks)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 输出

    /// 完整诊断包正文：环境 + 账号 + 记录 + 日志。
    static func fullText() -> String {
        """
        盒签诊断包
        生成时间：\(UserFacingTime.nowText())

        ── 环境 ──
        \(environmentText())

        ── 账号 ──
        \(accountsText())

        ── 记录（最近 7 条）──
        \(recordsText())

        ── 运行日志（最近 600 行）──
        \(LogStore.capture())

        ── 说明 ──
        本文件不含密码、pkey、手机号，账号 ID 已打码。
        """
    }

    /// 复制用的简短摘要：环境 + 账号 + 今天的状态，方便直接贴给对方。
    static func summaryText() -> String {
        """
        盒签诊断摘要 · \(UserFacingTime.nowText())
        \(environmentText())

        ── 账号 ──
        \(accountsText())

        ── 记录（最近 7 条）──
        \(recordsText())
        """
    }

    /// 把诊断包写到临时目录，返回文件地址，交给系统分享面板。
    static func writePackageFile() -> URL {
        let name = "盒签诊断-\(stamp.string(from: Date())).txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? fullText().write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

/// 页面和日志里统一用的时间文案。
enum UserFacingTime {
    static func nowText() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = TimeZone(identifier: "Asia/Shanghai")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }
}
