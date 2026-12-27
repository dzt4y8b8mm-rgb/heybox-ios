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
                    for cookie in list where cookie.domain.contains(domain) {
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
    /// 从账号详情页「重新登录」进来时带上目标账号的 id（`平台:账号`）：
    /// 同一个号登回来是**刷新凭据**，不是重复添加，不能弹「已经添加过了」。
    var reloginId: String? = nil
    let onSuccess: ([String: String], String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var hint = "在下面这个页面登录，登录成功会自动带回来"
    @State private var found = false
    @State private var probe: Timer?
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
    @State private var pasteText = ""
    @State private var pasteError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground))

                WebView(url: startURL, configuration: session.configuration, desktop: useDesktopUA)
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
                startProbe()
            }
            .onDisappear { probe?.invalidate() }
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
                Text("在浏览器里登录 \(platform.label)，把 Cookie 整段复制进来。至少要有 \(requiredCookieKeys.joined(separator: " / "))。")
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

    private func applyPaste() {
        let cookies = Self.parseCookies(pasteText)
        guard requiredCookieKeys.contains(where: { !(cookies[$0] ?? "").isEmpty }) else {
            pasteError = "没找到 \(requiredCookieKeys.joined(separator: " / "))，检查一下是不是复制全了。"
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
        probe?.invalidate()
        probe = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            Task { await check() }
        }
    }

    private func check() async {
        guard !found else { return }
        let cookies = await session.readCookies(domains: cookieDomains)
        guard !cookies.isEmpty else { return }
        guard requiredCookieKeys.contains(where: { !(cookies[$0] ?? "").isEmpty }) else { return }

        // 有 cookie 不等于登录：微博给访客也会发 SUB，必须让服务端点头。
        // 校验要打一次接口，所以 3 秒最多问一次，别每秒都打。
        if let verify {
            let now = Date()
            if now.timeIntervalSince(lastVerifyAt) >= 3 {
                lastVerifyAt = now
                verifyPassed = await verify(cookies)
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
            }
            guard let profile = resolvedProfile else {
                setHint("已经登录上了，正在读账号信息，稍等一下")
                return
            }
            derived = profile.accountId
        }
        guard let accountId = derived, !accountId.isEmpty else {
            setHint("已读到登录凭据，但还缺账号 id，稍等一下")
            return
        }
        commit(cookies: cookies, accountId: accountId)
    }

    /// 轮询每秒跑一次，同样的提示不要反复赋值，免得界面闪。
    private func setHint(_ text: String) {
        if hint != text { hint = text }
    }

    /// 读到完整凭据后统一从这里写账号；网页轮询和粘贴 Cookie 两条路都走它。
    private func commit(cookies: [String: String], accountId: String) {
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
            probe?.invalidate()
            LogStore.warn("weblogin", "\(platform.label) 账号 \(LogStore.maskId(accountId)) 已在列表里，跳过写入")
            hint = "这个账号已经添加过了"
            prompt = CommitPrompt(kind: .alreadyAdded, accountId: id)
            return
        case .otherAccount(let id):
            // 先别写，等用户在弹窗里点确认。凭据先留在内存里。
            probe?.invalidate()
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
        found = true
        probe?.invalidate()
        LogStore.info("weblogin", "\(platform.label) 网页登录拿到 \(cookies.count) 个 cookie，账号 \(accountId)")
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

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.customUserAgent = desktop
            ? "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
                + "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
            : "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
                + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        view.allowsBackForwardNavigationGestures = true
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let scheme = (navigationAction.request.url?.scheme ?? "").lowercased()
            // 微博这类站会拿 `weibo://` 唤起客户端做「已登录授权」，在 WebView 里等于跳过输账号。
            // 只放行网页协议，剩下的一律拦掉。
            if !scheme.isEmpty, scheme != "http", scheme != "https", scheme != "about", scheme != "blob" {
                LogStore.warn("weblogin", "拦掉唤起 App 的跳转 \(scheme)")
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            LogStore.info("weblogin", "页面加载完 \(LogStore.safePath(webView.url?.absoluteString ?? ""))")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            LogStore.warn("weblogin", "页面失败 \(error.localizedDescription)")
        }
    }
}
