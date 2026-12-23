import SwiftUI

/// 账号二级页：H 币与经验、每日四件开关、最近七天、暂停 / 删除。
/// 「记录」页点账号进去的页面也是这一套视觉（见 AccountRecordView）。
struct AccountDetailView: View {

    let accountId: String

    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var account: StoredAccount?
    @State private var records: [DayRecord] = []
    @State private var running = false
    @State private var message: String?
    @State private var showDelete = false

    private var snapshot: TaskSnapshot? { state.snapshots[accountId] }

    private var todayRecord: DayRecord? {
        RecordStats.todayRecord(accountId, records: records)
    }

    private func isDone(_ kind: TaskKind) -> Bool {
        if let done = state.taskDone[accountId] {
            return done.contains(kind)
        }
        return todayRecord?.done(kind) ?? false
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(account?.displayName ?? "账号")
                    .font(.system(size: 38, weight: .bold))
                    .padding(.top, 4)

                coinCard

                VStack(alignment: .leading, spacing: 10) {
                    Text("每日任务").font(.footnote).foregroundStyle(.secondary)
                    tasksCard
                }

                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(CardStyle.background)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("最近七天").font(.footnote).foregroundStyle(.secondary)
                    WeekStrip(accountId: accountId, records: records)
                }

                settingsCard
            }
            .padding(20)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 7) {
                    PlatformIcon(size: 26)
                    Text("小黑盒").font(.subheadline.weight(.medium))
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                // 不再自带底色，交给系统 toolbar 的玻璃胶囊，避免白底套玻璃的双层观感。
                Button {
                    run()
                } label: {
                    if running {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("执行中")
                        }
                        .font(.subheadline.weight(.semibold))
                    } else {
                        Text("执行")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .disabled(running)
            }
        }
        .onAppear {
            load()
            Task {
                if let account { await TodayRefresher.refresh(state, account: account) }
            }
        }
        .onChange(of: state.recordVersion) { _ in records = RecordStore.all() }
        .alert("删除这个账号？", isPresented: $showDelete) {
            Button("删除", role: .destructive) { removeAccount() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除本机保存的登录态，不影响小黑盒账号；历史记录会保留。")
        }
    }

    // MARK: - H 币

    private var coinCard: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("H币")
                .font(.title2.bold())

            Text("+\(todayRecord?.coin ?? 0)")
                .font(.system(size: 34, weight: .bold))

            VStack(alignment: .leading, spacing: 4) {
                Text("余额 \(snapshot.map { "\($0.coin)" } ?? "—")")
                Text("经验 \(snapshot.map { "\($0.exp)" } ?? "—")")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Spacer(minLength: 0)
        }
        .padding(20)
        .background(CardStyle.background)
    }

    // MARK: - 每日四件

    private var tasksCard: some View {
        VStack(spacing: 0) {
            ForEach(TaskKind.allCases) { kind in
                let phase = state.stepPhase(accountId, slot: kind.rawValue)
                HStack(spacing: 8) {
                    Text(kind.title)

                    if phase == .running {
                        ProgressView().controlSize(.mini)
                    } else if phase == .failed {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                    } else if isDone(kind) || phase == .done {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.green)
                    }

                    Spacer()

                    if let phase {
                        Text(phaseLabel(phase, done: isDone(kind)))
                            .font(.caption2)
                            .foregroundStyle(phaseColor(phase, done: isDone(kind)))
                    }

                    if kind != .sign {
                        Toggle("", isOn: binding(for: kind))
                            .labelsHidden()
                            .tint(.orange)
                    }
                }
                .padding(.vertical, 13)

                if kind != TaskKind.allCases.last {
                    Divider().opacity(0.4)
                }
            }
        }
        .padding(.horizontal, 18)
        .background(CardStyle.background)
    }

    /// 一项任务此刻的文案：执行中转圈、完成打勾、还没轮到显示「等待」。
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

    private func binding(for kind: TaskKind) -> Binding<Bool> {
        Binding(
            get: { TaskPrefs.isEnabled(kind, account: accountId) },
            set: { TaskPrefs.setEnabled(kind, account: accountId, $0) }
        )
    }

    // MARK: - 底部设置

    private var settingsCard: some View {
        let isActive = AccountStore.active()?.id == accountId

        return VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(isActive ? "当前账号" : "设为当前账号")
                    Text(isActive
                         ? "快捷指令和通知默认用这个账号"
                         : "切换只影响快捷指令和通知，签到照旧各跑各的")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .padding(.vertical, 14)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !isActive else { return }
                AccountStore.setActive(accountId)
                load()
                state.accountVersion += 1
            }

            Divider().opacity(0.4)

            Toggle(isOn: Binding(
                get: { !(account?.enabled ?? true) },
                set: { paused in
                    AccountStore.setEnabled(accountId, !paused)
                    load()
                    state.accountVersion += 1
                }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("暂停此账号")
                    Text("暂停后一键执行和快捷指令都会跳过，登录态保留")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 14)

            Divider().opacity(0.4)

            Button(role: .destructive) {
                showDelete = true
            } label: {
                HStack {
                    Text("删除账号")
                    Spacer()
                }
                .foregroundStyle(.red)
                .padding(.vertical, 14)
            }
        }
        .padding(.horizontal, 18)
        .background(CardStyle.background)
    }

    // MARK: - 动作

    private func load() {
        account = AccountStore.find(accountId)
        records = RecordStore.all()
    }

    private func run() {
        guard let account else { return }
        running = true
        message = nil
        state.prepareSteps(account.id, slots: TaskKind.allCases.map(\.rawValue))
        let appState = state
        Task {
            let outcome = await CheckinService.run(accountId: account.id) { step in
                Task { @MainActor in
                    appState.setStep(account.id, slot: step.kind.rawValue, status: step.status)
                }
            }
            RecordStore.merge(outcome: outcome, account: account.id)
            records = RecordStore.all()
            state.recordVersion += 1
            await TodayRefresher.refresh(state, account: account)
            message = outcome.message
            running = false
        }
    }

    private func removeAccount() {
        AccountStore.remove(accountId)
        TaskPrefs.remove(account: accountId)
        state.accountStatus.removeValue(forKey: accountId)
        state.taskDone.removeValue(forKey: accountId)
        state.snapshots.removeValue(forKey: accountId)
        state.accountVersion += 1
        dismiss()
    }
}
