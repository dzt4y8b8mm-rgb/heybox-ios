import SwiftUI

// MARK: - 扫码登录

/// 通用的扫码登录页：生成二维码 → 轮询 → 拿到 Cookie 后写入账号。
/// B 站、以后接入的扫码平台都共用这一套 UI。
struct QRLoginSheet: View {

    let platform: PlatformKind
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
    @State private var pollTask: Task<Void, Never>?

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

                Text("二维码由\(platform.label)官方接口生成，扫码只是把登录凭据交给本机，不经过任何第三方服务器。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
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
        }
    }

    private var isErrorPhase: Bool {
        if case .failed = phase { return true }
        return false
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
                let account = PlatformAccount(
                    platform: platform,
                    accountId: accountId,
                    displayName: displayName?.isEmpty == false ? displayName! : "\(platform.label) \(accountId)",
                    cookies: cookies,
                    addedAt: Date(),
                    enabled: true
                )
                let saved = PlatformAccountStore.upsert(account)
                PlatformAccountStore.setCookies(saved.id, cookies)
                LogStore.info("platform", "\(platform.label) 登录成功 \(accountId)")
                phase = .ready
                hint = "登录成功"
                onSuccess()
                try? await Task.sleep(nanoseconds: 600_000_000)
                dismiss()
                return
            case .expired:
                phase = .expired
                hint = "二维码已过期，重新生成一个"
                return
            case .failed(let message):
                phase = .failed(message)
                hint = message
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
                HStack(spacing: 4) {
                    Text(account.platform.label)
                        .font(.caption2)
                        .foregroundStyle(account.platform.tint)
                    Text("·").font(.caption2).foregroundStyle(.secondary)
                    Text("\(done)/\(total)").font(.caption2).foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 6)

            if refreshing {
                ProgressView().controlSize(.mini)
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
        .padding(.vertical, 14)
        .padding(.horizontal, 14)
        .background(CardStyle.background)
    }
}

// MARK: - 平台账号二级页

/// 平台账号详情：余额 / 今日经验、任务开关、最近七天、停用与删除。
struct PlatformDetailView: View {

    let accountId: String

    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var account: PlatformAccount?
    @State private var record: PlatformDailyRecord?
    @State private var running = false
    @State private var message: String?
    @State private var confirmDelete = false
    @State private var tick = 0
    @State private var showQR = false

    private var platform: PlatformKind { account?.platform ?? .bilibili }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let account {
                    header(account)
                    balanceCard(account)
                    tasksCard(account)
                    weekCard(account)
                    actionCard(account)

                    if account.platform == .mihoyo {
                        mihoyoLoginCard(account)
                    }

                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(CardStyle.background)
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
        .onAppear(perform: reload)
        .sheet(isPresented: $showQR) {
            QRLoginSheet(platform: .mihoyo) {
                mergeScannedLogin()
            }
        }
        .alert("删除账号？", isPresented: $confirmDelete) {
            Button("删除", role: .destructive) {
                PlatformAccountStore.remove(accountId)
                PlatformTaskPrefs.remove(accountId)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除本机保存的登录凭据，不影响平台账号本身。已产生的记录会保留。")
        }
    }

    private func reload() {
        account = PlatformAccountStore.find(accountId)
        record = PlatformRecordStore.today(account: accountId)
    }

    /// 分母只算启用中的任务：关掉的任务不参与完成度。
    private var enabledSlots: Set<String> {
        PlatformTaskPrefs.enabledSlots(platform, account: accountId)
    }

    private var totalSlots: Int { enabledSlots.count }

    private var doneSlots: Int { record?.doneCount(in: enabledSlots) ?? 0 }

    private func header(_ account: PlatformAccount) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(account.display)
                .font(.system(size: 34, weight: .bold))
            Text(account.subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private func balanceCard(_ account: PlatformAccount) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(platform.balanceUnit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(record?.balance.map { "\($0)" } ?? "—")
                    .font(.system(size: 34, weight: .bold))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text("今日已完成")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(doneSlots)/\(totalSlots)")
                    .font(.title3.weight(.semibold))
            }
        }
        .padding(16)
        .background(CardStyle.background)
    }

    private func tasksCard(_ account: PlatformAccount) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("每日任务")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 6)

            ForEach(Array(platform.taskSlots.enumerated()), id: \.offset) { index, slot in
                if index > 0 {
                    Divider().padding(.leading, 16)
                }
                taskRow(account, slot: slot)
            }
            .padding(.bottom, 6)
        }
        .background(CardStyle.background)
    }

    private func taskRow(_ account: PlatformAccount, slot: String) -> some View {
        let done = record?.isDone(slot) ?? false
        let enabled = PlatformTaskPrefs.isEnabled(account.platform, account: account.id, slot: slot)
        // 签到类不可关（关掉就没有意义），分享类可关
        let locked = slot == "sign" || slot == "watch"
        let phase = state.stepPhase(account.id, slot: slot)

        return HStack(spacing: 8) {
            Text(platform.taskTitles[slot] ?? slot)
                .font(.subheadline)
                .foregroundStyle(enabled || locked ? .primary : .secondary)

            if phase == .running {
                ProgressView().controlSize(.mini)
            } else if phase == .failed {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.red)
            } else if done || phase == .done {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.green)
            }

            Spacer()

            if phase != nil {
                Text(phaseLabel(phase, done: done))
                    .font(.caption2)
                    .foregroundStyle(phaseColor(phase, done: done))
            }

            if !locked {
                Toggle("", isOn: Binding(
                    get: { enabled },
                    set: { value in
                        PlatformTaskPrefs.setEnabled(account.platform, account: account.id, slot: slot, value)
                        tick += 1
                    }
                ))
                .labelsHidden()
                .tint(.orange)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .id("\(slot)-\(tick)")
    }

    /// 一项任务此刻的文案：执行中的转圈、已完成打勾、还没轮到就是「等待」。
    private func phaseLabel(_ phase: TaskStatus?, done: Bool) -> String {
        guard let phase else { return done ? "已完成" : "未完成" }
        switch phase {
        case .pending: return "等待"
        case .running: return "执行中"
        case .done: return "已完成"
        case .failed: return done ? "已完成" : "失败"
        case .skipped: return "跳过"
        }
    }

    private func phaseColor(_ phase: TaskStatus?, done: Bool) -> Color {
        guard let phase else { return done ? .green : .secondary }
        switch phase {
        case .running: return .orange
        case .done: return .green
        case .failed: return done ? .green : .red
        case .pending, .skipped: return .secondary
        }
    }

    private func weekCard(_ account: PlatformAccount) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近七天")
                .font(.footnote)
                .foregroundStyle(.secondary)
            PlatformWeekStrip(account: account.id, platform: account.platform)
        }
        .padding(16)
        .background(CardStyle.background)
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
                            ? "社区打卡掉线就扫一次，会覆盖旧的 stoken，备注名不动"
                            : "现在缺 ltoken，扫完能换到就一起补；换不到要网页登录")
                         : "当前没有 stoken，社区打卡跑不了，扫一次补上")
                        .font(.caption2)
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
            PlatformAccountStore.upsert(merged)
            PlatformAccountStore.setCookies(merged.id, merged.cookies)
            reload()
            let hasLToken = !((merged.cookies["ltoken"] ?? merged.cookies["ltoken_v2"]) ?? "").isEmpty
            message = hasLToken
                ? "已补上 stoken 和 ltoken，游戏签到可以直接跑"
                : "已补上 stoken；没换到 ltoken，游戏签到还得网页登录"
            LogStore.info("mihoyo", "补登录成功 \(before.accountId) 有 ltoken=\(hasLToken)")
        } else {
            // 扫的是另一个号：把刚被扫码页自动加的那条撤掉，别在列表里留个重复账号
            let strays = scoped.filter { $0.id != before.id && $0.addedAt > Date().addingTimeInterval(-120) }
            for stray in strays {
                PlatformAccountStore.remove(stray.id)
                PlatformTaskPrefs.remove(stray.id)
            }
            message = "扫的是另一个米游社账号，和当前账号不一样，这次没改。要新增请回账号页点「+」。"
            LogStore.warn("mihoyo", "补登录扫到别的账号，撤掉 \(strays.count) 条临时记录")
        }
    }

    private func actionCard(_ account: PlatformAccount) -> some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("暂停此账号").font(.subheadline)
                    Text("暂停后一键执行和快捷指令都会跳过，登录态保留")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // 这个开关叫「暂停」，所以开＝enabled 为 false，别写反。
                Toggle("", isOn: Binding(
                    get: { !account.enabled },
                    set: { paused in
                        PlatformAccountStore.setEnabled(account.id, !paused)
                        reload()
                    }
                ))
                .labelsHidden()
                .tint(.orange)
            }
            .padding(16)

            Divider().padding(.leading, 16)

            Button(role: .destructive) {
                confirmDelete = true
            } label: {
                Text("删除账号")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
        .background(CardStyle.background)
    }

    private func runOnce() async {
        guard let account else { return }
        running = true
        message = nil
        let appState = state
        let result = await PlatformCheckinService.run(account) { accountId, slot, status in
            Task { @MainActor in
                appState.setStep(accountId, slot: slot, status: status)
            }
        }
        reload()
        message = result.summary
        running = false
    }
}

/// 平台账号的最近七天格子。
struct PlatformWeekStrip: View {

    let account: String
    let platform: PlatformKind

    @State private var records: [PlatformDailyRecord] = []

    private var days: [Date] {
        (0..<7).reversed().map { Date().addingTimeInterval(-Double($0) * 86_400) }
    }

    private var slots: Set<String> {
        PlatformTaskPrefs.enabledSlots(platform, account: account)
    }

    private var total: Int { slots.count }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(days, id: \.self) { day in
                let key = PlatformRecordStore.todayKey(day)
                let record = records.first { $0.account == account && $0.day == key }
                let done = total > 0 && (record?.doneCount(in: slots) ?? 0) >= total
                let isToday = Calendar.current.isDateInToday(day)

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
