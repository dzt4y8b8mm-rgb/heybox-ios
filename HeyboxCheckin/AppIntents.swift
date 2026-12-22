import AppIntents

/// 给「快捷指令」调用的一键签到。openAppWhenRun = false，
/// 所以快捷指令的个人自动化可以在不打开 App 界面的情况下跑完签到。
struct HeyboxCheckinIntent: AppIntent {

    static var title: LocalizedStringResource = "小黑盒签到"
    static var description = IntentDescription("为小黑盒执行一次每日签到")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let outcome = await CheckinService.run()
        if let config = SessionStore.load() {
            RecordStore.merge(outcome: outcome, account: config.session.heyboxId)
        }
        return .result(value: outcome.message, dialog: "\(outcome.message)")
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
