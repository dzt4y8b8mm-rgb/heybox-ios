import SwiftUI

/// 账号二级页：H 币与经验、每日四件（任务开关）。
///
/// 从「账号」页点进去时可以逐项开关任务（`editable = true`）；
/// 从首页（今天）点进去只读，只看状态，避免误触。
@MainActor
struct AccountDetailView: View {

    let accountId: String
    var editable: Bool = false

    @EnvironmentObject private var state: AppState

    @State private var account: StoredAccount?
    @State private var records: [DayRecord] = []
    /// 四个开关的状态放 @State：UserDefaults 不可观察，只实时读它不会触发重绘。
    @State private var enabledRaw: Set<String> = []
    @State private var message: String?
    /// 重新登录（过期账号）
    @State private var showRelogin = false
    @State private var reloginNote: String?
    @State private var reloginChecking = false
    /// 执行失败走弹窗；成功的摘要仍留在页面里。
    @State private var errorText: String?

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
        }
        .onAppear {
            load()
            Task {
                if let account { await TodayRefresher.refresh(state, account: account) }
            }
        }
        .onChange(of: state.recordVersion) { _ in records = RecordStore.all() }
        .errorAlert($errorText)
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
                        reloginNote = "\(name) 的登录凭据已更新。"
                        load()
                        Task { await refreshAfterRelogin() }
                    },
                    reloginId: accountId
                )
            }
        }
        .alert("已重新登录", isPresented: Binding(
            get: { reloginNote != nil },
            set: { if !$0 { reloginNote = nil } }
        )) {
            Button("好") { reloginNote = nil }
        } message: {
            Text(reloginNote ?? "")
        }
        .toolbar(.hidden, for: .tabBar)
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
