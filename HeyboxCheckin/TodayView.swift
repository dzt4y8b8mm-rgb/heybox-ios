import SwiftUI

/// 「今天」页：当前账号的一键执行 + 四个任务的完成状态。
struct TodayView: View {

    @StateObject private var login = LoginFlow()
    @EnvironmentObject private var state: AppState

    @State private var account: StoredAccount?
    @State private var phone = ""
    @State private var code = ""
    @State private var busy = false
    @State private var showDiagnostics = false
    @State private var showTaskDebug = false
    @State private var debugText: String?
    @State private var selfCheck: (passed: Int, total: Int, failures: [String])?
    @State private var showRemoveConfirm = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header

                    if account != nil {
                        signedInSection
                    } else {
                        loginSection
                    }

                    if let message = state.message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(state.isError ? .red : .green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    diagnosticsSection

                    taskListDebugSection

                    Text("每日定时请在「快捷指令 → 自动化」里加一条个人自动化，动作选「小黑盒签到」；有多个账号时会全部执行。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(20)
            }
            .navigationTitle("今天")
            .onAppear {
                refreshAccount()
                Task { await probeCurrentIfNeeded() }
            }
            .onChange(of: state.accountVersion) { _ in
                refreshAccount()
                Task { await probeCurrentIfNeeded() }
            }
            .alert("移除当前账号？", isPresented: $showRemoveConfirm) {
                Button("移除", role: .destructive) { removeCurrent() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只删除本机保存的登录态，不影响小黑盒账号；其他账号会保留。")
            }
        }
    }

    private func refreshAccount() {
        account = AccountStore.active()
    }

    // MARK: - 区块

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 44))
                .foregroundStyle(.orange)
            Text(account?.displayName ?? "小黑盒每日任务")
                .font(.headline)
            if let account {
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusColor.stateOnline ? Color.green : Color.gray)
                        .frame(width: 7, height: 7)
                    Text(account.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("·").font(.caption).foregroundStyle(.secondary)
                    Text(statusColor.label)
                        .font(.caption)
                        .foregroundStyle(statusColor.stateOnline ? .green : .secondary)
                }
            } else {
                Text("未登录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }

    private var loginSection: some View {
        VStack(spacing: 12) {
            TextField("手机号", text: $phone)
                .keyboardType(.numberPad)
                .textContentType(.telephoneNumber)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            Button {
                Task { await requestCode() }
            } label: {
                actionLabel("获取验证码")
            }
            .disabled(busy)

            TextField("短信验证码", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            Button {
                Task { await verify() }
            } label: {
                actionLabel("登录")
            }
            .disabled(busy)
        }
    }

    private var signedInSection: some View {
        VStack(spacing: 14) {
            Button {
                Task { await runCheckin() }
            } label: {
                actionLabel(state.running ? "执行中…" : "一键签到")
            }
            .disabled(busy || state.running)

            // 一键签到下面就是四个任务的实时状态。
            VStack(spacing: 0) {
                ForEach(Array(TaskKind.allCases.enumerated()), id: \.element.id) { index, kind in
                    taskRow(kind)
                    if index < TaskKind.allCases.count - 1 {
                        Divider().padding(.leading, 44)
                    }
                }
            }
            .padding(.vertical, 4)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))

            Button(role: .destructive) {
                showRemoveConfirm = true
            } label: {
                Text("移除当前账号")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
        }
    }

    private func taskRow(_ kind: TaskKind) -> some View {
        let status = state.statuses[kind] ?? .pending
        return HStack(alignment: .top, spacing: 12) {
            statusIcon(status)
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(status == .done ? .secondary : .primary)
                if let note = state.notes[kind], !note.isEmpty {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(status == .failed ? .red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private func statusIcon(_ status: TaskStatus) -> some View {
        ZStack {
            Circle()
                .fill(iconColor(status).opacity(0.14))
                .frame(width: 28, height: 28)
            switch status {
            case .done:
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.green)
            case .failed:
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.red)
            case .running:
                ProgressView().controlSize(.mini)
            case .pending, .skipped:
                Image(systemName: "circle.dashed")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func iconColor(_ status: TaskStatus) -> Color {
        switch status {
        case .done: return .green
        case .failed: return .red
        case .running: return .orange
        default: return .secondary
        }
    }

    private var diagnosticsSection: some View {
        DisclosureGroup("算法自检", isExpanded: $showDiagnostics) {
            VStack(spacing: 10) {
                Button {
                    runSelfCheck()
                } label: {
                    actionLabel("运行签名自检")
                }

                if let selfCheck {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(selfCheck.passed == selfCheck.total
                             ? "签名算法正确：\(selfCheck.passed)/\(selfCheck.total)"
                             : "有偏差：\(selfCheck.passed)/\(selfCheck.total)")
                            .font(.subheadline.bold())
                            .foregroundStyle(selfCheck.passed == selfCheck.total ? .green : .red)
                        ForEach(selfCheck.failures.prefix(4), id: \.self) { line in
                            Text(line).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 8)
        }
        .font(.footnote)
    }

    /// 任务列表原始数据。分享任务靠 task_id + state 判定是否完成，
    /// 万一服务端改了字段，这页能第一时间看出问题。
    private var taskListDebugSection: some View {
        DisclosureGroup("任务列表（调试）", isExpanded: $showTaskDebug) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    Task { await loadTaskList() }
                } label: {
                    actionLabel("读取任务列表")
                }
                if let debugText {
                    Text(debugText)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 8)
        }
        .font(.footnote)
    }

    private func actionLabel(_ title: String) -> some View {
        HStack(spacing: 8) {
            if busy || state.running { ProgressView().tint(.white) }
            Text(title).bold()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .background(Color.orange)
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 动作

    private func requestCode() async {
        busy = true
        state.message = "正在准备设备指纹，首次需要十几秒…"
        state.isError = false
        defer { busy = false }
        do {
            state.message = try await login.requestCode(rawPhone: phone)
        } catch {
            state.message = error.localizedDescription
            state.isError = true
        }
    }

    private func verify() async {
        busy = true
        defer { busy = false }
        do {
            _ = try await login.verify(code: code)
            refreshAccount()
            state.accountVersion += 1
            state.message = "登录成功"
            state.isError = false
            code = ""
        } catch {
            state.message = error.localizedDescription
            state.isError = true
        }
    }

    private func removeCurrent() {
        guard let account else { return }
        AccountStore.remove(account.id)
        refreshAccount()
        state.reset()
        state.statuses = [:]
        state.accountVersion += 1
        state.recordVersion += 1
        state.message = "已移除 \(account.displayName)"
        state.isError = false
    }

    private func runCheckin() async {
        guard let account else {
            state.message = "还没有账号，请先登录"
            state.isError = true
            return
        }
        state.running = true
        state.statuses = [:]
        state.notes = [:]
        state.message = "开始执行四个任务…"
        state.isError = false
        defer { state.running = false }

        let outcome = await CheckinService.run(accountId: account.id) { step in
            Task { @MainActor in
                state.apply(step)
            }
        }

        // 无论成败都落一条记录：失败也有价值，能看出卡在哪一步。
        RecordStore.merge(outcome: outcome, account: account.id)
        state.recordVersion += 1

        state.message = outcome.message
        state.isError = !outcome.ok

        if !outcome.ok, outcome.message.contains("登录已过期") || outcome.message.contains("设备令牌失效") {
            state.accountStatus[account.id] = .expired
        } else if outcome.ok {
            state.accountStatus[account.id] = .ok
        }
    }

    private func probeCurrentIfNeeded() async {
        guard let picked = AccountStore.active() else { return }
        if state.accountStatus[picked.id] == .ok { return }
        state.accountStatus[picked.id] = .checking
        state.accountStatus[picked.id] = await AccountProbe.check(picked.config)
    }

    private var statusColor: (stateOnline: Bool, label: String) {
        guard let account else { return (false, "未登录") }
        let status = state.accountStatus[account.id] ?? .unknown
        return (status.isOnline, status.label)
    }

    private func loadTaskList() async {
        guard let config = account?.config ?? AccountStore.activeConfig() else {
            debugText = "还没有登录"
            return
        }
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
        }
    }

    private func runSelfCheck() {
        busy = true
        DispatchQueue.global().async {
            let result = SelfCheck.run()
            DispatchQueue.main.async {
                selfCheck = result
                busy = false
            }
        }
    }
}
