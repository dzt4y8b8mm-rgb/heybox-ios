import SwiftUI

/// 账号二级页：H 币与经验、每日四件（任务开关）。
///
/// 从「账号」页点进去时可以逐项开关任务（`editable = true`）；
/// 从首页（今天）点进去只读，只看状态，避免误触。
@MainActor
struct AccountDetailView: View {

    let accountId: String
    var editable: Bool = false
    /// 从首页（今天）的二级菜单进来时给右上角「执行」；从「账号」页进来不给
    /// ——那里是调任务开关的地方，误触一次就整轮跑起来了。
    var fromToday: Bool = false

    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var stepPhases: StepPhases

    @State private var account: StoredAccount?
    @State private var records: [DayRecord] = []
    /// 四个开关的状态放 @State：UserDefaults 不可观察，只实时读它不会触发重绘。
    @State private var enabledRaw: Set<String> = []
    @State private var message: String?
    /// 单账号执行中：按钮转圈并禁用，避免连点。
    @State private var running = false
    /// 重新登录（过期账号）
    @State private var showRelogin = false
    @State private var reloginChecking = false
    /// 执行失败走弹窗；成功的摘要仍留在页面里。
    @State private var errorText: String?
    /// 断网弹窗：不是错误，单独一个通道，标题写「网络未连接」。
    /// 说明类弹窗：断网、重登成功共用这一份，同一时刻最多一个。
    @State private var notice: ViewNotice?

    private var snapshot: TaskSnapshot? { state.snapshots[accountId] }

    private var todayRecord: DayRecord? {
        RecordStats.todayRecord(accountId, records: records)
    }


    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(account?.displayName ?? "账号")
                        .font(.system(size: 38, weight: .bold))
                    if let id = account?.config.session.heyboxId, !id.isEmpty {
                        // 列表里是遮过的 id，完整值只在这里给。
                        Text("ID \(id)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 4)

                if state.accountStatus[accountId] == .expired {
                    expiredCard
                }

                coinCard

                VStack(alignment: .leading, spacing: 10) {
                    GroupLabel("每日任务")
                        .padding(.horizontal, 4)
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

                if fromToday {
                    Button {
                        state.accountPath = [.heybox(accountId)]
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
            if fromToday {
                ToolbarItem(placement: .topBarTrailing) {
                    // 不自带底色，交给系统 toolbar 的玻璃胶囊，避免白底套玻璃的双层观感。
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
                    .disabled(running || account == nil)
                }
            }
        }
        .onAppear {
            load()
            Task {
                if let account { await TodayRefresher.refresh(state, account: account) }
            }
        }
        .onChange(of: state.recordVersion) { _ in records = RecordStore.all() }
        .errorAlert($errorText)
        .noticeAlert($notice)
        .refreshable {
            guard let account else { return }
            let work = Task {
                await TodayRefresher.refresh(state, account: account)
                load()
            }
            await work.value
        }
        .sheet(isPresented: $showRelogin) {
            NavigationStack {
                AddAccountLoginView(
                    platform: .heybox,
                    method: .sms,
                    onFinished: { name in
                        showRelogin = false
                        notice = ViewNotice(title: "已重新登录",
                                            message: "\(name) 的登录凭据已更新。")
                        load()
                        Task { await refreshAfterRelogin() }
                    },
                    reloginId: accountId
                )
            }
        }
        .toolbar(.hidden, for: .tabBar)
    }

    // MARK: - 单账号执行（只有从今天页进来才有按钮）

    private func run() {
        guard let account else { return }
        running = true
        message = nil
        notice = nil
        stepPhases.prepareSteps(account.id, slots: TaskKind.allCases.map(\.rawValue))
        let phases = stepPhases
        Task { @MainActor in
            let outcome = await CheckinService.run(accountId: account.id) { step in
                Task { @MainActor in
                    phases.setStep(account.id, slot: step.kind.rawValue, status: step.status)
                }
            }
            if outcome.offline {
                // 断网：不是失败，不写记录，也不去刷服务端（刷了只会再失败一次）。
                // 用户主动点的执行，命中就弹窗（不占自动入口的配额），别只留一行小字。
                if OfflinePrompt.needsAlertForUserAction() {
                    notice = ViewNotice(title: "网络未连接", message: NetworkGate.offlineSingleText)
                } else {
                    message = outcome.message
                }
                running = false
                return
            }
            RecordStore.merge(outcome: outcome, account: account.id)
            records = RecordStore.all()
            state.recordVersion += 1
            await TodayRefresher.refresh(state, account: account)
            if outcome.skipped {
                // 别处正在跑这个号：不是失败，摘要在页面里说一句就够。
                message = outcome.message
            } else if outcome.ok {
                message = outcome.message
            } else {
                message = nil
                errorText = outcome.message
            }
            running = false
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
                let phase = stepPhases.stepPhase(accountId, slot: kind.rawValue)
                let done = state.isDone(kind, account: accountId)
                HStack(spacing: 8) {
                    Text(kind.title)

                    Spacer()

                    TaskStateMark(phase: phase,
                                  done: done,
                                  enabled: isEnabled(kind))
                        .padding(.trailing, editable ? 6 : 0)

                    // 「账号」页进来的可以开关；首页进来的只读。
                    if editable {
                        if kind == .sign {
                            // 签到是每日必做项，不让关：就是一个普通开关停在开的位置，
                            // 禁用后系统会自动变灰，不用额外挂锁。
                            Toggle("", isOn: .constant(true))
                                .labelsHidden()
                                .tint(Color(.systemGray3))
                                .disabled(true)
                        } else {
                            Toggle("", isOn: Binding(
                                get: { isEnabled(kind) },
                                set: { value in
                                    TaskPrefs.setEnabled(kind, account: accountId, value)
                                    enabledRaw = Self.enabledSet(accountId)
                                    // 今天页的任务分母也读这份开关，推一下让它重算（纯本地，不联网）。
                                    state.recordVersion += 1
                                }
                            ))
                            .labelsHidden()
                            .tint(.orange)
                        }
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

    // MARK: - 动作

    private func load() {
        account = AccountStore.find(accountId)
        records = RecordStore.all()
        enabledRaw = Self.enabledSet(accountId)
    }

    /// 签到是必做项，永远算开启；其余读用户开关。
    private func isEnabled(_ kind: TaskKind) -> Bool {
        kind == .sign || enabledRaw.contains(kind.rawValue)
    }

    private static func enabledSet(_ accountId: String) -> Set<String> {
        Set(TaskKind.allCases.filter { TaskPrefs.isEnabled($0, account: accountId) }.map(\.rawValue))
    }

    /// 登录过期时摆一张说明卡 + 一个「重新登录」，别让用户被赶去「添加账号」重加一遍。
    private var expiredCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Text("登录已过期")
                    .font(.subheadline.weight(.semibold))
            }
            Text("小黑盒的凭据失效了，签到会一直失败。重新登录一次就能恢复，备注名和任务开关都不会动。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                showRelogin = true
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
        .padding(14)
        .background(Color.orange.opacity(0.10))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.orange.opacity(0.28), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// 重登完立即验一次登录态，别让界面还挂着「已过期」。
    private func refreshAfterRelogin() async {
        guard let fresh = AccountStore.find(accountId) else { return }
        reloginChecking = true
        defer { reloginChecking = false }
        let status = await AccountProbe.check(fresh.config)
        state.accountStatus[accountId] = status
        load()
        if case let .failed(reason) = status {
            errorText = "登录已经写进去了，但校验没通过：\(reason)"
        }
    }

}
