import SwiftUI
import WebKit

/// 通用网页登录：打开官方登录页，用户自己输账号密码 / 过验证码，
/// App 盯着 WKWebView 的 Cookie，凑齐必需字段就把凭据交回来。
///
/// 为什么不用接口拼表单：米游社的网页登录要过滑块 / 短信验证，客户端自己造请求必被风控拒掉。
///
/// 每次打开都用「不落盘」的新会话：网页上勾了「保持登录」也存不下来。
/// 否则下次加第二个账号时，页面会直接带着上一次的登录态进来，自动登成老账号，
/// 用户连输另一个号的机会都没有。
final class WebLoginSession: ObservableObject {
    let store = WKWebsiteDataStore.nonPersistent()
    lazy var configuration: WKWebViewConfiguration = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        return config
    }()

    /// 只取目标域名下的 cookie，避免把别的站点的东西一起带走。
    ///
    /// 按 `domains` 的顺序取，**靠前的域优先**：登录域上常留着登录中途的同名临时 Cookie
    /// （贴吧的 BDUSS 就出现过），拿它去调接口会被判成「未登录」——网页里明明已经登上了。
    /// 上游 e6a4220 的 audit 修的就是这个，这里对齐。
    func readCookies(domains: [String]) async -> [String: String] {
        await withCheckedContinuation { continuation in
            store.httpCookieStore.getAllCookies { list in
                var out: [String: String] = [:]
                for domain in domains {
                    for cookie in list where WebCookieDomain.matches(cookieDomain: cookie.domain, target: domain) {
                        guard !cookie.value.isEmpty else { continue }
                        // 已经在更靠前的域里取到同名值，就不覆盖。
                        if out[cookie.name] == nil { out[cookie.name] = cookie.value }
                    }
                }
                continuation.resume(returning: out)
            }
        }
    }
}

/// cookie 域名的匹配规则。
///
/// 以前是 `cookie.domain.contains(domain)`——只认「cookie 的域包含我们查的子域」这一个方向，
/// 于是落在**父域**上的 cookie 全被丢掉。vivo 的会话凭据 `refresh_token` 就写在 `.vivo.com.cn` 上，
/// `".vivo.com.cn".contains("bbs.vivo.com.cn")` 是 false，凭据一条都读不到，
/// 登录完成后只剩 bbs 自己下发的 CSRF，服务端判未登录，界面就永远停在「正在读账号信息」。
///
/// 现在三个方向都认：同域、父域（目标以 `.cookie域` 结尾）、子域。
/// 注意不能靠 `contains` 兜底跨站：`vvivo.com.cn` 不能命中 `bbs.vivo.com.cn`。
enum WebCookieDomain {

    static func normalized(_ domain: String) -> String {
        let lowered = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.hasPrefix(".") ? String(lowered.dropFirst()) : lowered
    }

    static func matches(cookieDomain: String, target: String) -> Bool {
        let cookie = normalized(cookieDomain)
        let want = normalized(target)
        guard !cookie.isEmpty, !want.isEmpty else { return false }
        if cookie == want { return true }
        // 父域：cookie 在上级域上（`.vivo.com.cn` → 目标 `bbs.vivo.com.cn`）
        if want.hasSuffix("." + cookie) { return true }
        // 子域：cookie 在更具体的主机上（目标 `163.com` → cookie `music.163.com`）
        if cookie.hasSuffix("." + want) { return true }
        return false
    }
}

/// 从登录后落地的 URL 里取账号 id。
///
/// vivo 的回调落在 `https://bbs.vivo.com.cn/newbbs?openid=<uid>`，而它 `auth/auth` 返回的账号 id
/// 正是 `openId`——所以账号 id 有两条来源。原来只用服务端解析这一条，服务端不认就彻底卡死。
enum WebLoginURL {

    static func accountId(url: URL?, keys: [String]) -> String? {
        guard let url, !keys.isEmpty, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            return nil
        }
        for key in keys {
            if let value = items.first(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame })?.value,
               !value.trimmingCharacters(in: .whitespaces).isEmpty {
                return value.trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}

/// 网页登录的凭据草稿。
///
/// 用户登录到一半把页关掉（真机上 vivo 就卡在那儿，只能关），`WKWebsiteDataStore.nonPersistent()`
/// 的会话一关就清空，凭据全丢，手机号+验证码得重来一遍。所以关闭时把**已经读到**的 cookie
/// 按平台隔离写进钥匙串，下次进同一个平台的登录页给一个「用上次的凭据继续」的出口。
/// 只存凭据本身，不进日志；写入账号成功后立刻删掉。
enum WebLoginDraft {

    static func key(_ platform: PlatformKind) -> String { "weblogin.draft.\(platform.rawValue)" }

    static func load(_ platform: PlatformKind) -> [String: String] {
        guard let raw = KeychainStore.read(account: key(platform)),
              let data = raw.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    static func save(_ cookies: [String: String], _ platform: PlatformKind) {
        guard !cookies.isEmpty, let data = try? JSONEncoder().encode(cookies) else { return }
        _ = KeychainStore.write(String(decoding: data, as: UTF8.self), account: key(platform))
    }

    static func clear(_ platform: PlatformKind) {
        _ = KeychainStore.delete(account: key(platform))
    }
}

/// 写入前的拦截提示。两种：号已在列表里、重登却登成了另一个号。
struct CommitPrompt: Identifiable, Equatable {
    enum Kind: Equatable {
        case alreadyAdded
        /// 重登时登成了另一个号：**写入之前**问一句，用户不确认就不写。
        case otherAccount
        /// 同上，但那条路（小黑盒短信）登录成功时凭据已经落库，只能事后告知。
        case otherAccountAdded
    }
    let kind: Kind
    /// 完格式的 id，`平台:账号`。
    let accountId: String
    var id: String { "\(kind)-\(accountId)" }

    /// 文案里只露账号那一段，别把 `sonkwo:` 这种前缀摊给用户看。
    var displayId: String {
        if let colon = accountId.firstIndex(of: ":") {
            return String(accountId[accountId.index(after: colon)...])
        }
        return accountId
    }

    var title: String {
        switch kind {
        case .alreadyAdded: return "这个账号已经添加过了"
        case .otherAccount, .otherAccountAdded: return "你登的是另一个账号"
        }
    }

    var message: String {
        switch kind {
        case .alreadyAdded:
            return "ID \(displayId) 已经在账号列表里，不会重复添加。要加别的号，关掉后重新点一次登录。"
        case .otherAccount:
            return "ID \(displayId) 和你刚点的「重新登录」不是同一个号。要把它加进账号列表吗？不想加就点取消，这条不会留下。"
        case .otherAccountAdded:
            return "ID \(displayId) 和你刚点的「重新登录」不是同一个号，它已经加进账号列表了，原来那个号没被动过。下次重登记得用原来那个号登录。"
        }
    }
}

struct WebLoginSheet: View {

    let platform: PlatformKind
    let startURL: URL
    /// 这些 cookie 名里至少要有一个出现，才算登录成功（ltoken 和 ltoken_v2 二选一）。
    let requiredCookieKeys: [String]
    /// 账号 id 从哪几个 cookie 里取。
    let accountIdKeys: [String]
    let cookieDomains: [String]
    /// 顶部那行提示的自定义文案；不传用默认那句。
    var initialHint: String? = nil
    /// 用桌面 UA 打开。网易云的登录表单只挂在 PC 版 `/login` 上（手机 UA 会 302 到
    /// `y.music.163.com/m/login` 那个纯 JS 页面，常常一片空白）；杉果手机 UA 会跳 `/mobile/`；
    /// 微博手机 UA 直接进 visitor。这些平台用桌面 UA 才看得到真正的登录框。
    var useDesktopUA: Bool = false
    /// 账号 id 的自定义算法：贴吧这类凭据本身就是密码的，必须哈希后再当 id。
    /// 放在 onSuccess 之前，尾随闭包才会稳定绑到 onSuccess。
    var accountIdBuilder: (([String: String]) -> String?)? = nil
    /// 凭据齐了之后再问一句服务端「这真的是登录态吗」。
    /// 微博这类站会给访客也发一张同名 `SUB`，只看 cookie 名会把访客当登录，一进页面就"自动登录成功"。
    var verify: (([String: String]) async -> Bool)? = nil
    /// 账号 id 不在 cookie 里的平台（vivo 的 uid 要问 `auth/auth`）：凭据齐了之后调一次服务端解析。
    /// 返回 nil 表示还没读到（页面可能刚跳转完），这里继续等，不写死账号。
    var resolve: (([String: String]) async -> (accountId: String, name: String?)?)? = nil
    /// 解析失败时给一句话的原因（vivo 用它把 `.expired` 与「服务异常」分开）。
    /// 原来是吞进一个 nil，界面只能说「稍等一下」，用户和我都不知道卡在哪。
    var diagnose: (([String: String]) async -> String?)? = nil
    /// 从登录后落地的 URL 里取账号 id 的 query 键名（vivo 用 `openid`）。
    /// 服务端解析读不到 id 时，这里还有第二条路，不至于彻底卡死。
    var urlAccountIdKeys: [String] = []
    /// 「登录凭据到了没有」的自定义判定，传了它就优先于 `requiredCookieKeys`。
    /// OPPO 商城的会话 Cookie 名没有公开核实过（上游只用主域 Cookie 集合指纹判「登录页变了」），
    /// 不能猜 Cookie 名：只认 `credentialDomains`（默认看 `cookieDomains` 全部）上读到的 Cookie。
    var credentialCheck: (([String: String]) -> Bool)? = nil
    /// `credentialCheck` 判定时只看这些域的 Cookie（不传就看 `cookieDomains` 全部）。
    /// OPPO 商城传主域 `hd.opposhop.cn`：`id.oppo.com` 未登录时也下发匿名 Cookie，不算登录。
    var credentialDomains: [String]? = nil
    /// 把 WKWebView 的布局视口钉成桌面宽度（CSS px）。OPPO 商城登录页是响应式的：
    /// 只换 UA 字符串仍按视口宽度出手机版，照上游 `desktopViewportWidth = 1200` 在页面
    /// 加载完后改写 viewport meta，再用 initial-scale 把整页缩进屏幕。
    var desktopViewportWidth: Int? = nil
    /// 从账号详情页「重新登录」进来时带上目标账号的 id（`平台:账号`）：
    /// 同一个号登回来是**刷新凭据**，不是重复添加，不能弹「已经添加过了」。
    var reloginId: String? = nil
    let onSuccess: ([String: String], String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var hint = "登录成功自动跳回；卡住 15 秒会出现「用当前凭据直接完成」"
    @State private var found = false
    /// 单一异步轮询任务：上一轮 check 结束才睡下一秒，不会因为 check 超过 1 秒而重叠。
    @State private var probeTask: Task<Void, Never>?
    @StateObject private var session = WebLoginSession()
    /// 写完之前的拦截提示：号已经在列表里，或者重登时登成了另一个号。
    @State private var prompt: CommitPrompt?
    /// 等用户在「你登的是另一个账号」弹窗里点确认的那份凭据。
    @State private var pendingCookies: [String: String]?
    /// 手工粘贴 Cookie：网页登录被风控卡住时的备用入口，上游也留了这条路。
    @State private var showPaste = false
    /// 上次问服务端「这真的是登录态吗」的时间与结果，用于节流。
    @State private var lastVerifyAt = Date.distantPast
    @State private var verifyPassed = false
    /// 服务端解析出来的账号（vivo 这类 id 不在 cookie 里的平台）。
    @State private var lastResolveAt = Date.distantPast
    @State private var resolvedProfile: (accountId: String, name: String?)?
    /// 登录后落地的 URL（`didFinish` 最后一条），用来兜底取账号 id。
    @State private var landedURL: URL?
    /// 第一次读到完整凭据的时间：解析卡住超过 15 秒就出「手动完成」入口。
    @State private var credentialSince: Date?
    /// 判定停滞：凭据齐了但服务端一直不认。
    @State private var stalled = false
    /// 停滞原因（给用户看的那句）。
    @State private var stalledReason: String?
    /// 手动完成前的软检查：正在确认、被拦下的原因、被拦下时待写入的凭据。
    @State private var manualChecking = false
    @State private var manualBlockedReason: String?
    @State private var showManualBlocked = false
    @State private var pendingManualId: String?
    @State private var pendingManualCookies: [String: String] = [:]
    /// 上次没写完就关掉时留在钥匙串里的凭据草稿。
    @State private var draft: [String: String] = [:]
    @State private var lastLogAt = Date.distantPast
    @State private var stalledReasonAt: Date?
    /// 最近一次读到的凭据：用户点「用当前凭据直接完成」时用它写账号。
    @State private var lastCookies: [String: String] = [:]
    /// 最近的凭据是不是已经过了「登录凭据」这一关（`credentialCheck` 平台存草稿用：
    /// 只打开过登录页、主域还没下发会话时，读到的匿名 Cookie 不算，不存草稿）。
    @State private var credentialReadyEver = false
    @State private var pasteText = ""
    @State private var pasteError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        // 停滞时不再转圈：一直转会让用户以为还在处理，就在那儿干等。
                        if stalled {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        } else {
                            ProgressView().controlSize(.mini)
                        }
                        Text(hint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                        Spacer(minLength: 0)
                    }
                    if stalled, manualId != nil {
                        Button(manualChecking ? "正在确认凭据…" : "用当前凭据直接完成") {
                            Task { await manualComplete() }
                        }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.borderless)
                        .disabled(manualChecking)
                    }
                    if !draft.isEmpty {
                        Button("用上次的凭据继续（\(draft.count) 个）") {
                            Task { await resumeDraft() }
                        }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.borderless)
                        .disabled(manualChecking)
                    }
                }
                .alert("凭据可能不完整，仍要写入吗", isPresented: $showManualBlocked) {
                    Button("仍要写入") { forceCommitPending() }
                    Button("再等等", role: .cancel) { clearPendingManual() }
                } message: {
                    Text("\(platform.label) 那边的回复是：\(manualBlockedReason ?? "未知原因")。现在写进去，签到可能会提示登录过期；到时候到这个账号的详情页点一次「重新登录」就行，不用删掉重加。")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground))

                WebView(
                    url: startURL,
                    configuration: session.configuration,
                    desktop: useDesktopUA,
                    desktopViewportWidth: desktopViewportWidth
                ) { url in
                    landedURL = url
                }
                    .ignoresSafeArea(edges: .bottom)
            }
            .navigationTitle("登录\(platform.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("粘贴 Cookie") {
                        pasteError = nil
                        showPaste = true
                    }
                }
            }
            .onAppear {
                if let initialHint { hint = initialHint }
                loadDraft()
                startProbe()
            }
            .onDisappear {
                probeTask?.cancel()
                saveDraftIfNeeded()
            }
            .sheet(isPresented: $showPaste) { pasteSheet }
            .alert(prompt?.title ?? "", isPresented: Binding(
                get: { prompt != nil },
                set: { if !$0 { prompt = nil; pendingCookies = nil } }
            )) {
                if prompt?.kind == .otherAccount {
                    Button("新增这个账号") {
                        let id = prompt?.accountId ?? ""
                        let cookies = pendingCookies ?? [:]
                        prompt = nil
                        pendingCookies = nil
                        finish(cookies: cookies, accountId: id)
                    }
                    Button("取消", role: .cancel) {
                        prompt = nil
                        pendingCookies = nil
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

    /// 粘贴面板：接受 `k=v; k=v` 或每行一个，多余字符自动忽略。
    private var pasteSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(pasteHint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                TextEditor(text: $pasteText)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(minHeight: 150)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color(uiColor: .separator), lineWidth: 1)
                    )

                if let pasteError {
                    Text(pasteError).font(.footnote).foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .navigationTitle("粘贴 Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showPaste = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") { applyPaste() }
                }
            }
        }
    }

    private var pasteHint: String {
        if requiredCookieKeys.isEmpty {
            return "在浏览器里登录 \(platform.label)，把登录后的 Cookie 整段复制进来。"
        }
        return "在浏览器里登录 \(platform.label)，把 Cookie 整段复制进来。至少要有 \(requiredCookieKeys.joined(separator: " / "))。"
    }

    /// 这堆 Cookie 里有没有「登录凭据」：默认看 `requiredCookieKeys` 里至少一枚在，
    /// 传了 `credentialCheck` 就按它判（OPPO 商城不猜 Cookie 名）。
    private func credentialPresent(in cookies: [String: String]) -> Bool {
        if let credentialCheck { return credentialCheck(cookies) }
        return requiredCookieKeys.contains { !(cookies[$0] ?? "").isEmpty }
    }

    /// 登录凭据到没到（异步版）：传了 `credentialCheck` 就只看 `credentialDomains` 上的 Cookie——
    /// `id.oppo.com` 未登录时也会发匿名 Cookie，拿它当登录态会在登录页刚打开就误报「凭据有了」。
    private func credentialReady(cookies: [String: String]) async -> Bool {
        guard let credentialCheck else { return credentialPresent(in: cookies) }
        let domains = credentialDomains ?? cookieDomains
        let scoped: [String: String]
        if domains == cookieDomains {
            scoped = cookies
        } else {
            scoped = await session.readCookies(domains: domains)
        }
        return credentialCheck(scoped)
    }

    private func applyPaste() {
        let cookies = Self.parseCookies(pasteText)
        guard credentialPresent(in: cookies) else {
            pasteError = requiredCookieKeys.isEmpty
                ? "没找到可用的登录 Cookie，检查一下是不是复制全了。"
                : "没找到 \(requiredCookieKeys.joined(separator: " / "))，检查一下是不是复制全了。"
            return
        }
        if let resolve {
            Task {
                if let profile = await resolve(cookies) {
                    showPaste = false
                    commit(cookies: cookies, accountId: profile.accountId)
                } else {
                    pasteError = "凭据有了，但还没读到账号信息，确认已登录且网络正常后再试。"
                }
            }
            return
        }
        let derived = accountIdBuilder?(cookies) ?? cookies.accountId(accountIdKeys)
        guard let accountId = derived, !accountId.isEmpty else {
            pasteError = "凭据有了，但算不出账号 id，检查是否漏了 \(accountIdKeys.joined(separator: " / "))。"
            return
        }
        showPaste = false
        commit(cookies: cookies, accountId: accountId)
    }

    /// `a=1; b=2` 与逐行 `a=1` 两种写法都吃，值里带 `=` 也不截断。
    static func parseCookies(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for chunk in text.split(whereSeparator: { $0 == ";" || $0 == "\n" }) {
            let line = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, let index = line.firstIndex(of: "=") else { continue }
            let name = String(line[line.startIndex..<index]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: index)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty else { continue }
            out[name] = value
        }
        return out
    }

    private func startProbe() {
        probeTask?.cancel()
        probeTask = Task { @MainActor in
            while !Task.isCancelled && !found {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, !found else { return }
                await check()
            }
        }
    }

    private func check() async {
        guard !found else { return }
        let cookies = await session.readCookies(domains: cookieDomains)
        guard !found else { return }
        if !cookies.isEmpty { lastCookies = cookies }
        logProgress(cookies: cookies, stage: "读 cookie")
        guard !cookies.isEmpty else {
            // 以前这里是静默 return，真机上就看不出「根本没读到目标域的 cookie」。
            logProgress(cookies: cookies, stage: "目标域下一条 cookie 都没有（可能还停在登录前，或凭据落在父域）")
            return
        }
        let ready = await credentialReady(cookies: cookies)
        guard !found else { return }
        if ready { credentialReadyEver = true }
        guard ready else {
            let stage: String
            if requiredCookieKeys.isEmpty {
                let domain = credentialDomains?.joined(separator: "/") ?? "目标域"
                stage = "cookie 有了，但主域 \(domain) 上还没读到登录会话"
            } else {
                stage = "cookie 有了，但 \(requiredCookieKeys.joined(separator: "/")) 都不在里面"
            }
            logProgress(cookies: cookies, stage: stage)
            return
        }
        if credentialSince == nil { credentialSince = Date() }

        // 有 cookie 不等于登录：微博给访客也会发 SUB，必须让服务端点头。
        // 校验要打一次接口，所以 3 秒最多问一次，别每秒都打。
        if let verify {
            let now = Date()
            if now.timeIntervalSince(lastVerifyAt) >= 3 {
                lastVerifyAt = now
                verifyPassed = await verify(cookies)
                guard !found else { return }
                logProgress(cookies: cookies, stage: "服务端校验 \(verifyPassed ? "通过" : "不通过")")
            }
            guard verifyPassed else {
                setHint("读到了凭据，但服务端不认——可能还是访客态，请在这个页面真正登录一次")
                return
            }
        }
        var derived = accountIdBuilder?(cookies) ?? cookies.accountId(accountIdKeys)
        // 账号 id 只能问服务端的平台（vivo）：解析出来之前不写账号，免得存进一条无主凭据。
        if let resolve {
            let now = Date()
            if now.timeIntervalSince(lastResolveAt) >= 3 {
                lastResolveAt = now
                resolvedProfile = await resolve(cookies)
                guard !found else { return }
            }
            guard let profile = resolvedProfile else {
                // 解析失败不再只说「稍等一下」：把原因问出来（vivo 会区分未登录 / 请求太频繁 / 服务异常）。
                let reason = await diagnoseReason(cookies)
                logProgress(cookies: cookies, stage: "服务端解析没成：\(reason ?? "没有原因")")
                markStalledIfNeeded(reason: reason)
                if stalled {
                    setHint("读到了凭据，但 \(platform.label) 没认（\(reason ?? "原因未知")）。可以点「用当前凭据直接完成」，或关掉重来。")
                } else {
                    setHint("已经登录上了，正在读账号信息，稍等一下")
                }
                return
            }
            derived = profile.accountId
        }
        guard let accountId = derived, !accountId.isEmpty else {
            // 最后一条兜底：vivo 回落的 URL 上带着 openid，直接用它。
            if let fromURL = WebLoginURL.accountId(url: landedURL, keys: urlAccountIdKeys) {
                logProgress(cookies: cookies, stage: "cookie 里没有 id，改用落地 URL 上的 \(urlAccountIdKeys.joined(separator: "/"))")
                commit(cookies: cookies, accountId: fromURL)
                return
            }
            setHint("已读到登录凭据，但还缺账号 id，稍等一下")
            return
        }
        commit(cookies: cookies, accountId: accountId)
    }

    /// 手动完成可用的账号 id：服务端解析出来的优先，其次登录后落地 URL 上的 openid。
    private var manualId: String? {
        if let resolvedProfile { return resolvedProfile.accountId }
        return WebLoginURL.accountId(url: landedURL, keys: urlAccountIdKeys)
    }

    /// 问一次「为什么解析不出来」，3 秒节流。
    private func diagnoseReason(_ cookies: [String: String]) async -> String? {
        guard let diagnose else { return nil }
        let now = Date()
        if now.timeIntervalSince(stalledReasonAt ?? .distantPast) >= 3 {
            stalledReasonAt = now
            stalledReason = await diagnose(cookies)
        }
        return stalledReason
    }

    /// 凭据齐了 15 秒还解析不出来就算停滞，给用户一个出口。
    private func markStalledIfNeeded(reason: String?) {
        guard let since = credentialSince else { return }
        guard Date().timeIntervalSince(since) >= 15 else { return }
        guard !stalled else { return }
        stalled = true
        LogStore.warn("weblogin", "\(platform.label) 登录判定停滞：凭据已读到，解析 15 秒未成功（\(reason ?? "无原因")）")
    }

    /// 用户点「用当前凭据直接完成」：不再等服务端解析，按已有 id 写入。
    ///
    /// 写入前做一次**软检查**（打一次 `auth/auth`）：通了直接写；不通把原因告诉用户，
    /// 但仍给「仍要写入」的出路——解析失败也可能是限流，硬拦会把出口堵死。
    private func manualComplete() async {
        guard let id = manualId else { return }
        let source = resolvedProfile != nil ? "服务端解析" : "落地 URL"
        LogStore.warn("weblogin", "\(platform.label) 用户选择用当前凭据直接完成，id 来源=\(source)")
        await softCheckThenCommit(cookies: lastCookies, accountId: id, source: "手动完成")
    }

    /// 用上次关掉时留在钥匙串里的草稿继续。
    private func resumeDraft() async {
        guard let id = resolvedProfile?.accountId
            ?? WebLoginURL.accountId(url: landedURL, keys: urlAccountIdKeys)
            ?? draft.accountId(accountIdKeys) else {
            setHint("草稿里的凭据还在，但里面没有账号 id，得重新登录一次")
            return
        }
        LogStore.info("weblogin", "\(platform.label) 用户选择用草稿继续，草稿 \(draft.count) 个 cookie")
        await softCheckThenCommit(cookies: draft, accountId: id, source: "凭据草稿")
    }

    /// 软检查 → 通过就写，不通过弹窗说明并留「仍要写入」。
    private func softCheckThenCommit(cookies: [String: String], accountId: String, source: String) async {
        guard !manualChecking else { return }
        manualChecking = true
        defer { manualChecking = false }
        if let diagnose {
            if let reason = await diagnose(cookies) {
                LogStore.warn("weblogin", "\(platform.label) 软检查没通过（\(source)）：\(reason)")
                manualBlockedReason = reason
                pendingManualId = accountId
                pendingManualCookies = cookies
                showManualBlocked = true
                return
            }
            LogStore.info("weblogin", "\(platform.label) 软检查通过（\(source)）")
        }
        commit(cookies: cookies, accountId: accountId)
    }

    private func forceCommitPending() {
        guard let id = pendingManualId else { return }
        LogStore.warn("weblogin", "\(platform.label) 用户知情后仍要写入（原因：\(manualBlockedReason ?? "未知")）")
        commit(cookies: pendingManualCookies, accountId: id)
        clearPendingManual()
    }

    private func clearPendingManual() {
        pendingManualId = nil
        pendingManualCookies = [:]
        manualBlockedReason = nil
    }

    /// 进页面时读上次的草稿：只有「确实读到过凭据」才留，缺 key 的一律当无效清掉。
    private func loadDraft() {
        let saved = WebLoginDraft.load(platform)
        guard !saved.isEmpty else { return }
        // 至少要有一枚我们认的凭据，否则这堆 cookie 没有续用价值。
        // credentialCheck 平台（OPPO 商城）只在过了主域检查后才存草稿，存下来的就是有效的。
        let hasCredential: Bool
        if credentialCheck != nil {
            hasCredential = true
        } else {
            hasCredential = requiredCookieKeys.contains(where: { !(saved[$0] ?? "").isEmpty })
        }
        let hasAccountId = accountIdKeys.contains(where: { !(saved[$0] ?? "").isEmpty })
            || WebLoginURL.accountId(url: landedURL, keys: urlAccountIdKeys) != nil
        guard hasCredential || hasAccountId else {
            WebLoginDraft.clear(platform)
            return
        }
        draft = saved
        setHint("上次已经读到登录凭据，但页面被关掉了。可以点下面的「用上次的凭据继续」，或直接在网页里再登一次。")
    }

    /// 关页面时把已读到的凭据存进钥匙串草稿，别让用户白跑一遍验证码。
    private func saveDraftIfNeeded() {
        guard !found, !lastCookies.isEmpty else { return }
        if credentialCheck != nil {
            guard credentialReadyEver else { return }
        } else {
            guard credentialPresent(in: lastCookies) else { return }
        }
        WebLoginDraft.save(lastCookies, platform)
        LogStore.info("weblogin", "\(platform.label) 页面关闭，已存凭据草稿 \(lastCookies.count) 个")
    }

    /// 判定过程的日志：只记 cookie **名字**与数量，绝不记值。
    private func logProgress(cookies: [String: String], stage: String) {
        let now = Date()
        guard now.timeIntervalSince(lastLogAt) >= 3 else { return }
        lastLogAt = now
        let names = cookies.keys.sorted().joined(separator: ",")
        LogStore.info("weblogin", "\(platform.label) \(stage)｜cookie \(cookies.count) 个[\(names)]｜落地 \(LogStore.safePath(landedURL?.absoluteString ?? "-"))")
    }

    /// 轮询每秒跑一次，同样的提示不要反复赋值，免得界面闪。
    private func setHint(_ text: String) {
        if hint != text { hint = text }
    }

    /// 读到完整凭据后统一从这里写账号；网页轮询和粘贴 Cookie 两条路都走它。
    private func commit(cookies: [String: String], accountId: String) {
        // 轮询、粘贴、手动完成可能同时走到这里；只允许第一次生效。
        guard !found else { return }
        // 判重口径统一走 DuplicateCheck：三处入口（网页 / 扫码 / 小黑盒短信）必须一样，
        // 以前各写各的，重登同一个号就被拦下来了。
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
            probeTask?.cancel()
            LogStore.warn("weblogin", "\(platform.label) 账号 \(LogStore.maskId(accountId)) 已在列表里，跳过写入")
            hint = "这个账号已经添加过了"
            prompt = CommitPrompt(kind: .alreadyAdded, accountId: id)
            return
        case .otherAccount(let id):
            // 先别写，等用户在弹窗里点确认。凭据先留在内存里。
            probeTask?.cancel()
            LogStore.info("weblogin", "\(platform.label) 重登时登成了另一个号 \(LogStore.maskId(accountId))，等用户确认")
            hint = "你登的是另一个账号，等你确认"
            pendingCookies = cookies
            prompt = CommitPrompt(kind: .otherAccount, accountId: id)
            return
        case .proceed:
            break
        }
        finish(cookies: cookies, accountId: accountId)
    }

    /// 判定通过后真正交回凭据。
    private func finish(cookies: [String: String], accountId: String) {
        guard !found else { return }
        found = true
        probeTask?.cancel()
        // 账号写进去了，草稿就该清掉：留着等于把凭据多存一份，也让下次进页面多一个没用的入口。
        WebLoginDraft.clear(platform)
        LogStore.info("weblogin", "\(platform.label) 网页登录拿到 \(cookies.count) 个 cookie，账号 \(LogStore.maskId(accountId))")
        hint = "登录成功，正在写入账号"
        onSuccess(cookies, accountId)
        dismiss()
    }

}

extension Dictionary where Key == String, Value == String {
    /// 从 cookie 里挑第一个非空的 id 字段。
    func accountId(_ keys: [String]) -> String? {
        for key in keys {
            if let value = self[key], !value.isEmpty { return value }
        }
        return nil
    }
}

private struct WebView: UIViewRepresentable {

    let url: URL
    let configuration: WKWebViewConfiguration
    /// 桌面 UA：只给那些「手机 UA 下拿不到登录框」的平台用，默认还是手机 UA。
    var desktop: Bool = false
    /// 桌面视口宽度（CSS px）：响应式登录页只换 UA 仍按视口宽度出手机版，
    /// 照上游在页面加载完后改写 viewport meta 再缩进屏幕（OPPO 商城用）。
    var desktopViewportWidth: Int? = nil
    /// 每条页面加载完回调一次落地 URL：完成判定卡住时用它兜底取账号 id。
    var onNavigation: ((URL) -> Void)? = nil

    func makeUIView(context: Context) -> WKWebView {
        if desktopViewportWidth != nil {
            // 页面脚本跑之前就把「我是电脑浏览器」写好（上游 DESKTOP_USER_AGENT_JS 同款）：
            // 响应式登录页判移动端常看 navigator.userAgentData.mobile，WebKit 没这个 API，补一个。
            let script = WKUserScript(
                source: Self.desktopUserAgentJS,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
            configuration.userContentController.addUserScript(script)
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.customUserAgent = desktop
            ? "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
                + "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
            : "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        view.allowsBackForwardNavigationGestures = true
        view.navigationDelegate = context.coordinator
        context.coordinator.onNavigation = onNavigation
        context.coordinator.viewportWidth = desktopViewportWidth
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// 上游 `DESKTOP_USER_AGENT_JS`：让 `navigator.userAgentData` 看起来是桌面 Chrome。
    static let desktopUserAgentJS = """
    (function(){
      try {
        var brands = [
          {brand: 'Chromium', version: '120'},
          {brand: 'Google Chrome', version: '120'},
          {brand: 'Not:A-Brand', version: '8'}
        ];
        Object.defineProperty(Navigator.prototype, 'userAgentData', {
          configurable: true,
          get: function() {
            return {
              mobile: false,
              platform: 'Windows',
              brands: brands,
              getHighEntropyValues: function() {
                return Promise.resolve({
                  mobile: false,
                  platform: 'Windows',
                  platformVersion: '10.0.0',
                  architecture: 'x86',
                  bitness: '64',
                  model: '',
                  uaFullVersion: '120.0.0.0',
                  fullVersionList: brands,
                  wow64: false
                });
              }
            };
          }
        });
      } catch (e) {}
    })();
    """

    /// 上游页面加载完后的桌面视口脚本：把 viewport meta 改成桌面宽度，
    /// 用 initial-scale 把整页缩进屏幕，放开双指放大；只在内容真的变了时才写。
    static func viewportFitJS(_ width: Int) -> String {
        "(function(){var target=\(width);"
            + "function fit(){var m=document.querySelector('meta[name=viewport]');"
            + "if(!m){m=document.createElement('meta');m.setAttribute('name','viewport');"
            + "document.head.appendChild(m);}"
            + "var sw=(window.screen&&window.screen.width)||window.innerWidth||target;"
            + "var scale=Math.min(1,sw/target);"
            + "var want='width='+target+', initial-scale='+(Math.round(scale*1000)/1000)+"
            + "', maximum-scale=5.0, user-scalable=yes';"
            + "if((m.getAttribute('content')||'')!==want){m.setAttribute('content',want);}}"
            + "fit();if(!window.__hxVpTimer){window.__hxVpTimer=setInterval(fit,500);}"
            + "window.setTimeout(fit,300);})()"
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var onNavigation: ((URL) -> Void)?
        var viewportWidth: Int?

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let scheme = (navigationAction.request.url?.scheme ?? "").lowercased()
            let absolute = (navigationAction.request.url?.absoluteString ?? "").lowercased()
            // 微博这类站会拿 `weibo://` 唤起客户端做「已登录授权」，在 WebView 里等于跳过输账号。
            // 只放行 https 和 WebView 内部空白页 / blob；http 明文与唤起 App 的协议一律拦掉。
            let internalPage = (scheme == "about" && absolute == "about:blank") || scheme == "blob"
            guard scheme == "https" || internalPage else {
                LogStore.warn("weblogin", "拦掉非 https 跳转 \(scheme.isEmpty ? "(空)" : scheme)")
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            LogStore.info("weblogin", "页面加载完 \(LogStore.safePath(webView.url?.absoluteString ?? ""))")
            if let url = webView.url { onNavigation?(url) }
            if let width = viewportWidth {
                webView.evaluateJavaScript(WebView.viewportFitJS(width), completionHandler: nil)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            LogStore.warn("weblogin", "页面失败 \(error.localizedDescription)")
        }
    }
}
