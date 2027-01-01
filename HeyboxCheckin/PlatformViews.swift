import SwiftUI

// MARK: - 扫码登录

/// 通用的扫码登录页：生成二维码 → 轮询 → 拿到 Cookie 后写入账号。
/// B 站、以后接入的扫码平台都共用这一套 UI。
struct QRLoginSheet: View {

    let platform: PlatformKind
    /// 允许扫到的账号已经在列表里。只有「扫码补 stoken」那种给老账号续期的场景才传 true；
    /// 从「添加账号」进来一律 false，扫到已有的号就提示，不重复写。
    var allowsExisting: Bool = false
    /// 从账号详情页「重新登录」进来时带上目标账号的 id（`平台:账号`）：
    /// 同一个号扫回来是刷新凭据，不算重复添加。
    var reloginId: String? = nil
    let onSuccess: () -> Void

    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case loading
        case ready
        case scanned
        case failed(String)
        case expired
    }

    @State private var qrContent = ""
    @State private var qrKey = ""
    @State private var phase: Phase = .loading
    @State private var hint = "正在生成二维码…"
    /// 扫码突然失败时弹窗说，不再只改下面那行小字。
    @State private var errorText: String?
    @State private var pollTask: Task<Void, Never>?
    /// 写入前的拦截提示：号已在列表里，或者重登时扫成了另一个号。
    @State private var prompt: CommitPrompt?
    /// 等用户在「你登的是另一个账号」弹窗里点确认的那次扫码结果。
    @State private var pendingScan: (cookies: [String: String], accountId: String, displayName: String?)?

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                PlatformBadge(platform: platform, size: 46)
                    .padding(.top, 10)

                Text("用\(platform.label) App 扫一扫")
                    .font(.headline)

                ZStack {
                    if !qrContent.isEmpty, phase == .ready || phase == .scanned {
                        QRCodeImage(content: qrContent, size: 220)
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(.secondarySystemBackground))
                            .frame(width: 220, height: 220)
                            .overlay {
                                if phase == .loading {
                                    ProgressView()
                                } else if case .failed = phase {
                                    Image(systemName: "exclamationmark.triangle")
                                        .font(.system(size: 30))
                                        .foregroundStyle(.secondary)
                                } else {
                                    Image(systemName: "qrcode")
                                        .font(.system(size: 40))
                                        .foregroundStyle(.secondary)
                                }
                            }
                    }

                    if phase == .scanned {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(.ultraThinMaterial)
                            .frame(width: 240, height: 240)
                            .overlay {
                                VStack(spacing: 8) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 34))
                                        .foregroundStyle(.green)
                                    Text("已扫码，请在手机上确认")
                                        .font(.footnote.weight(.medium))
                                }
                            }
                    }
                }

                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(isErrorPhase ? .red : .secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                if phase == .expired || isErrorPhase {
                    Button {
                        restart()
                    } label: {
                        Text("重新生成二维码")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .background(Color(.label))
                            .foregroundStyle(Color(.systemBackground))
                            .clipShape(Capsule())
                    }
                }

                Spacer(minLength: 0)

                HStack(spacing: 5) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text("凭据只留在本机，不经第三方")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
                .padding(.bottom, 12)
            }
            .navigationTitle("添加\(platform.label)账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        pollTask?.cancel()
                        dismiss()
                    }
                }
            }
            .onAppear { restart() }
            .onDisappear { pollTask?.cancel() }
            .errorAlert($errorText)
            .alert(prompt?.title ?? "", isPresented: Binding(
                get: { prompt != nil },
                set: { if !$0 { prompt = nil; pendingScan = nil } }
            )) {
                if prompt?.kind == .otherAccount {
                    Button("新增这个账号") {
                        let scan = pendingScan
                        prompt = nil
                        pendingScan = nil
                        if let scan {
                            applySuccess(cookies: scan.cookies, accountId: scan.accountId, displayName: scan.displayName)
                        }
                    }
                    Button("取消", role: .cancel) {
                        prompt = nil
                        pendingScan = nil
                        dismiss()
                    }
                } else {
                    Button("好") {
                        prompt = nil
                        dismiss()
                    }
                }
            } message: {
                Text(prompt?.message ?? "")
            }
        }
    }

    private var isErrorPhase: Bool {
        if case .failed = phase { return true }
        return false
    }

    /// 判重通过后真正落库。弹窗里点「新增这个账号」也走这里。
    private func applySuccess(cookies: [String: String], accountId: String, displayName: String?) {
        let account = PlatformAccount(
            platform: platform,
            accountId: accountId,
            displayName: displayName?.isEmpty == false ? displayName! : "\(platform.label) \(accountId)",
            cookies: cookies,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = "钥匙串写入失败，这个账号没保存上。原来的登录信息没被动过，可以再试一次。"
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, cookies) else {
            errorText = "钥匙串写入失败，这个账号没保存上。原来的登录信息没被动过，可以再试一次。"
            return
        }
        LogStore.info("platform", "\(platform.label) 登录成功 \(LogStore.maskId(accountId))")
        phase = .ready
        hint = "登录成功"
        onSuccess()
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            dismiss()
        }
    }

    private func restart() {
        pollTask?.cancel()
        qrContent = ""
        qrKey = ""
        phase = .loading
        hint = "正在生成二维码…"
        pollTask = Task { await start() }
    }

    private func start() async {
        guard let driver = PlatformRegistry.driver(for: platform) else {
            phase = .failed("这个平台还没移植")
            hint = "这个平台还没移植"
            errorText = "这个平台还没移植"
            return
        }
        do {
            let code = try await driver.generateQR()
            qrContent = code.url
            qrKey = code.key
            phase = .ready
            hint = "二维码 3 分钟内有效，扫完请在手机上点确认"
            await poll(driver, key: code.key)
        } catch {
            phase = .failed(error.localizedDescription)
            hint = error.localizedDescription
            errorText = error.localizedDescription
        }
    }

    private func poll(_ driver: PlatformDriver, key: String) async {
        let deadline = Date().addingTimeInterval(180)
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if Task.isCancelled { return }
            if Date() > deadline {
                phase = .expired
                hint = "二维码已过期，重新生成一个"
                return
            }

            let result: QrPoll
            do {
                result = try await driver.pollQR(key: key)
            } catch {
                continue
            }

            switch result {
            case .waiting:
                continue
            case .scanned:
                if phase != .scanned {
                    phase = .scanned
                    hint = "已扫码，请在手机上点「确认登录」"
                }
            case .success(let cookies, let accountId, let displayName):
                if !allowsExisting {
                    // 判重口径和网页登录、小黑盒短信一致，走 DuplicateCheck。
                    let existing = Set(
                        PlatformAccountStore.all()
                            .filter { $0.platform == platform }
                            .map(\.id)
                    )
                    let verdict = DuplicateCheck.outcome(
                        existing: existing,
                        candidate: DuplicateCheck.id(platform: platform.rawValue, accountId: accountId),
                        reloginId: reloginId
                    )
                    switch verdict {
                    case .alreadyAdded(let id):
                        pollTask?.cancel()
                        hint = "这个账号已经添加过了"
                        prompt = CommitPrompt(kind: .alreadyAdded, accountId: id)
                        return
                    case .otherAccount(let id):
                        // 先不写，等用户在弹窗里点确认；扫码结果先留在内存。
                        pollTask?.cancel()
                        hint = "你登的是另一个账号，等你确认"
                        pendingScan = (cookies, accountId, displayName)
                        prompt = CommitPrompt(kind: .otherAccount, accountId: id)
                        return
                    case .proceed:
                        break
                    }
                }
                applySuccess(cookies: cookies, accountId: accountId, displayName: displayName)
                return
            case .expired:
                phase = .expired
                hint = "二维码已过期，重新生成一个"
                return
            case .failed(let message):
                phase = .failed(message)
                hint = message
                errorText = message
                return
            }
        }
    }
}

// MARK: - 账号行

/// 今天页 / 账号页共用的平台账号行：竖条表示完成度，右侧勾或圈 + 今日时间。
struct PlatformAccountRow: View {

    let account: PlatformAccount
    let done: Int
    let total: Int
    let time: String?
    let refreshing: Bool
    var phase: AccountRunPhase = .idle

    private var barColor: Color {
        if total > 0 && done >= total { return .green }
        if done > 0 { return .orange }
        return Color(.tertiaryLabel)
    }

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(barColor)
                .frame(width: 3, height: 34)

            PlatformBadge(platform: account.platform, size: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(account.display)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(account.enabled ? .primary : .secondary)
                    if !account.enabled {
                        // 停用状态用图标 + 灰度表达，跟首页同一处口径。
                        Image(systemName: "pause.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .accessibilityLabel("已停用")
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(account.platform.tint)
                    Text("\(done)/\(total)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 6)

            if refreshing || phase == .running {
                ProgressView().controlSize(.mini)
            } else if phase == .waiting {
                Text("等待")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if total > 0 && done >= total {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.green)
                    .padding(6)
                    .background(Circle().fill(Color.green.opacity(0.15)))
            } else {
                Circle()
                    .stroke(Color(.tertiaryLabel), lineWidth: 1.5)
                    .frame(width: 18, height: 18)
            }

            if let time {
                Text(time).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, Space.md)
        .padding(.horizontal, Space.md)
        .background(CardStyle.background)
    }
}

// MARK: - 平台账号二级页

/// 平台账号详情：余额 / 今日经验、任务开关、停用与删除。
@MainActor
struct PlatformDetailView: View {

    let accountId: String
    /// 「账号」页进来的可开关任务；首页（今天）进来的只读。
    var editable: Bool = false
    /// 从首页（今天）的二级菜单进来时给右上角「执行」；从「账号」页进来不给。
    var fromToday: Bool = false

    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var stepPhases: StepPhases

    @State private var account: PlatformAccount?
    @State private var record: PlatformDailyRecord?
    /// 开关状态必须落到 @State：UserDefaults 不是可观察对象，
    /// 只靠实时读它不会触发重绘，表现就是「点了开关没变色、分母也不动」。
    @State private var slots: Set<String> = []
    @State private var message: String?
    /// 单账号执行中：按钮转圈并禁用，避免连点。
    @State private var running = false
    /// 重新登录：选中的登录方式（非 nil 就弹登录页）与多方式时的选择框。
    @State private var reloginMethod: PlatformLoginMethod?
    @State private var showReloginPicker = false
    @State private var reloginChecking = false
    /// 单次执行失败走弹窗；成功的摘要仍然写在页面里。
    @State private var errorText: String?
    /// 断网弹窗：不是错误，单独一个通道（标题「网络未连接」）。
    @State private var showQR = false
    /// 扫码补 stoken 的结果：扫完用弹窗告诉用户补到了什么，别只留一行小字。
    @State private var noticeTitle = ""
    @State private var noticeBody: String?
    /// 今天的资格检测结果（会员 / 绑定）：不适用槽的行上写「不适用」，不进分母。
    @State private var eligibility = EligibilityReport()
    @State private var checkingEligibility = false
    /// 旧版「手动处理」事项（槽 → 文案）。0.28.1 起风控 / 人机验证统一走 `TaskPauseStore`，
    /// 这里只兼容以前留下的旧记录。
    @State private var manualNotes: [String: String] = [:]

    private var platform: PlatformKind { account?.platform ?? .bilibili }

    var body: some View {
        // 每行任务都读暂停槽：在 body 入口算一次，别让 taskRow 重复读 UserDefaults / 加锁。
        let pausedSlots = pausedSlotsNow
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let account {
                    header(account)
                    if isExpired {
                        expiredCard(account)
                    }
                    balanceCard(account, pausedSlots: pausedSlots)
                    tasksCard(account, pausedSlots: pausedSlots)
                    manualActionCards(account, pausedSlots: pausedSlots)
                    if account.platform == .mihoyo {
                        mihoyoLoginCard(account)
                    }
                    if showsEligibilityCard {
                        eligibilityCard
                    }

                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(CardStyle.background)
                    }
                    if fromToday {
                        Button {
                            state.accountPath = [.platform(accountId)]
                            state.tab = 2
                        } label: {
                            HStack(spacing: 8) {
                                Text("如需调整任务开关，点击跳转")
                                    .font(.subheadline)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .foregroundStyle(.orange)
                            .padding(14)
                            .background(CardStyle.background)
                        }
                        .buttonStyle(.plain)
                    }
                } else {
                    Text("账号已被删除").foregroundStyle(.secondary).padding(20)
                }
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 6) {
                    PlatformBadge(platform: platform, size: 22)
                    Text(platform.label).font(.headline)
                }
            }
            if fromToday {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await runOnce() }
                    } label: {
                        if running {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("执行中").font(.subheadline)
                            }
                        } else {
                            Text("执行").font(.subheadline.weight(.medium))
                        }
                    }
                    .disabled(running || account == nil)
                }
            }
        }
        .onAppear(perform: reload)
        .sheet(isPresented: $showQR) {
            QRLoginSheet(platform: .mihoyo, allowsExisting: true) {
                mergeScannedLogin()
            }
        }
        .sheet(item: $reloginMethod) { method in
            NavigationStack {
                AddAccountLoginView(
                    platform: platform,
                    method: method,
                    onFinished: { name in
                        reloginMethod = nil
                        noticeTitle = "已重新登录"
                        noticeBody = "\(name) 的登录凭据已更新，任务开关和备注名都没有动。"
                        reload()
                        Task { await refreshAfterRelogin() }
                    },
                    reloginId: accountId
                )
            }
        }
        .confirmationDialog("用哪种方式重新登录？", isPresented: $showReloginPicker, titleVisibility: .visible) {
            ForEach(platform.loginMethods) { method in
                Button(method.label) { reloginMethod = method }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("照上次的方式重登一次就行，登录成功后凭据会直接覆盖到这个账号上。")
        }
        .alert(noticeTitle, isPresented: Binding(
            get: { noticeBody != nil },
            set: { if !$0 { noticeBody = nil } }
        )) {
            Button("好") { noticeBody = nil }
        } message: {
            Text(noticeBody ?? "")
        }
        .errorAlert($errorText)
        .refreshable {
            let work = Task { await pullRefresh() }
            await work.value
        }
        // 进二级页就把底栏收起来，别让 tab 常驻在下面。
        .toolbar(.hidden, for: .tabBar)
    }

    /// 资格卡片只摆「没资格」的行（未绑定 / 没开会员 / 没活动 / 没查到）说明原因；
    /// 有资格就不显示——签没签、有没有角色这些事任务行本身已经说了，不重复（0.26.1 全平台统一）。
    /// 判了「不适用」的槽不进分母、自动跳过。
    private var eligibilityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(eligibilityCardTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 0)
                Button {
                    Task { await checkEligibility() }
                } label: {
                    if checkingEligibility {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("重新检测").font(.footnote.weight(.medium))
                    }
                }
                .disabled(checkingEligibility)
            }

            ForEach(eligibilityProblems) { row in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "circle.dashed")
                        .foregroundStyle(Color.secondary)
                        .font(.footnote)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.label).font(.footnote.weight(.medium))
                        Text(row.detail)
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    }
                    Spacer(minLength: 0)
                }
            }

            if eligibility.needsStoken {
                Text("有几项查不到：米游社的游戏角色需要 ltoken，先去「补扫码 stoken」补一次再检测。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(Space.md)
        .background(CardStyle.background)
    }

    /// 资格卡里的行：只留没资格的（`bound == false`）。有资格的行不显示。
    private var eligibilityProblems: [EligibilityRow] {
        eligibility.rows.filter { !$0.bound }
    }

    /// 资格卡什么时候出现：有没资格的行要说明，或缺 ltoken 查不到要提示。
    private var showsEligibilityCard: Bool {
        guard platform.hasEligibilityCheck else { return false }
        return !eligibilityProblems.isEmpty || eligibility.needsStoken
    }

    private var eligibilityCardTitle: String {
        switch platform {
        case .tieba: return "关注贴吧"
        case .mihoyo, .kuro, .skland: return "角色绑定"
        default: return "任务资格"
        }
    }

    /// 下拉刷新：重新探一次登录态与服务端能确认的完成项，不动今天的记录。
    private func pullRefresh() async {
        guard let account else { return }
        let result = await PlatformCheckinService.inspect(account)
        // 账号正忙时 inspect 返回 .checking：不覆盖状态/记录，也不写回凭据或改提示。
        guard result.status != .checking else { return }
        // 探测时换出来的新凭据（杉果 refresh_token、天翼 token、森空岛 cred、夸克票据）
        // 必须写回，否则这张已经作废，下一趟就会被判「登录已过期」。
        if let fresh = result.refreshed {
            PlatformAccountStore.setCookies(account.id, fresh)
        }
        state.platformStatus[account.id] = result.status
        state.platformDone[account.id] = result.done
        DailyCache.setPlatformDone(account.id, result.done)
        reload()
        record = PlatformRecordStore.today(account: accountId)
        if account.platform.hasEligibilityCheck {
            await checkEligibility()
        }
    }

    /// 重新做一次资格检测。结果既留在本页，也写进当天缓存——今天页的分母、
    /// 缺漏提醒和快捷指令读的都是这份缓存（见 `PlatformCheckinService.eligibility`）。
    private func checkEligibility() async {
        guard let account, !checkingEligibility else { return }
        checkingEligibility = true
        defer { checkingEligibility = false }
        let report = await PlatformCheckinService.eligibility(account)
        guard !Task.isCancelled else { return }
        let previous = state.platformEligibility[account.id]
        // 这次什么都没查到（断网 / 登录过期）就维持当天已有结论，别把它冲掉。
        let merged = (report.hasVerdicts || previous == nil) ? report : (previous ?? report)
        eligibility = merged
        state.platformEligibility[account.id] = merged
        DailyCache.setPlatformEligibility(account.id, merged)
        // 资格从「不适用」变成「有资格」（刚开了会员 / 刚绑了角色）：把今天被记成跳过的那条撤掉，
        // 不然界面恢复正常了、分母里还当它不存在。只动判定为 eligible 的槽。
        for (slot, verdict) in merged.slots where verdict == .eligible {
            PlatformRecordStore.clearSkip(account: account.id, slot: slot)
        }
        record = PlatformRecordStore.today(account: accountId)
    }

    // MARK: - 单账号执行（只有从今天页进来才有按钮）

    @MainActor
    private func runOnce() async {
        guard let account else { return }
        running = true
        message = nil
        let phases = stepPhases
        // PlatformCheckinService.run 内部会 claim in-flight、写当天记录、写回续期凭据。
        let result = await PlatformCheckinService.run(account) { accountId, slot, status in
            Task { @MainActor in
                phases.setStep(accountId, slot: slot, status: status)
            }
        }
        if result.offline {
            // 断网：不是失败，不写记录（service 层已保证），也不刷服务端。
            // 用户主动点执行，命中就弹窗；和结果/重登共用同一个说明弹窗，不再单挂一个 .alert。
            if OfflinePrompt.needsAlertForUserAction() {
                message = nil
                noticeTitle = "网络未连接"
                noticeBody = NetworkGate.offlineSingleText
            } else {
                message = result.summary
            }
            running = false
            return
        }
        reload()
        if result.skipped {
            // 别处正在跑这个号：不是失败，摘要在页面里说一句就够，不弹错误。
            message = result.summary
        } else if result.success {
            message = result.summary
        } else {
            message = nil
            errorText = result.summary
        }
        running = false
    }

    private func reload() {
        account = PlatformAccountStore.find(accountId)
        record = PlatformRecordStore.today(account: accountId)
        slots = PlatformTaskPrefs.enabledSlots(platform, account: accountId)
        manualNotes = ManualActionStore.all(account: accountId)
        // 先用当天缓存把「不适用」摆出来，不然进页面那几秒分母还是全量、行上也没标签；
        // 随后再后台重查一遍（刚开会员 / 刚绑角色当天就能恢复）。
        if eligibility.slots.isEmpty, let cached = state.platformEligibility[accountId] {
            eligibility = cached
        }
        if let account, account.platform.hasEligibilityCheck {
            Task { await checkEligibility() }
        }
    }

    /// 今天判了「不适用」的槽（没开会员 / 没绑角色）加今天记录里被服务端标了跳过的槽。
    /// 它们不进分母、自动跳过，行上标「不适用」。还没检测过（unknown）不算。
    private var notApplicableSlots: Set<String> {
        eligibility.notEligibleSlots.union(recordSkippedSlots)
    }

    /// 今天记录里记成跳过（skip）的槽。
    private var recordSkippedSlots: Set<String> {
        guard let record else { return [] }
        return Set(record.tasks.filter { $0.value == PlatformTaskState.skip.rawValue }.keys)
    }

    /// 今天记录里记成暂停（paused）的槽。
    private var recordPausedSlots: Set<String> {
        guard let record else { return [] }
        return Set(record.tasks.filter { $0.value == PlatformTaskState.paused.rawValue }.keys)
    }

    /// 今天记录里已完成的槽（完成优先于暂停：手动重试成功后不再显示暂停）。
    private var recordDoneSlots: Set<String> {
        guard let record else { return [] }
        return Set(record.tasks.filter { $0.value == PlatformTaskState.finish.rawValue }.keys)
    }

    /// 当前暂停中的槽：槽级暂停（B 站分享 7 天 / 大会员权益 7 天 / 库街区 / 米游社 / 起点风控到当天结束）
    /// ＋ 账号级 RiskGuard 暂停时所有启用的槽；今天已完成的槽不算暂停。
    private var pausedSlotsNow: Set<String> {
        let paused = TaskPauseStore.pausedSlots(accountId: accountId, platform: platform)
        return paused.union(recordPausedSlots).subtracting(recordDoneSlots).subtracting(notApplicableSlots)
    }

    /// 分母只算启用中的任务：关掉的任务、今天不适用、暂停中的任务都不参与完成度。
    /// 全被暂停时保留原槽，避免出现 0/0。
    private func enabledSlots(pausedSlots: Set<String>) -> Set<String> {
        let base = slots.subtracting(notApplicableSlots)
        return TaskPauseStore.countableSlots(base, excluding: pausedSlots)
    }

    /// 分母按今天的记录算：没开通大会员、没绑角色这类跳过的项要剔掉。
    private func progressNow(pausedSlots: Set<String>) -> (done: Int, total: Int) {
        let counted = enabledSlots(pausedSlots: pausedSlots)
        guard let record else { return (0, counted.count) }
        return record.progress(in: counted)
    }

    private func header(_ account: PlatformAccount) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(account.display)
                .font(.system(size: 34, weight: .bold))
            Text(account.fullIdText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    /// 库街区/米游社都没有「余额」接口，上游也只在签到响应里给今日到手数量。
    /// 所以余额为空时不要摆一根横杠，改成显示今天实际拿了多少。
    private var todayGain: Int64 {
        switch platform {
        case .kuro: return record?.rewards["goods"] ?? 0
        case .tieba: return record?.rewards["forums"] ?? 0
        case .weibo: return record?.rewards["signed"] ?? 0
        case .sonkwo: return record?.rewards["beans"] ?? 0
        case .smzdm: return record?.rewards["points_add"] ?? 0
        case .skland: return record?.rewards["signed"] ?? 0
        case .netease: return record?.rewards["point"] ?? 0
        case .cloud189: return record?.rewards["bonus"] ?? 0
        case .quark: return record?.rewards["bonus"] ?? 0
        case .vivo: return record?.rewards["points"] ?? 0
        case .zaimanhua: return record?.rewards["points"] ?? 0
        case .oppo: return record?.rewards["points"] ?? 0
        case .workbuddy: return record?.rewards["credit"] ?? 0
        default: return record?.rewards["coin"] ?? 0
        }
    }

    /// 库街区每天的奖励材料会变（今天是星声，明天可能是贝币／经验），
    /// 所以这里只显示记录里存下的真实名字，绝不写死「星声 / 螺母」。
    private var kuroRewardLines: [(game: String, detail: String)] {
        guard platform == .kuro else { return [] }
        return KuroDriver.games.compactMap { game in
            let value = record?.rewards["goods_\(game.slot)"] ?? 0
            guard value > 0 else { return nil }
            let stored = record?.labels["goods_\(game.slot)"] ?? ""
            let detail = stored.isEmpty ? "\(game.unit) ×\(value)" : stored
            return (game.label, detail)
        }
    }

    private var balanceTitle: String {
        // 天翼签到的产出是「存储空间」，不是余额；主数字放今天领到的 MB，总容量挪到右上角小字。
        if platform == .cloud189 || platform == .quark { return "今日签到" }
        if record?.balance != nil { return platform.balanceUnit }
        // 贴吧／微博签到不产货币，这张卡上只报今天签了多少个吧 / 超话。
        if platform == .tieba || platform == .weibo || platform == .sonkwo || platform == .smzdm
            || platform == .skland || platform == .netease || platform == .cloud189
            || platform == .quark || platform == .vivo || platform == .zaimanhua || platform == .oppo {
            return "今日签到"
        }
        if platform == .kuro, !kuroRewardLines.isEmpty {
            return "今日获得"
        }
        return todayGain > 0 ? "今日获得 · \(platform.balanceUnit)" : platform.balanceUnit
    }

    private var balanceText: String {
        if platform == .cloud189 || platform == .quark {
            if let bonus = record?.rewards["bonus"], bonus > 0 { return "+\(bonus) MB" }
            return record?.tasks["sign"] == PlatformTaskState.finish.rawValue ? "已签到" : "—"
        }
        if let balance = record?.balance { return "\(balance)" }
        if platform == .workbuddy {
            return todayGain > 0 ? "\(todayGain) 积分" : "—"
        }
        if platform == .kuro, !kuroRewardLines.isEmpty {
            return kuroRewardLines.map(\.detail).joined(separator: " / ")
        }
        guard todayGain > 0 else { return "—" }
        if platform == .tieba { return "\(todayGain) 个吧" }
        if platform == .weibo { return "\(todayGain) 个超话" }
        if platform == .sonkwo { return "\(todayGain) 果豆" }
        if platform == .smzdm { return "\(todayGain) 积分" }
        if platform == .skland {
            let roles = record?.rewards["roles"] ?? 0
            return "\(todayGain)/\(roles) 角色"
        }
        if platform == .netease { return "成长值 +\(todayGain)" }
        if platform == .vivo { return "\(todayGain) 积分" }
        if platform == .zaimanhua { return "\(todayGain) 积分" }
        if platform == .oppo { return "\(todayGain) 积分" }
        if platform == .cloud189 { return "\(todayGain) MB" }
        return "+\(todayGain)"
    }

    private func balanceCard(_ account: PlatformAccount, pausedSlots: Set<String>) -> some View {
        let progress = progressNow(pausedSlots: pausedSlots)
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(balanceTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if platform == .kuro, !kuroRewardLines.isEmpty {
                    // 材料名每天不一样，用逐条小行显示：星声 ×32、螺母 ×1500。
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(kuroRewardLines.enumerated()), id: \.offset) { _, line in
                            HStack(spacing: 6) {
                                Text(line.game)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(line.detail)
                                    .font(.system(size: 17, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }
                        }
                    }
                    .padding(.top, 1)
                } else {
                    Text(balanceText)
                        .font(.system(size: 34, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                }
                if platform == .workbuddy,
                   let record,
                   (record.rewards["credit"] ?? 0) > 0
                    || (record.rewards["month_days"] ?? 0) > 0
                    || (record.rewards["bonus"] ?? 0) > 0 {
                    HStack(spacing: 8) {
                        if let credit = record.rewards["credit"], credit > 0 {
                            Text("今日 +\(credit)")
                        }
                        if let monthDays = record.rewards["month_days"], monthDays > 0 {
                            Text("本月累计 \(monthDays) 天")
                        }
                        if let bonus = record.rewards["bonus"], bonus > 0 {
                            Text("月度奖励 +\(bonus)")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                if platform == .workbuddy,
                   let milestones = record?.labels["milestones"], !milestones.isEmpty {
                    Text(milestones)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text("今日已完成")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(progress.done)/\(progress.total)")
                    .font(.title3.weight(.semibold))
                if (platform == .cloud189 || platform == .quark),
                   let capacity = record?.balance, capacity > 0 {
                    Text("总容量 \(Self.capacityText(capacity))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .background(CardStyle.background)
    }

    /// 天翼返回的是 MB，按量级换成好读的单位。
    static func capacityText(_ mb: Int64) -> String {
        if mb >= 1024 * 1024 {
            return String(format: "%.2f TB", Double(mb) / 1024.0 / 1024.0)
        }
        if mb >= 1024 {
            return String(format: "%.2f GB", Double(mb) / 1024.0)
        }
        return "\(mb) MB"
    }

    private func tasksCard(_ account: PlatformAccount, pausedSlots: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel("每日任务")
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)

            ForEach(Array(platform.taskSlots.enumerated()), id: \.offset) { index, slot in
                if index > 0 {
                    Divider().padding(.leading, 16)
                }
                taskRow(account, slot: slot, pausedSlots: pausedSlots)
            }
            .padding(.bottom, 6)
        }
        .background(CardStyle.background)
    }

    private func taskRow(_ account: PlatformAccount, slot: String, pausedSlots: Set<String>) -> some View {
        let enabled = slots.contains(slot)
        let phase = stepPhases.stepPhase(account.id, slot: slot)
        let done = record?.tasks[slot] == PlatformTaskState.finish.rawValue
        // 今天「不适用」：资格检测判的（没开会员 / 没绑角色）或今天记录里服务端标的跳过。
        // 它不进分母、自动执行跳过，行上标「不适用」，开关直接关掉置灰不给操作。
        // 不能画绿勾：0.25.1 的「三项全绿却显示 2/2」就是这么来的。
        // 资格检测说不适用就一律「不适用」——哪怕今天记录里还有 finish（上一版跑出来的，比如非会员签过的黑胶乐签）；
        // 服务端标的跳过那条，后面手动执行成了 finish 就恢复显示。
        let notApplicable = eligibility.notEligibleSlots.contains(slot)
            || (recordSkippedSlots.contains(slot) && !done)
        // 风控 / 人机验证暂停中的任务（B 站分享 / 大会员权益、库街区、米游社、起点、账号级暂停）：
        // 暂停期间开关锁定置灰，不改写存着的开关值。
        let paused = !notApplicable && pausedSlots.contains(slot)

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(platform.taskTitles[slot] ?? slot)
                    .font(.subheadline)
                    .foregroundStyle(enabled && !notApplicable && !paused ? .primary : .secondary)

                if notApplicable, let note = notApplicableNote(slot) {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if notApplicable {
                Text("不适用")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, editable ? 6 : 0)
            } else if paused {
                Text("暂停中")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.trailing, editable ? 6 : 0)
            } else {
                TaskStateMark(phase: phase, done: done, enabled: enabled)
                    .padding(.trailing, editable ? 6 : 0)
            }

            if editable {
                if notApplicable {
                    // 不适用的任务选项：直接关闭、置灰、点不动；不改写用户存着的开关值，
                    // 等开了会员 / 绑了角色（资格恢复）就照原样回来。
                    Toggle("", isOn: .constant(false))
                        .labelsHidden()
                        .tint(Color(.systemGray3))
                        .disabled(true)
                } else if paused {
                    // 风控 / 人机验证暂停期间一直置灰锁定（连开/关都不让改），暂停结束自动恢复；
                    // 存的开关值不动，所以恢复后还是原来的选择。
                    Toggle("", isOn: .constant(enabled))
                        .labelsHidden()
                        .tint(Color(.systemGray3))
                        .disabled(true)
                } else {
                    Toggle("", isOn: Binding(
                        // get 每次实时读 UserDefaults：写回页面求值时的常量会让开关点一下弹回，
                        // 表现为「点了没反应，退出再进来才变」。
                        get: {
                            PlatformTaskPrefs.enabledSlots(account.platform, account: account.id).contains(slot)
                        },
                        set: { value in
                            PlatformTaskPrefs.setEnabled(account.platform, account: account.id, slot: slot, value)
                            // 打开某项时，把今天「这项不适用」的旧判定撤掉，否则分母不会跟着变。
                            if value { PlatformRecordStore.clearSkip(account: account.id, slot: slot) }
                            slots = PlatformTaskPrefs.enabledSlots(account.platform, account: account.id)
                            record = PlatformRecordStore.today(account: accountId)
                            // 只推本地版本号（不推 accountVersion）：今天页读到就会重算分母，
                            // 又不会因此触发一次多余的全量网络重扫。
                            state.recordVersion += 1
                        }
                    ))
                    .labelsHidden()
                    .tint(.orange)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    // MARK: - 需要手动处理的小卡片（每日任务下方）

    private struct ManualCardItem: Identifiable {
        let id: String
        let title: String
        let text: String
    }

    /// 需要用户去官方 App 手动处理的事：按暂停槽逐个出卡片，标题写清「哪个任务 · 什么原因」，
    /// 不再只写「分享暂停中」这种笼统说法。旧版 `ManualActionStore` 里留下的槽级提示继续兼容显示。
    private func manualActionItems(_ account: PlatformAccount, pausedSlots: Set<String>) -> [ManualCardItem] {
        var items: [ManualCardItem] = []
        let paused = pausedSlots
        let accountReason = RiskGuard.reason(account.id)
        for slot in account.platform.taskSlots where paused.contains(slot) && slots.contains(slot) {
            let taskTitle = account.platform.taskTitles[slot] ?? slot
            let entry = TaskPauseStore.entry(account: account.id, slot: slot)
            let reason: String
            if let entry {
                reason = entry.reason
            } else if RiskGuard.isPaused(account.id) {
                reason = accountReason == .captcha ? "需要人机验证" : "被风控拦截"
            } else {
                reason = "被风控拦截"
            }
            let text: String
            if let entry {
                let recovery = TaskPauseStore.recoveryText(untilMs: entry.until)
                if let guidance = entry.guidance, !guidance.isEmpty {
                    text = "\(guidance)；\(recovery)"
                } else {
                    text = "暂停期间自动执行会跳过这一项，手动点「执行」仍可试一次；\(recovery)"
                }
            } else {
                text = "今天不再自动重试，明天 0 点自动恢复；手动点「执行」仍可试一次。"
            }
            items.append(ManualCardItem(
                id: "pause-\(slot)",
                title: "\(taskTitle) · \(reason)",
                text: text
            ))
        }
        // 账号级暂停但没有任何可列出的启用槽：退回到不点名的原因卡，至少说清为什么今天不跑。
        if RiskGuard.isPaused(account.id), items.isEmpty {
            items.append(ManualCardItem(
                id: "risk",
                title: accountReason == .captcha ? "需要人机验证" : "被风控拦截",
                text: "今天不再自动重试，明天 0 点自动恢复；手动点「执行」仍可试一次。"
            ))
        }
        for slot in account.platform.taskSlots {
            guard slots.contains(slot), !paused.contains(slot), let text = manualNotes[slot], !text.isEmpty else { continue }
            items.append(ManualCardItem(
                id: "slot-\(slot)",
                title: account.platform.taskTitles[slot] ?? slot,
                text: text
            ))
        }
        return items
    }

    @ViewBuilder
    private func manualActionCards(_ account: PlatformAccount, pausedSlots: Set<String>) -> some View {
        let items = manualActionItems(account, pausedSlots: pausedSlots)
        if !items.isEmpty {
            VStack(spacing: Space.sm) {
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Image(systemName: "hand.raised.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: Space.xxs) {
                            Text(item.title)
                                .font(.footnote.weight(.semibold))
                            Text(item.text)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(Space.md)
                    .background(CardStyle.background)
                }
            }
        }
    }

    /// 「不适用」那一行为什么不适用：优先用资格检测给的原因，没检测到时按平台兜底
    /// （和 0.25.1 百度网盘「需要超级会员」的说明一致）。
    private func notApplicableNote(_ slot: String) -> String? {
        if let reason = eligibility.slots[slot]?.reason { return reason }
        switch platform {
        case .baidupan:
            // 成长值签到才是超级会员门槛；每日答题 0.26.1 起不再是超会专属，缺资格时用接口口径说明。
            if slot == "growth" { return "需要超级会员" }
            if slot == "answer" { return "今天没有题目" }
            return nil
        case .bilibili:
            return slot == "vip" ? "需要大会员" : nil
        case .netease:
            return slot == "vip" ? "需要黑胶 VIP" : nil
        case .weibo:
            return slot == "topics" ? "没有关注超话" : nil
        default:
            return nil
        }
    }

    /// 米游社补登录：stoken 会过期，过期后社区打卡就废了，扫一次码换新的。
    private func mihoyoLoginCard(_ account: PlatformAccount) -> some View {
        let cookies = MiHoYoDriver.normalize(account.cookies)
        let hasLToken = !(cookies["ltoken"] ?? cookies["ltoken_v2"] ?? "").isEmpty
        let hasStoken = !(cookies["stoken"] ?? cookies["stoken_v2"] ?? "").isEmpty

        return Button {
            showQR = true
        } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("扫码补 stoken").font(.subheadline)
                    Text(hasStoken
                         ? (hasLToken
                            ? "原神酒馆打卡掉线就扫一次，会覆盖旧的 stoken，备注名不动"
                            : "现在缺 ltoken，扫完能换到就一起补；换不到要网页登录")
                         : "当前没有 stoken，原神酒馆打卡跑不了，扫一次补上")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "qrcode")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(CardStyle.background)
    }

    /// 扫码页已经把账号写进存储了：同一个账号就把凭据合过来并还原备注名，不同账号就撤销那条新记录。
    private func mergeScannedLogin() {
        guard let before = account else { return }
        let scoped = PlatformAccountStore.all().filter { $0.platform == .mihoyo }
        if let fresh = scoped.first(where: { $0.id == before.id }) {
            var merged = before
            merged.cookies = MiHoYoDriver.merge(before.cookies, with: fresh.cookies)
            guard PlatformAccountStore.upsert(merged) != nil,
                  PlatformAccountStore.setCookies(merged.id, merged.cookies) else {
                message = "钥匙串写入失败，stoken 没保存上。原来的登录信息没被动过，可以再试一次。"
                noticeTitle = "没保存上"
                noticeBody = message
                return
            }
            reload()
            let hasLToken = !((merged.cookies["ltoken"] ?? merged.cookies["ltoken_v2"]) ?? "").isEmpty
            message = hasLToken
                ? "已补上 stoken 和 ltoken，游戏签到可以直接跑"
                : "已补上 stoken；没换到 ltoken，游戏签到还得网页登录"
            noticeTitle = "已补上 stoken"
            noticeBody = message
            LogStore.info("mihoyo", "补登录成功 \(LogStore.maskId(before.accountId)) 有 ltoken=\(hasLToken)")
        } else {
            // 扫的是另一个号：把刚被扫码页自动加的那条撤掉，别在列表里留个重复账号
            let strays = scoped.filter { $0.id != before.id && $0.addedAt > Date().addingTimeInterval(-120) }
            for stray in strays {
                PlatformAccountStore.remove(stray.id)
                PlatformTaskPrefs.remove(stray.id)
                ManualActionStore.clearAll(account: stray.id)
                TaskPauseStore.clearAll(account: stray.id)
            }
            message = "扫的是另一个米游社账号，和这个账号不一样，这次没改。要新增请回账号页点「+」。"
            noticeTitle = "这次没改动"
            noticeBody = message
            LogStore.warn("mihoyo", "补登录扫到别的账号，撤掉 \(strays.count) 条临时记录")
        }
    }

    /// 账号过期了：顶部摆一张说明卡 + 一个「重新登录」。
    private var isExpired: Bool {
        state.platformStatus[accountId] == .expired
    }

    private func expiredCard(_ account: PlatformAccount) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Text("登录已过期")
                    .font(.subheadline.weight(.semibold))
            }
            Text("凭证失效，重登即可恢复；任务开关和备注名不变")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                let methods = platform.loginMethods
                if methods.count <= 1 {
                    reloginMethod = methods.first
                } else {
                    showReloginPicker = true
                }
            } label: {
                HStack(spacing: 6) {
                    if reloginChecking {
                        ProgressView().controlSize(.mini)
                    }
                    Text("重新登录")
                        .font(.subheadline.weight(.medium))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .disabled(reloginChecking)
        }
        .padding(Space.md)
        .background(Color.orange.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.orange.opacity(0.28), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 重登回来立刻验一次：别让用户看着「已过期」的旧状态猜到底成没成。
    private func refreshAfterRelogin() async {
        guard let fresh = PlatformAccountStore.all().first(where: { $0.id == accountId }) else { return }
        reloginChecking = true
        defer { reloginChecking = false }
        let result = await PlatformCheckinService.inspect(fresh)
        // 账号正忙时 inspect 返回 .checking：不覆盖状态/记录，也不弹校验失败。
        guard result.status != .checking else { return }
        if let cookies = result.refreshed {
            PlatformAccountStore.setCookies(fresh.id, cookies)
        }
        state.platformStatus[fresh.id] = result.status
        state.platformDone[fresh.id] = result.done
        DailyCache.setPlatformDone(fresh.id, result.done)
        reload()
        if case let .failed(reason) = result.status {
            errorText = "登录已经写进去了，但校验没通过：\(reason)"
        }
    }
}

/// 平台账号的最近七天格子。
struct PlatformWeekStrip: View {

    let account: String
    let platform: PlatformKind

    @State private var records: [PlatformDailyRecord] = []

    private var days: [WeekDay] { WeekDay.lastSevenDays() }

    private var slots: Set<String> {
        PlatformTaskPrefs.enabledSlots(platform, account: account)
    }

    private var total: Int { slots.count }

    /// 今天「不适用」的槽不占格子；今天暂停中的槽也不占格子（和今天页同口径）。
    /// 以前的日期照旧按记录里的 skip / paused 算。
    private func daySlots(for day: Date, record: PlatformDailyRecord?) -> Set<String> {
        let isToday = Calendar.current.isDateInToday(day)
        var result = isToday
            ? slots.subtracting(DailyCache.platformEligibility(account)?.notEligibleSlots ?? [])
            : slots
        if isToday {
            let doneSlots = Set(
                (record?.tasks ?? [:])
                    .filter { $0.value == PlatformTaskState.finish.rawValue }
                    .map { $0.key }
            )
            let paused = TaskPauseStore.pausedSlots(accountId: account, platform: platform)
                .subtracting(doneSlots)
            result = TaskPauseStore.countableSlots(result, excluding: paused)
        }
        return result
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(days) { item in
                let day = item.date
                let key = PlatformRecordStore.todayKey(day)
                let record = records.first { $0.account == account && $0.day == key }
                let isToday = Calendar.current.isDateInToday(day)
                let daySlots = daySlots(for: day, record: record)
                let p = record?.progress(in: daySlots) ?? (done: 0, total: daySlots.count)
                let done = p.total > 0 && p.done >= p.total

                VStack(spacing: 7) {
                    Text(TodayFormat.weekday(day))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(done ? Color.green.opacity(0.14)
                                  : (isToday ? Color(.tertiarySystemFill) : Color.clear))
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(done ? Color.green.opacity(0.45) : Color(.separator).opacity(0.6), lineWidth: 1)
                        if done {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.green)
                        } else {
                            Circle()
                                .stroke(Color(.tertiaryLabel), lineWidth: 1.5)
                                .frame(width: 13, height: 13)
                        }
                    }
                    .frame(height: 56)
                    Text(TodayFormat.shortMD(day))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .onAppear { records = PlatformRecordStore.records(account: account) }
    }
}
