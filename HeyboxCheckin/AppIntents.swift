import AppIntents

/// 给「快捷指令」调用的一键执行。openAppWhenRun = false，
/// 所以快捷指令的个人自动化可以在不打开 App 界面的情况下跑完。
///
/// 跑的是「所有启用」的账号：小黑盒 + 已经移植的平台（哔哩哔哩、米游社、库街区），
/// 不是当前选中的那一个。停用的账号直接跳过，不消耗请求。
struct HeyboxCheckinIntent: AppIntent {

    static var title: LocalizedStringResource = "一键签到"
    static var description = IntentDescription("为所有启用的账号执行每日签到（覆盖 App 里已添加的全部平台）")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        // 快捷指令有时间上限，这里换成紧凑节奏，跑完再复位。
        CheckinPace.fast = true
        defer { CheckinPace.fast = false }
        let message = await QuickCheckin.runAllEnabled()
        return .result(value: message, dialog: "\(message)")
    }
}

/// 快捷指令动作里可以勾选的一个账号：小黑盒或已移植的平台账号。
/// 停用的账号也列出来（标「已停用」），选中后会被跳过并在结果里说明。
struct CheckinAccountEntity: AppEntity, Identifiable {

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "账号")
    static var defaultQuery = CheckinAccountQuery()

    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    static func all() -> [CheckinAccountEntity] {
        var list: [CheckinAccountEntity] = []
        for account in AccountStore.all() {
            list.append(CheckinAccountEntity(
                id: "heybox:\(account.id)",
                title: "小黑盒｜\(account.alias)\(account.enabled ? "" : "（已停用）")"
            ))
        }
        for account in PlatformAccountStore.all() where account.platform.available {
            list.append(CheckinAccountEntity(
                id: account.id,
                title: "\(account.platform.label)｜\(account.display)\(account.enabled ? "" : "（已停用）")"
            ))
        }
        return list
    }
}

struct CheckinAccountQuery: EntityQuery {

    func entities(for identifiers: [CheckinAccountEntity.ID]) async throws -> [CheckinAccountEntity] {
        CheckinAccountEntity.all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [CheckinAccountEntity] {
        CheckinAccountEntity.all()
    }
}

/// 「签到指定账号」：只跑勾中的账号。
/// 一个账号几十秒，整条快捷指令有执行时间上限；把账号拆成几个动作，
/// 每个动作只跑一两个，就不会整条被系统掐断。
struct CheckinSelectedAccountsIntent: AppIntent {

    static var title: LocalizedStringResource = "签到指定账号"
    static var description = IntentDescription("只跑你勾选的账号。账号多的时候，在快捷指令里放几个这样的动作，一个动作跑一两个，就不会整条超时")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "账号", description: "一次跑一个或多个；停用的账号会被跳过")
    var accounts: [CheckinAccountEntity]

    static var parameterSummary: some ParameterSummary {
        Summary("签到 \(\.$accounts)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let ids = accounts.map(\.id)
        guard !ids.isEmpty else {
            return .result(value: "没有选账号", dialog: "先在动作里选要签到的账号")
        }
        CheckinPace.fast = true
        defer { CheckinPace.fast = false }
        let message = await QuickCheckin.run(ids: ids)
        return .result(value: message, dialog: "\(message)")
    }
}

/// 供快捷指令的个人自动化调用：到点检查是否还有账号没签完，有就发提醒。
struct CheckMissedIntent: AppIntent {

    static var title: LocalizedStringResource = "检查未完成签到"
    static var description = IntentDescription("检查所有启用账号今天是否都完成了；有未完成就发一条提醒")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        CheckinPace.fast = true
        defer { CheckinPace.fast = false }
        let message = await MissedReminder.notifyIfNeeded()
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

        AppShortcut(
            intent: CheckinSelectedAccountsIntent(),
            phrases: [
                "用\(.applicationName)签到指定账号",
                "\(.applicationName)单个账号签到",
            ],
            shortTitle: "签到指定账号",
            systemImageName: "person.crop.circle.badge.checkmark"
        )

        AppShortcut(
            intent: CheckMissedIntent(),
            phrases: [
                "用\(.applicationName)检查未完成签到",
                "\(.applicationName)检查签到",
            ],
            shortTitle: "检查未完成签到",
            systemImageName: "bell.badge"
        )
    }
}
