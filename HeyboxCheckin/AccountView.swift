import SwiftUI

/// 「账号」页：多账号列表、在线状态（绿点正常 / 灰点掉线）、切换、改名、删除、新增。
struct AccountView: View {

    @EnvironmentObject private var state: AppState

    @State private var accounts: [StoredAccount] = []
    @State private var platformAccounts: [PlatformAccount] = []
    @State private var showAdd = false
    @State private var pendingAdded: String?
    @State private var addedName: String?
    @State private var renameTarget: RenameTarget?
    @State private var renameText = ""
    @State private var deleteTarget: StoredAccount?
    @State private var checking = false

    var body: some View {
        NavigationStack {
            List {
                if accounts.isEmpty && platformAccounts.isEmpty {
                    emptyState
                } else {
                    Section {
                        ForEach(accounts) { account in
                            row(account)
                        }
                    } header: {
                        PlatformSectionTitle(platform: .heybox, detail: heyboxDetail)
                    } footer: {
                        Text("点一行进账号详情；左滑可以改名、停用、移除。停用的账号不参与一键执行和快捷指令自动化，本地登录态仍然保留。")
                    }

                }

                ForEach(otherPlatforms, id: \.self) { kind in
                    Section {
                        ForEach(platformAccounts.filter { $0.platform == kind }) { account in
                            NavigationLink {
                                PlatformDetailView(accountId: account.id, editable: true)
                            } label: {
                                platformRow(account)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    PlatformAccountStore.remove(account.id)
                                    PlatformTaskPrefs.remove(account.id)
                                    reload()
                                    state.accountVersion += 1
                                } label: {
                                    Label("移除", systemImage: "trash")
                                }
                                Button {
                                    renameTarget = .platform(account)
                                    renameText = account.displayName
                                } label: {
                                    Label("改名", systemImage: "pencil")
                                }
                                .tint(.orange)
                                Button {
                                    PlatformAccountStore.setEnabled(account.id, !account.enabled)
                                    reload()
                                } label: {
                                    Label(account.enabled ? "停用" : "启用",
                                          systemImage: account.enabled ? "pause.circle" : "play.circle")
                                }
                                .tint(account.enabled ? .gray : .green)
                            }
                        }
                    } header: {
                        PlatformSectionTitle(platform: kind, detail: platformDetail(kind))
                    } footer: {
                        if kind == otherPlatforms.first {
                            Text("这些账号走各自平台的官方接口签到，与小黑盒互不影响。点一行进账号详情。绿点＝登录正常，灰点＝登录失效或未检测。左滑可以改名、停用或移除。")
                        }
                    }
                }
            }
            .navigationTitle("账号")
            .toolbar {
                // 刷新 + 加号放一组，系统会把相邻的工具栏按钮收进同一个胶囊里。
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await checkAll(force: true) }
                    } label: {
                        if checking {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .semibold))
                        }
                    }
                    .disabled(checking)
                    .accessibilityLabel("重新检测登录状态")

                    Button {
                        showAdd = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .accessibilityLabel("添加账号")
                }
            }
            .onAppear {
                reload()
                Task { await checkAll(force: false) }
            }
            .onChange(of: state.accountVersion) { _ in reload() }
            .onChange(of: state.recordVersion) { _ in reload() }
            .sheet(isPresented: $showAdd, onDismiss: {
                // 一定要等添加页真正关掉再弹，不然两层 sheet 抢着关会吞掉弹窗
                if let name = pendingAdded {
                    pendingAdded = nil
                    addedName = name
                }
            }) {
                AddAccountView { name in
                    reload()
                    pendingAdded = name
                }
            }
            .alert("备注名", isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField("例如：小号", text: $renameText)
                Button("保存") {
                    if let target = renameTarget {
                        switch target {
                        case .heybox(let account):
                            AccountStore.rename(account.id, alias: renameText)
                        case .platform(let account):
                            PlatformAccountStore.rename(account.id, renameText)
                        }
                        reload()
                        state.accountVersion += 1
                    }
                    renameTarget = nil
                }
                Button("取消", role: .cancel) { renameTarget = nil }
            } message: {
                Text("只改本机显示名，不影响账号本身，留空会恢复默认名。")
            }
            .alert("移除账号？", isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            )) {
                Button("移除", role: .destructive) {
                    if let target = deleteTarget {
                        AccountStore.remove(target.id)
                        state.accountStatus.removeValue(forKey: target.id)
                        deleteTarget = nil
                        reload()
                        state.accountVersion += 1
                        state.recordVersion += 1
                    }
                }
                Button("取消", role: .cancel) { deleteTarget = nil }
            } message: {
                Text("只删除本机保存的登录态，不影响小黑盒账号。已产生的记录会保留。")
            }
            .alert("添加成功", isPresented: Binding(
                get: { addedName != nil },
                set: { if !$0 { addedName = nil } }
            )) {
                Button("好") { addedName = nil }
            } message: {
                Text("\(addedName ?? "") 已加入账号列表，默认启用，可以直接去「今天」执行签到。")
            }
        }
    }

    /// 有账号的其它平台，首页和账号页都按这个顺序分组。
    private var otherPlatforms: [PlatformKind] {
        PlatformKind.allCases.filter { kind in
            kind != .heybox && platformAccounts.contains { $0.platform == kind }
        }
    }

    private func reload() {
        accounts = AccountStore.all()
        platformAccounts = PlatformAccountStore.all()
    }

    /// 非小黑盒平台账号的行：状态点 + 平台徽标 + 名字 + 平台标签 + 登录状态。
    private func platformRow(_ account: PlatformAccount) -> some View {
        let status = state.platformStatus[account.id] ?? .unknown

        return HStack(spacing: 12) {
            statusDot(status)

            PlatformBadge(platform: account.platform, size: 30)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(account.display)
                        .font(.subheadline.weight(.medium))
                    if !account.enabled {
                        Text("已停用")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.gray.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                HStack(spacing: 6) {
                    Text(account.platform.label)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(account.platform.tint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(account.platform.tint.opacity(0.14))
                        .clipShape(Capsule())
                    Text(account.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("·").font(.caption).foregroundStyle(.secondary)
                    Text(status.label)
                        .font(.caption)
                        .foregroundStyle(status.isOnline ? .green : .secondary)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
    }

    /// 停用只是让它不参与自动签到，登录态和记录都保留。
    private func toggleEnabled(_ account: StoredAccount) {
        AccountStore.setEnabled(account.id, !account.enabled)
        reload()
        state.accountVersion += 1
        state.message = account.enabled
            ? "\(account.displayName) 已停止参与签到任务"
            : "\(account.displayName) 已设为参与签到任务"
        state.isError = false
    }

    /// 串行检测，避免几个账号同时打接口被限流。
    /// 直接读存储而不是读 @State，避免页面首次出现时拿到空列表。
    private func checkAll(force: Bool) async {
        let list = AccountStore.all()
        let others = PlatformAccountStore.all()
        guard !list.isEmpty || !others.isEmpty else { return }
        checking = true
        defer { checking = false }

        for account in list {
            if !force, state.accountStatus[account.id]?.isOnline == true { continue }
            state.accountStatus[account.id] = .checking
            let status = await AccountProbe.check(account.config)
            state.accountStatus[account.id] = status
        }

        // 其它平台也要检测：登录失效的给灰点，别等签到当天才发现。
        for account in others {
            if !force, state.platformStatus[account.id]?.isOnline == true { continue }
            state.platformStatus[account.id] = .checking
            state.platformStatus[account.id] = await PlatformCheckinService.status(account)
        }
    }

    /// 只有真被停用的账号才值得说一句；全都参与时不写字，因为「2 个 · 参与签到 2 个」等于把账号数说了两遍。
    private var heyboxDetail: String? {
        pausedDetail(accounts.filter { !$0.enabled }.count)
    }

    /// 其他平台同一个口径：平时只显示平台名，有停用的才补「N 个已停用」。
    private func platformDetail(_ kind: PlatformKind) -> String? {
        pausedDetail(platformAccounts.filter { $0.platform == kind && !$0.enabled }.count)
    }

    private func pausedDetail(_ paused: Int) -> String? {
        paused > 0 ? "\(paused) 个已停用" : nil
    }

    private var emptyState: some View {
        EmptyStateCard(
            icon: "person.crop.circle.badge.plus",
            title: "还没有账号",
            message: "小黑盒、库街区用手机号验证码；哔哩哔哩、米游社用扫码。米游社要跑游戏签到的，再网页登录一次。",
            actionTitle: "添加账号"
        ) {
            showAdd = true
        }
        .listRowBackground(Color.clear)
    }

    private func row(_ account: StoredAccount) -> some View {
        let status = state.accountStatus[account.id] ?? .unknown

        return NavigationLink {
            AccountDetailView(accountId: account.id, editable: true)
        } label: {
            HStack(spacing: 12) {
                statusDot(status)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(account.displayName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                        if !account.enabled {
                            Text("已停用")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.gray.opacity(0.15))
                                .clipShape(Capsule())
                        }
                    }
                    HStack(spacing: 6) {
                        Text("小黑盒")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.14))
                            .clipShape(Capsule())
                        Text(account.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("·").font(.caption).foregroundStyle(.secondary)
                        Text(status.label)
                            .font(.caption)
                            .foregroundStyle(status.isOnline ? .green : .secondary)
                    }
                }

                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                deleteTarget = account
            } label: {
                Label("移除", systemImage: "trash")
            }
            Button {
                renameTarget = .heybox(account)
                renameText = account.alias
            } label: {
                Label("改名", systemImage: "pencil")
            }
            .tint(.orange)
            Button {
                toggleEnabled(account)
            } label: {
                Label(account.enabled ? "停用" : "启用",
                      systemImage: account.enabled ? "pause.circle" : "play.circle")
            }
            .tint(account.enabled ? .gray : .green)
        }
    }

    /// 绿点＝在线，灰点＝掉线或还没确认。
    private func statusDot(_ status: AccountStatus) -> some View {
        ZStack {
            Circle()
                .fill(dotColor(status).opacity(0.16))
                .frame(width: 34, height: 34)
            if status == .checking {
                ProgressView().controlSize(.mini)
            } else {
                Circle()
                    .fill(dotColor(status))
                    .frame(width: 10, height: 10)
            }
        }
    }

    private func dotColor(_ status: AccountStatus) -> Color {
        status.isOnline ? .green : .gray
    }
}

/// 改名目标：小黑盒账号和各平台账号共用同一个备注弹窗。
enum RenameTarget {
    case heybox(StoredAccount)
    case platform(PlatformAccount)
}

/// 添加账号：先选平台，再走对应平台的登录方式。
/// 小黑盒是手机号验证码，哔哩哔哩 / 米游社是扫码；以后接平台的往 picker 里加一行。
struct AddAccountView: View {

    /// 添加成功的账号显示名。父视图据此在关闭后弹「添加成功」。
    let onAdded: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var login = LoginFlow()

    /// 扫码页要跑哪个平台。跟着「这一次点了哪个按钮」走，不能用共享的开关，
    /// 否则先扫过米游社再回来扫哔哩哔哩，标题和提示会停在米游社上。
    private struct QRFlow: Identifiable {
        let platform: PlatformKind
        var id: String { platform.label }
    }

    @State private var platform: PlatformKind = .heybox
    @State private var qrFlow: QRFlow?
    @State private var showWebLogin = false
    @State private var phone = ""
    @State private var code = ""
    /// 库街区走自己的短信通道，和上面小黑盒的两个输入框互不串值。
    @State private var kuroPhone = ""
    @State private var kuroCode = ""
    /// 库街区的风控提示用弹窗说，别再塞进下面那行红字里。
    @State private var kuroCaptcha = false
    @State private var busy = false
    @State private var message: String?
    @State private var isError = false
    /// 验证码登录后发现这个号早就加过：弹窗说清，关掉留在「添加账号」页。
    @State private var duplicateId: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    platformPicker

                    if platform == .heybox {
                        heyboxPanel
                    } else if platform == .bilibili {
                        bilibiliPanel
                    } else if platform == .mihoyo {
                        mihoyoPanel
                    } else if platform == .kuro {
                        kuroPanel
                    }

                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(isError ? Color.red : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("添加账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .alert("这个账号已经添加过了", isPresented: Binding(
            get: { duplicateId != nil },
            set: { if !$0 { duplicateId = nil } }
        )) {
            Button("好") { duplicateId = nil }
        } message: {
            Text("ID \(duplicateId ?? "") 已经在账号列表里，不会重复添加。要加别的号，换一个手机号再来。")
        }
        .sheet(item: $qrFlow) { flow in
                QRLoginSheet(platform: flow.platform) {
                    // QRLoginSheet 内部已经把账号写进存储，取最新那条拿显示名
                    let latest = PlatformAccountStore.all()
                        .filter { $0.platform == flow.platform }
                        .max { $0.addedAt < $1.addedAt }
                    finish(latest?.display ?? "\(flow.platform.label) 账号", delay: 1.2)
                }
            }
            .sheet(isPresented: $showWebLogin) {
                WebLoginSheet(
                    platform: .mihoyo,
                    startURL: URL(string: "https://user.mihoyo.com/#/login/captcha")!,
                    requiredCookieKeys: ["ltoken_v2", "ltoken"],
                    accountIdKeys: ["ltuid_v2", "ltuid", "account_id_v2", "account_id", "stuid"],
                    cookieDomains: ["mihoyo.com", "miyoushe.com"]
                ) { cookies, accountId in
                    addMihoyo(cookies: cookies, accountId: accountId)
                }
            }
        }
    }

    // MARK: - 平台选择

    private var platformPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("选择平台")
                .font(.footnote)
                .foregroundStyle(.secondary)

            VStack(spacing: 0) {
                pickerRow(.heybox)
                Divider().padding(.leading, 44)
                pickerRow(.bilibili)
                Divider().padding(.leading, 44)
                pickerRow(.mihoyo)
                Divider().padding(.leading, 44)
                pickerRow(.kuro)
            }
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pickerRow(_ kind: PlatformKind) -> some View {
        Button {
            guard kind.available else {
                message = "\(kind.label) 还在移植中，现在支持小黑盒、哔哩哔哩、米游社、库街区。"
                isError = true
                return
            }
            platform = kind
            message = nil
        } label: {
            HStack(spacing: 10) {
                PlatformBadge(platform: kind, size: 26)
                Text(kind.label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(kind.available ? .primary : .secondary)
                Spacer()
                if !kind.available {
                    Text("即将支持")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if platform == kind {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 小黑盒

    private var heyboxPanel: some View {
        VStack(spacing: 14) {
            Text("输入手机号收验证码即可登录；登录后会自动加入账号列表并默认参与签到。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            TextField("手机号", text: $phone)
                .keyboardType(.numberPad)
                .textContentType(.telephoneNumber)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            SecondaryButton("获取验证码", enabled: !busy) {
                Task { await requestCode() }
            }

            TextField("短信验证码", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            PrimaryButton("登录并添加", enabled: !busy) {
                Task { await verify() }
            }
        }
    }

    // MARK: - 哔哩哔哩

    private var bilibiliPanel: some View {
        VStack(spacing: 14) {
            Text("用手机上的哔哩哔哩 App 扫二维码即可登录，不需要输入密码，也不用在同一台设备上登录。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            PrimaryButton("扫码登录") {
                qrFlow = QRFlow(platform: .bilibili)
            }

            Text("登录后默认执行：观看视频、漫画签到、大会员权益（有大会员才领）。分享视频会发公开动态，默认关闭，可在账号详情里打开。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 米游社

    private var mihoyoPanel: some View {
        VStack(spacing: 14) {
            Text("两种登录方式：\n· 扫码：用米游社 App 扫，能跑社区打卡；游戏签到还需要 ltoken。\n· 网页登录：在下面的页面登录一次，拿全凭据，游戏签到才能跑。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            SecondaryButton("扫码登录") {
                qrFlow = QRFlow(platform: .mihoyo)
            }

            PrimaryButton("网页登录（推荐，游戏签到要用）") {
                showWebLogin = true
            }

            Text("网页登录不会记住登录状态，每次都要重新输一次密码，换号也不会自动登进上一个。\n\n登录后默认执行：社区打卡、原神、崩铁、绝区零。崩坏3 默认关，没玩就别开，免得占完成度。没绑定的游戏可以在账号详情里关掉。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 库街区

    private var kuroPanel: some View {
        VStack(spacing: 14) {
            Text("用库街区账号手机号收验证码登录。登录后按绑定的角色签到：鸣潮、战双各算一项，没绑角色的那项自动跳过、不计入完成度。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            TextField("手机号", text: $kuroPhone)
                .keyboardType(.numberPad)
                .textContentType(.telephoneNumber)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            SecondaryButton("获取验证码", enabled: !busy) {
                Task { await requestKuroCode() }
            }

            TextField("短信验证码", text: $kuroCode)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            PrimaryButton("登录并添加", enabled: !busy) {
                Task { await verifyKuro() }
            }

            Text("登录后默认执行：鸣潮、战双的月度签到。这两项都是「今天签过就跳过」，重复点一键执行不会多领。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("库街区要求人机验证", isPresented: $kuroCaptcha) {
            Button("再试一次") {
                Task { await requestKuroCode() }
            }
            Button("知道了", role: .cancel) {}
        } message: {
            Text("这一步 App 里过不了。等 3–5 分钟再点「获取验证码」，通常就放行了。")
        }
    }

    private func requestKuroCode() async {
        let phone = kuroPhone.trimmingCharacters(in: .whitespaces)
        guard phone.count >= 11 else {
            message = "手机号要填 11 位"
            isError = true
            return
        }
        busy = true
        isError = false
        message = "正在发送验证码…"
        defer { busy = false }
        switch await KuroDriver.requestSms(phone: phone) {
        case .sent:
            message = "验证码已发出，收到后填在下面"
            isError = false
        case .needCaptcha:
            message = nil
            kuroCaptcha = true
        case .failed(let text):
            message = text
            isError = true
        }
    }

    private func verifyKuro() async {
        let phone = kuroPhone.trimmingCharacters(in: .whitespaces)
        let sms = kuroCode.trimmingCharacters(in: .whitespaces)
        guard phone.count >= 11, !sms.isEmpty else {
            message = "手机号和验证码都要填"
            isError = true
            return
        }
        busy = true
        isError = false
        defer { busy = false }
        do {
            let payload = try await KuroDriver.login(phone: phone, code: sms)
            kuroCode = ""
            let exists = PlatformAccountStore.all().contains {
                $0.platform == .kuro && $0.accountId == payload.accountId
            }
            if exists {
                message = "这个账号已经添加过了"
                isError = true
                duplicateId = payload.accountId
                return
            }
            let account = PlatformAccount(
                platform: .kuro,
                accountId: payload.accountId,
                displayName: payload.displayName ?? "库街区 \(payload.accountId)",
                cookies: payload.cookies,
                addedAt: Date(),
                enabled: true
            )
            let saved = PlatformAccountStore.upsert(account)
            PlatformAccountStore.setCookies(saved.id, payload.cookies)
            LogStore.info("kuro", "短信登录写入账号 \(payload.accountId)")
            finish(saved.display, delay: 1.2)
        } catch {
            let text = error.localizedDescription
            if text.contains("人工验证") {
                message = nil
                kuroCaptcha = true
            } else {
                message = text
                isError = true
            }
        }
    }

    private func addMihoyo(cookies: [String: String], accountId: String) {
        let normalized = MiHoYoDriver.normalize(cookies)
        let account = PlatformAccount(
            platform: .mihoyo,
            accountId: accountId,
            displayName: "米游社 \(accountId)",
            cookies: normalized,
            addedAt: Date(),
            enabled: true
        )
        let saved = PlatformAccountStore.upsert(account)
        PlatformAccountStore.setCookies(saved.id, normalized)
        LogStore.info("mihoyo", "网页登录写入账号 \(accountId) 有 ltoken=\(normalized["ltoken"] != nil)")
        finish("米游社 \(accountId)", delay: 1.2)
    }

    private func requestCode() async {
        busy = true
        message = "正在准备设备指纹，首次需要十几秒…"
        isError = false
        defer { busy = false }
        do {
            message = try await login.requestCode(rawPhone: phone)
        } catch {
            message = error.localizedDescription
            isError = true
        }
    }

    /// 添加成功后的统一收尾：先记名字，稍等让下层 sheet 自己关掉，再关自己。
    private func finish(_ name: String, delay: Double) {
        message = "已添加：\(name)"
        isError = false
        onAdded(name)
        Task {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            dismiss()
        }
    }

    private func verify() async {
        busy = true
        defer { busy = false }
        do {
            // 先记下登录前有哪些号：登录成功本身会写一次钥匙串，写完之后就分不清新旧了。
            let before = Set(AccountStore.all().map(\.id))
            let config = try await login.verify(code: code)
            code = ""
            if before.contains(config.session.heyboxId) {
                message = "这个账号已经添加过了"
                isError = true
                duplicateId = config.session.heyboxId
                return
            }
            finish(AccountStore.defaultAlias(config.session.heyboxId), delay: 0.4)
        } catch {
            message = error.localizedDescription
            isError = true
        }
    }
}
