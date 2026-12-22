import AppIntents

/// 给「快捷指令」调用的一键执行。openAppWhenRun = false，
/// 所以快捷指令的个人自动化可以在不打开 App 界面的情况下跑完。
/// 有多账号时按添加顺序跑一遍全部「启用」的账号，记录也逐个落库；
/// 停用的账号直接跳过，不消耗请求。
struct HeyboxCheckinIntent: AppIntent {

    static var title: LocalizedStringResource = "小黑盒签到"
    static var description = IntentDescription("为小黑盒执行每日任务；只跑「账号」页里启用的账号")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let message = await CheckinService.runAll()
        return .result(value: message, dialog: "\(message)")
    }
}

struct HeyboxCheckinShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: HeyboxCheckinIntent(),
            phrases: [
                "用\(.applicationName)签到小黑盒",
                "\(.applicationName)小黑盒签到",
            ],
            shortTitle: "小黑盒签到",
            systemImageName: "checkmark.seal.fill"
        )
    }
}
