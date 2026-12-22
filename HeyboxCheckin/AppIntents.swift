import AppIntents

/// 给「快捷指令」调用的一键执行。openAppWhenRun = false，
/// 所以快捷指令的个人自动化可以在不打开 App 界面的情况下跑完。
///
/// 跑的是「所有启用」的账号：小黑盒 + 已经移植的平台（目前是哔哩哔哩），
/// 不是当前选中的那一个。停用的账号直接跳过，不消耗请求。
struct HeyboxCheckinIntent: AppIntent {

    static var title: LocalizedStringResource = "一键签到"
    static var description = IntentDescription("为所有启用的账号（小黑盒、哔哩哔哩等）执行每日任务")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let message = await QuickCheckin.runAllEnabled()
        return .result(value: message, dialog: "\(message)")
    }
}

struct HeyboxCheckinShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: HeyboxCheckinIntent(),
            phrases: [
                "用\(.applicationName)一键签到",
                "\(.applicationName)签到所有账号",
                "\(.applicationName)小黑盒签到",
            ],
            shortTitle: "一键签到",
            systemImageName: "checkmark.seal.fill"
        )
    }
}
