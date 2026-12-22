import SwiftUI

/// 「今天」页：当前账号的一键执行 + 四个任务的完成状态。
struct TodayView: View {

    @StateObject private var login = LoginFlow()
    @EnvironmentObject private var state: AppState

    @State private var account: StoredAccount?
    @State private var phone = ""
    @State private var code = ""
    @State private var busy = false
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
                if !account.enabled {
                    Text("已停用：自动签到会跳过这个账号，手动点按钮仍可执行")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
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
}
