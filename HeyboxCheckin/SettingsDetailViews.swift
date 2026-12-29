import SwiftUI
import UIKit
import UserNotifications

// MARK: - 帮助（二级页）

/// 设置 → 帮助：把设置页原来那几段长说明收进来，设置页本体只留一行现状。
/// 规则见 DESIGN.md：能跳转就不在主页堆解释，细节放二级页。
struct HelpDetailView: View {

    var body: some View {
        Form {
            scheduleSection
            reminderSection
            updateSection
            fileSection
        }
        .navigationTitle("帮助")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var scheduleSection: some View {
        Section {
            Text("到「快捷指令 → 自动化」新建一条个人自动化，时间选你想签到的点，动作选「一键签到」，跑的是所有启用账号。\n\n账号多、整条跑不完时，改用「签到指定账号」，一个动作跑一两个账号，避免整条超时。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("怎么定时签到")
        }
    }

    private var reminderSection: some View {
        Section {
            Text("到点提醒不需要快捷指令：App 每次打开都会把未来一个月的提醒提前预约好，到点由系统自己弹，App 不用在运行。今天全部签完会撤掉今天那条；没签完就按时响。\n\n打开过 App 会记住当天状态；跨过零点自动按新的一天算，默认是未签到。\n\n想额外要「还差几个账号」这种具体内容，可以在「快捷指令 → 自动化」里加一条每天固定时间运行「检查未完成签到」，它会在通知里列出未完成的账号。\n\n锁屏实时活动只在到了提醒时间之后才挂出来；还没到点就打开又退出，不会弹。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("到点未完成提醒")
        }
    }

    private var updateSection: some View {
        Section {
            Text("从 GitHub Releases 查最新版本。每次重新打开 App 都会自动查一次（从后台切回来不算）：有新版本会弹窗，三个选项——下载到本地 / 跳过此版本 / 稍后。选「跳过此版本」这一版以后不再弹；「稍后」下次重新打开 App 再提醒。点设置里的「检查更新」随时都能再查一遍。\n\n有新版本就下载到本机，再从分享面板交给 SideStore 安装，账号和记录都保留。如果这个版本的包之前已经下过，点「检查更新」会先问你要不要直接分享给 SideStore，不用再下一次。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("检查更新与安装")
        }
    }

    private var fileSection: some View {
        Section {
            Text("应用内下载的 IPA 都存在「已下载」里，也能在「文件」App 的「盒签」文件夹里找到。进去后左滑可删除或用其他 App 打开，右上角可以多选、全选、一键清空。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("下载的文件放哪")
        }
    }
}

// MARK: - 诊断（二级页）

/// 设置 → 诊断：签名自检、任务列表、调试（模拟通知 / 实时活动）、运行日志。
struct DiagnosticsDetailView: View {

    @State private var selfCheck: (passed: Int, total: Int, failures: [String])?
    @State private var checkingSelf = false

    @State private var debugText: String?
    @State private var loadingTasks = false

    @State private var showLog = false
    @State private var logText = ""

    @State private var retention = LogStore.retentionDays
    @State private var logLines = 0

    @State private var toast: String?
    /// 权限没开、通知发不出去这类失败用弹窗说清楚。
    @State private var errorText: String?

    var body: some View {
        Form {
            selfCheckSection
            taskSection
            debugSection
            logSection
        }
        .errorAlert($errorText)
        .navigationTitle("诊断")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { logLines = LogStore.lineCount }
        .overlay(alignment: .bottom) {
            if let toast {
                Text(toast)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.78))
                    .clipShape(Capsule())
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: $showLog) {
            ShareTextView(title: "运行日志", text: logText, fileURL: LogStore.fileURL)
        }
    }

    // MARK: 算法自检

    private var selfCheckSection: some View {
        Section {
            Button {
                runSelfCheck()
            } label: {
                HStack(spacing: 8) {
                    if checkingSelf { ProgressView().controlSize(.mini) }
                    Text(checkingSelf ? "运行中…" : "运行签名自检")
                }
            }
            .disabled(checkingSelf)

            if let selfCheck {
                VStack(alignment: .leading, spacing: 6) {
                    Text(selfCheck.passed == selfCheck.total
                         ? "签名算法正确：\(selfCheck.passed)/\(selfCheck.total)"
                         : "有偏差：\(selfCheck.passed)/\(selfCheck.total)")
                        .font(.subheadline.bold())
                        .foregroundStyle(selfCheck.passed == selfCheck.total ? .green : .red)
                    ForEach(selfCheck.failures.prefix(4), id: \.self) { line in
                        Text(line).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("算法自检")
        } footer: {
            Text("用内置向量核对签名算法，24 组全部通过才说明请求签名没跑偏。")
        }
    }

    // MARK: 任务列表

    private var taskSection: some View {
        Section {
            Button {
                Task { await loadTaskList() }
            } label: {
                HStack(spacing: 8) {
                    if loadingTasks { ProgressView().controlSize(.mini) }
                    Text("读取第一个账号的任务列表")
                }
            }
            .disabled(loadingTasks)

            if let debugText {
                Text(debugText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
        } header: {
            Text("任务列表（调试）")
        } footer: {
            Text("显示服务端返回的 task_id 和 state。分享任务靠这两个字段判断是否完成，对不上时看这里。")
        }
    }

    // MARK: 调试

    private var debugSection: some View {
        Section {
            Button {
                sendTestNotification()
            } label: {
                Label("发一条模拟通知", systemImage: "bell.badge")
            }

            Button {
                Task {
                    await MissedActivityController.show(
                        remaining: 2,
                        total: 4,
                        items: ["小黑盒｜测试账号：还差 1 个", "哔哩哔哩｜测试账号：还差 1 个"],
                        force: true
                    )
                    flash(MissedActivityController.isSupported
                          ? "已拉起，退到桌面看灵动岛 / 锁屏"
                          : "这台手机 / 系统版本不支持实时活动")
                }
            } label: {
                Label("拉起实时活动", systemImage: "rectangle.on.rectangle")
            }

            Button(role: .destructive) {
                Task {
                    await MissedActivityController.end()
                    flash("已关闭实时活动")
                }
            } label: {
                Label("关闭实时活动", systemImage: "rectangle.slash")
            }

            Button {
                FirstLaunchView.reset()
                PermissionOnboardingView.reset()
                NotificationCenter.default.post(name: .replayOnboarding, object: nil)
            } label: {
                Label("重看首次开屏提示", systemImage: "arrow.counterclockwise")
            }
        } header: {
            Text("调试")
        } footer: {
            Text("模拟通知 5 秒后弹出，用来确认通知通道没被系统掐掉；实时活动按钮会无视「锁屏实时活动」开关，直接拉一条测试卡片。\n\n「重看首次开屏提示」会清掉已同意标记，立刻重播免责声明和权限引导；走完流程还会重新写回标记，不会每次启动都弹。")
        }
    }

    // MARK: 日志

    private var logSection: some View {
        Section {
            Button {
                logText = LogStore.capture()
                showLog = true
            } label: {
                Label("查看运行日志（可分享）", systemImage: "text.alignleft")
            }

            Button {
                let text = LogStore.capture()
                let body = text.isEmpty ? "（还没有日志，先用一次一键签到再抓取）" : text
                UIPasteboard.general.string = body
                flash("日志已复制")
            } label: {
                Label("复制日志", systemImage: "doc.on.clipboard")
            }

            Picker("日志保留时间", selection: $retention) {
                Text("1 天").tag(1)
                Text("7 天").tag(7)
                Text("15 天").tag(15)
                Text("30 天").tag(30)
                Text("永久").tag(0)
            }
            .pickerStyle(.menu)
            .onChange(of: retention) { value in
                LogStore.retentionDays = value
                logLines = LogStore.lineCount
                flash(value == 0 ? "已改为永久保留" : "只保留最近 \(value) 天")
            }

            Button(role: .destructive) {
                LogStore.clear()
                logLines = 0
                flash("日志已清空")
            } label: {
                Label("清空日志", systemImage: "trash")
            }
        } header: {
            Text("运行日志")
        } footer: {
            Text("当前 \(logLines) 行。日志只记接口路径、状态码和错误摘要，pkey、手机号、SESSDATA 这类凭证都打码了。超过保留时间的行会在每天第一次运行时自动删掉，选「永久」就不清理。")
        }
    }

    // MARK: 动作

    private func runSelfCheck() {
        guard !checkingSelf else { return }
        checkingSelf = true
        DispatchQueue.global().async {
            let result = SelfCheck.run()
            DispatchQueue.main.async {
                self.selfCheck = result
                self.checkingSelf = false
                LogStore.info("selfcheck", "签名自检 \(result.passed)/\(result.total)")
            }
        }
    }

    private func loadTaskList() async {
        guard let config = AccountStore.all().first?.config else {
            debugText = "还没有账号，请先在「账号」页登录"
            return
        }
        loadingTasks = true
        defer { loadingTasks = false }

        let client = HeyboxClient(config: config)
        do {
            let root = try await client.tasks()
            let snapshot = try TaskParser.snapshot(root, account: config.session.heyboxId)
            var lines: [String] = [
                "账号 \(config.session.heyboxId)，每日任务 \(snapshot.tasks.count) 个：",
            ]
            for task in snapshot.tasks {
                lines.append("· \(task.title)  id=\(task.id)  state=\(task.state)")
            }
            lines.append("")
            lines.append("四个任务映射：")
            for kind in TaskKind.allCases {
                let mapped = snapshot.stateOf(kind.taskId) ?? "列表里没有"
                lines.append("\(kind.title) → \(kind.taskId)：\(mapped)")
            }
            debugText = lines.joined(separator: "\n")
        } catch {
            debugText = "读取失败：\(error.localizedDescription)"
            LogStore.error("debug", "读取任务列表失败：\(error.localizedDescription)")
        }
    }

    /// 5 秒后的本地通知，用来验证通知权限和声音没被系统挡住。
    private func sendTestNotification() {
        Task {
            let granted = await MissedReminder.requestAuthorizationIfNeeded()
            guard granted else {
                errorText = "通知未授权。去「设置 → 关于 → 权限」里把通知打开，再回来测一次。"
                return
            }

            let content = UNMutableNotificationContent()
            content.title = "盒签 · 测试通知"
            content.body = "看到这条说明通知通道正常，到点提醒也能弹出来。"
            content.sound = .default

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
            let request = UNNotificationRequest(
                identifier: "test-notification-\(UUID().uuidString)",
                content: content,
                trigger: trigger
            )
            do {
                try await UNUserNotificationCenter.current().add(request)
                LogStore.info("debug", "测试通知已排队，5 秒后弹出")
                flash("5 秒后弹，先退回桌面看")
            } catch {
                LogStore.error("debug", "测试通知失败：\(error.localizedDescription)")
                errorText = "测试通知发送失败：\(error.localizedDescription)"
            }
        }
    }

    private func flash(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if toast == text { toast = nil }
        }
    }
}

// MARK: - 关于（二级页）

/// 设置 → 关于：权限状态、本项目、上游项目（原作）、参考项目、免责声明。
struct AboutDetailView: View {

    @Environment(\.openURL) private var openURL

    // 本项目
    private let myProfileURL = URL(string: "https://github.com/dzt4y8b8mm-rgb")!
    private let myRepoURL = URL(string: "https://github.com/dzt4y8b8mm-rgb/heybox-ios")!
    private let licenseURL = URL(string: "https://github.com/dzt4y8b8mm-rgb/heybox-ios/blob/main/LICENSE")!
    private let noticeURL = URL(string: "https://github.com/dzt4y8b8mm-rgb/heybox-ios/blob/main/NOTICE")!
    // 协作工作区：需求、审查意见和验收结论都留在这里
    private let collabURL = URL(string: "https://github.com/dzt4y8b8mm-rgb/heybox-ios/issues/1")!

    // 上游（原作）
    private let upstreamAuthorURL = URL(string: "https://github.com/huututu939")!
    private let upstreamRepoURL = URL(string: "https://github.com/huututu939/heybox-checkin")!

    // 参考项目
    private let dailyURL = URL(string: "https://github.com/Cansiny0320/heybox-daily")!
    private let coreURL = URL(string: "https://github.com/XiaHouSheng/heybox-core")!
    // 界面规则参考（只借鉴规则，没有复制代码）
    private let tasteSkillURL = URL(string: "https://github.com/Leonxlnx/taste-skill")!
    private let impeccableURL = URL(string: "https://github.com/pbakaus/impeccable")!
    // 夸克网盘：接口与签名口径来自上游的 quark 实现，算法源头是 magpie-kbot
    private let quarkRefURL = URL(string: "https://github.com/huututu939/heybox-checkin/blob/main/app/src/main/java/com/heybox/checkin/core/platform/quark/QuarkCrypto.kt")!
    private let quarkAlgorithmURL = URL(string: "https://github.com/nircikt/magpie-kbot")!
    // B 站 Gaia 设备档案的字段口径（上游注释指认，只核对字段名）
    private let biliApiDocURL = URL(string: "https://github.com/SocialSisterYi/bilibili-API-collect")!

    private var versionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(short)（\(build)）"
    }

    var body: some View {
        Form {
            PermissionsSection()

            Section {
                Button {
                    openURL(myProfileURL)
                } label: {
                    linkRow(icon: "person.crop.circle.fill", title: "维护者", value: "dzt4y8b8mm-rgb")
                }

                Button {
                    openURL(myRepoURL)
                } label: {
                    linkRow(icon: "chevron.left.forwardslash.chevron.right", title: "项目地址", value: "heybox-ios")
                }

                Button {
                    openURL(licenseURL)
                } label: {
                    linkRow(icon: "doc.text", title: "开源许可", value: "MIT")
                }

                Button {
                    openURL(noticeURL)
                } label: {
                    linkRow(icon: "doc.plaintext", title: "衍生声明", value: "NOTICE")
                }

                HStack {
                    Text("版本")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(versionText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("本项目")
            } footer: {
                Text("iOS 端由 dzt4y8b8mm-rgb 用 Swift + SwiftUI 编写（界面、小黑盒 / 哔哩哔哩 / 米游社三个驱动、快捷指令、实时活动、Widget），以 MIT 许可开源。每一版的改动都记在仓库的 CHANGELOG.md 里；上游协议与算法不是原创，见下一栏。")
            }

            Section {
                Button {
                    openURL(collabURL)
                } label: {
                    linkRow(icon: "person.2.fill", title: "需求整理与代码审查", value: "豆沙包（Muse）")
                }
            } header: {
                Text("协作")
            } footer: {
                Text("豆沙包负责把需求整理成可执行的清单、审查每一版提交、把意见和验收结论写回协作 Issue；README 的结构意见和 App 里的真机截图也是他整理转交的。产品决策与真机验收由维护者本人完成。分工与每一轮的结论都在 Issue #1 里。")
            }

            Section {
                Button {
                    openURL(upstreamAuthorURL)
                } label: {
                    linkRow(icon: "person.crop.circle", title: "原作者", value: "胡图图（huututu939）")
                }

                Button {
                    openURL(upstreamRepoURL)
                } label: {
                    linkRow(icon: "chevron.left.forwardslash.chevron.right", title: "原项目", value: "heybox-checkin")
                }

                HStack {
                    Text("原项目许可")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("MIT")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("上游项目（原作）")
            } footer: {
                Text("小黑盒的请求签名、双多项式 CRC32、设备指纹流程、任务顺序和 24 组黄金向量都移植自这个 Android 项目（Kotlin + Compose）。移植到哪个文件、改了什么都逐条写在 NOTICE 里。")
            }

            Section {
                Button {
                    openURL(dailyURL)
                } label: {
                    linkRow(icon: "book", title: "签到流程参考", value: "heybox-daily")
                }

                Button {
                    openURL(coreURL)
                } label: {
                    linkRow(icon: "book", title: "协议实现参考", value: "heybox-core")
                }

                Button {
                    openURL(tasteSkillURL)
                } label: {
                    linkRow(icon: "paintpalette", title: "界面规则参考", value: "taste-skill")
                }

                Button {
                    openURL(impeccableURL)
                } label: {
                    linkRow(icon: "square.on.circle", title: "界面反模式规则", value: "impeccable")
                }

                Button {
                    openURL(quarkRefURL)
                } label: {
                    linkRow(icon: "externaldrive", title: "夸克网盘实现参考", value: "heybox-checkin / quark")
                }

                Button {
                    openURL(quarkAlgorithmURL)
                } label: {
                    linkRow(icon: "key", title: "夸克签名算法来源", value: "magpie-kbot")
                }

                Button {
                    openURL(biliApiDocURL)
                } label: {
                    linkRow(icon: "book", title: "B 站接口字段参考", value: "bilibili-API-collect")
                }
            } header: {
                Text("参考项目")
            } footer: {
                Text("前两个是签到与协议实现（MIT 许可）。中间两个是界面规则：间距阶梯、字号下限、单一强调色、空态必须给下一步，以及「不要卡片套卡片」「不要大写的分组小标签」这类反模式清单；分别以 MIT 与 Apache-2.0 许可开源，只借鉴规则，没有复制代码。落到这个 App 的版本写在仓库根的 DESIGN.md。最后两个是夸克网盘的来源：实现路径照上游的 `core/platform/quark/`，`kps` / `sign` / `vcode` 的算法与密钥源头是 magpie-kbot（都是 MIT），Swift 实现由本项目自行编写，没有复制它们的代码。最后一个是 B 站设备档案的字段口径：字段名照上游 `BilibiliGaia.kt`，上游注释指认其说明来自这个文档仓库（未声明开源许可证，本项目只核对字段名，未复制代码或文档正文）。完整清单见仓库 NOTICE。")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("豆包 AI 生成")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("这个 App 的全部代码都是豆包（Doubao）AI 写的、也是它编译出包的：SwiftUI 界面、小黑盒签名算法与签到流程、哔哩哔哩驱动、快捷指令动作、实时活动与锁屏 / 灵动岛组件、日志系统，一行行都由 AI 生成。\n\n分工是这样的：需求由 dzt4y8b8mm-rgb 提，豆包负责写代码、改 bug、跑云端编译出未签名 IPA；真机安装、签到实测、反馈问题由 dzt4y8b8mm-rgb 做，再把现象贴回来继续改。\n\n协议与算法不是原创，移植自 huututu939/heybox-checkin 等上游项目，具体范围见上方「上游项目」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            } footer: {
                Text("代码非人工手写，使用前请自行评估。")
            }

            Section("免责声明") {
                Text("盒签是非官方工具，与所接入平台的运营方均无任何关联，也未获得任何授权。\n\n签到与分享由程序模拟官方客户端的请求完成，可能不符合平台的用户协议。账号被限制、封禁或数据异常的风险由使用者自行承担。\n\n本项目仅限个人学习与自用，不得用于代签、售卖等盈利行为，请勿传播或分发。因使用本工具产生的任何后果，与作者及本 App 的开发者无关。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func linkRow(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(.orange)
                .frame(width: 22)
            Text(title)
                .foregroundStyle(.primary)
            Spacer()
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Image(systemName: "arrow.up.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
    }
}
