import SwiftUI

/// 账号二级页：H 币与经验、每日四件、最近七天。
///
/// 从「账号」页点进去时可以逐项开关任务（`editable = true`）；
/// 从首页（今天）点进去只读，只看状态，避免误触。
struct AccountDetailView: View {

    let accountId: String
    var editable: Bool = false

    @EnvironmentObject private var state: AppState

    @State private var account: StoredAccount?
    @State private var records: [DayRecord] = []
    @State private var running = false
    @State private var message: String?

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

                    Text(phaseLabel(phase, done: isDone(kind)))
                        .font(.caption2)
                        .foregroundStyle(phaseColor(phase, done: isDone(kind)))

                    // 「账号」页进来的可以开关；首页进来的只读，只看状态。
                    if editable, kind != .sign {
                        Toggle("", isOn: Binding(
                            get: { TaskPrefs.isEnabled(kind, account: accountId) },
                            set: { TaskPrefs.setEnabled(kind, account: accountId, $0) }
                        ))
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

}
