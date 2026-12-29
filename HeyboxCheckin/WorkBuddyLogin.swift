import SwiftUI
import WebKit

/// WorkBuddy 插件授权登录：照上游 `WorkBuddyClient.startLogin / pollLogin / finishLogin` 的流程。
///
/// 和别的网页登录不同，这里不是「在网页里登完读 Cookie」，而是 OAuth 插件授权：
/// 1. 先 `POST /v2/plugin/auth/state` 申请一个 state（服务端记着这次授权）；
/// 2. 把拿到的 `authUrl` 交给 WebView，用户在网页里点「授权」；
/// 3. App 每 2 秒轮询 `/v2/plugin/auth/token?state=`，拿到令牌后换账号信息。
///
/// state 是本次授权的一次性票据，所以不能像别处那样「打开一个固定登录页」，
/// 必须先申请再打开；申请失败就明确说明，不让用户对着空白页等。
struct WorkBuddyLoginSheet: View {

    let onSuccess: ([String: String], String, String?) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var start: WorkBuddyDriver.LoginStart?
    @State private var web: WKWebView?
    @State private var hint = "正在申请授权链接…"
    @State private var busy = false
    @State private var errorText: String?
    @State private var finished = false
    @State private var poll: Timer?
    /// 授权页开了多久：超过 90 秒就提示用户可以重来，但不自动关。
    @State private var startedAt = Date()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if !finished { ProgressView().controlSize(.mini) }
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground))

                if let start {
                    WorkBuddyAuthWebView(
                        url: URL(string: start.authUrl) ?? URL(string: "\(WorkBuddyDriver.oauthBase)/login?platform=workbuddy")!,
                        onWebView: { web = $0 },
                        onBlocked: { url in
                            errorText = "只允许在 WorkBuddy 官方授权页完成授权，刚才那个地址（\(url)）不在允许范围内。"
                        }
                    )
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("授权链接还没拿到")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("登录 WorkBuddy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("重新授权") { restart() }
                        .disabled(busy)
                }
            }
            .task { await prepare() }
            .onDisappear {
                poll?.invalidate()
                poll = nil
            }
            .errorAlert($errorText)
        }
    }

    private func prepare() async {
        guard start == nil else { return }
        hint = "正在申请授权链接…"
        guard let result = await WorkBuddyDriver.startLogin() else {
            hint = "申请授权链接失败"
            errorText = "没能从 WorkBuddy 拿到授权链接（可能没网或服务暂时不可用）。过一会儿点右上角「重新授权」再试。"
            return
        }
        start = result
        startedAt = Date()
        hint = "在下面点「授权」，成功后自动带回登录态"
        beginPolling(state: result.state)
    }

    private func restart() {
        poll?.invalidate()
        poll = nil
        start = nil
        finished = false
        Task { await prepare() }
    }

    private func beginPolling(state: String) {
        poll?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            Task { await pollOnce(state: state) }
        }
        poll = timer
    }

    private func pollOnce(state: String) async {
        guard !finished else { return }
        if Date().timeIntervalSince(startedAt) > 90 {
            await MainActor.run {
                hint = "还没拿到授权结果，可以点「重新授权」重来"
            }
        }
        guard let token = await WorkBuddyDriver.pollLogin(state: state) else { return }
        await MainActor.run {
            busy = true
            hint = "已授权，正在读取账号…"
        }
        let result = await WorkBuddyDriver.finishLogin(state: state, token: token)
        await MainActor.run {
            busy = false
            guard let result else {
                errorText = "授权成功了，但读不到账号信息。点「重新授权」再来一次。"
                hint = "读账号失败"
                return
            }
            finished = true
            poll?.invalidate()
            poll = nil
            onSuccess(result.cookies, result.accountId, result.name)
            dismiss()
        }
    }
}

// MARK: - WKWebView 包装

private struct WorkBuddyAuthWebView: UIViewRepresentable {

    let url: URL
    let onWebView: (WKWebView) -> Void
    let onBlocked: (String) -> Void

    private static let hosts = ["codebuddy.cn", "workbuddy.cn", "tencent.com", "qq.com"]

    static func allowed(_ urlString: String?) -> Bool {
        guard let urlString, let host = URL(string: urlString)?.host else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 不落盘会话：换号不会自动授权到上一个。
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = WorkBuddyDriver.oauthUA
        view.allowsBackForwardNavigationGestures = true
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        DispatchQueue.main.async { onWebView(view) }
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onBlocked: onBlocked)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private let onBlocked: (String) -> Void

        init(onBlocked: @escaping (String) -> Void) {
            self.onBlocked = onBlocked
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let target = navigationAction.request.url
            // 只放行空白页和 HTTPS 白名单；http 与唤起 App 的自定义 scheme 一律拦掉。
            if target?.scheme?.lowercased() == "about" {
                decisionHandler(.allow)
                return
            }
            if target?.scheme?.lowercased() == "https",
               WorkBuddyAuthWebView.allowed(target?.absoluteString) {
                decisionHandler(.allow)
            } else {
                onBlocked(target?.absoluteString ?? "(空地址)")
                decisionHandler(.cancel)
            }
        }
    }
}
