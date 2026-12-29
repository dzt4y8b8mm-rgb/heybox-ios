import SwiftUI

/// 「账号」页：多账号列表、在线状态（绿点正常 / 灰点掉线）、切换、改名、删除、新增。
@MainActor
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
    /// 改备注 / 启停 / 移除这类写入失败时弹一次，说清「没保存上、原数据没动」。
    @State private var storeError: String?
    /// 小黑盒账号启停后的页面内提示（原来写在没人读的 AppState 里，用户看不到）。
    @State private var toggleNotice: String?

    var body: some View {
        NavigationStack(path: $state.accountPath) {
            List {
                if let toggleNotice {
                    Section {
                        Text(toggleNotice)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if accounts.isEmpty && platformAccounts.isEmpty {
                    emptyState
                } else {
                    Section {
                        ForEach(accounts) { account in
                            row(account)
                        }
                    } header: {
                        PlatformSectionTitle(platform: .heybox, detail: heyboxDetail)
                    }

                }

                ForEach(otherPlatforms, id: \.self) { kind in
                    Section {
                        ForEach(platformAccounts.filter { $0.platform == kind }) { account in
                            NavigationLink(value: AccountRoute.platform(account.id)) {
                                platformRow(account)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    if !PlatformAccountStore.remove(account.id) { storeError = Self.storeFailedText }
                                    PlatformTaskPrefs.remove(account.id)
                                    ManualActionStore.clearAll(account: account.id)
                                    TaskPauseStore.clearAll(account: account.id)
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
                                    if !PlatformAccountStore.setEnabled(account.id, !account.enabled) {
                                        storeError = Self.storeFailedText
                                    }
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
                    }
                }
            }
            .navigationTitle("账号")
            .navigationDestination(for: AccountRoute.self) { route in
                switch route {
                case .heybox(let id):
                    AccountDetailView(accountId: id, editable: true)
                case .platform(let id):
                    PlatformDetailView(accountId: id, editable: true)
                }
            }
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
                        var ok = false
                        switch target {
                        case .heybox(let account):
                            ok = AccountStore.rename(account.id, alias: renameText)
                        case .platform(let account):
                            ok = PlatformAccountStore.rename(account.id, renameText)
                        }
                        if !ok { storeError = Self.storeFailedText }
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
                        if !AccountStore.remove(target.id) { storeError = Self.storeFailedText }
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
                Text(Copy.added(addedName ?? ""))
            }
            .errorAlert($storeError)
        }
    }

    /// 改备注 / 启停 / 移除写不进钥匙串时的统一提示。
    static let storeFailedText = "钥匙串写入失败，这次改动没保存上。原来的数据没被动过，可以再试一次。" 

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
                    if !account.subtitle.isEmpty {
                        Text(account.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("·").font(.caption).foregroundStyle(.secondary)
                    }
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
        if !AccountStore.setEnabled(account.id, !account.enabled) { storeError = Self.storeFailedText }
        reload()
        state.accountVersion += 1
        toggleNotice = account.enabled
            ? "\(account.displayName) 已停止参与签到任务"
            : "\(account.displayName) 已设为参与签到任务"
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
            let previous = state.platformStatus[account.id]
            state.platformStatus[account.id] = .checking
            let status = await PlatformCheckinService.status(account)
            // 账号正忙时 status 返回 .checking：别拿它覆盖，恢复原状态。
            if status != .checking {
                state.platformStatus[account.id] = status
            } else {
                state.platformStatus[account.id] = previous
            }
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
            message: "小黑盒用手机号验证码；哔哩哔哩用扫码或网页登录；米游社、库街区用网页登录。",
            actionTitle: "添加账号"
        ) {
            showAdd = true
        }
        .listRowBackground(Color.clear)
    }

    private func row(_ account: StoredAccount) -> some View {
        let status = state.accountStatus[account.id] ?? .unknown

        return NavigationLink(value: AccountRoute.heybox(account.id)) {
            HStack(spacing: 12) {
                statusDot(status)

                // 和其它平台的行保持同一套外观：状态点 + 平台图标 + 名字 + 平台标签 + 状态。
                PlatformBadge(platform: .heybox, size: 30)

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
                        if !account.subtitle.isEmpty {
                            Text(account.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("·").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(status.label)
                            .font(.caption)
                            .foregroundStyle(status.isOnline ? .green : .secondary)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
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
