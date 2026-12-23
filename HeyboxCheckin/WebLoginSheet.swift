import SwiftUI
import WebKit

/// 通用网页登录：打开官方登录页，用户自己输账号密码 / 过验证码，
/// App 盯着 WKWebView 的 Cookie，凑齐必需字段就把凭据交回来。
///
/// 为什么不用接口拼表单：米游社的网页登录要过滑块 / 短信验证，客户端自己造请求必被风控拒掉。
struct WebLoginSheet: View {

    let platform: PlatformKind
    let startURL: URL
    /// 这些 cookie 名里至少要有一个出现，才算登录成功（ltoken 和 ltoken_v2 二选一）。
    let requiredCookieKeys: [String]
    /// 账号 id 从哪几个 cookie 里取。
    let accountIdKeys: [String]
    let cookieDomains: [String]
    let onSuccess: ([String: String], String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var hint = "在下面这个页面登录，登录成功会自动带回来"
    @State private var found = false
    @State private var probe: Timer?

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

                WebView(url: startURL)
                    .ignoresSafeArea(edges: .bottom)
            }
            .navigationTitle("登录\(platform.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { startProbe() }
            .onDisappear { probe?.invalidate() }
        }
    }

    private func startProbe() {
        probe?.invalidate()
        probe = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            Task { await check() }
        }
    }

    private func check() async {
        guard !found else { return }
        let cookies = await Self.readCookies(domains: cookieDomains)
        guard !cookies.isEmpty else { return }
        guard requiredCookieKeys.contains(where: { !(cookies[$0] ?? "").isEmpty }) else { return }

        let accountId = accountIdKeys.compactMap { cookies[$0] }.first { !$0.isEmpty } ?? ""
        guard !accountId.isEmpty else {
            hint = "已读到登录凭据，但还缺账号 id，稍等一下"
            return
        }

        found = true
        probe?.invalidate()
        LogStore.info("weblogin", "\(platform.label) 网页登录拿到 \(cookies.count) 个 cookie，账号 \(accountId)")
        hint = "登录成功，正在写入账号"
        onSuccess(cookies, accountId)
        dismiss()
    }

    /// 只取目标域名下的 cookie，避免把别的站点的东西一起带走。
    static func readCookies(domains: [String]) async -> [String: String] {
        await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { list in
                var out: [String: String] = [:]
                for cookie in list {
                    guard domains.contains(where: { cookie.domain.contains($0) }) else { continue }
                    guard !cookie.value.isEmpty else { continue }
                    out[cookie.name] = cookie.value
                }
                continuation.resume(returning: out)
            }
        }
    }
}

private struct WebView: UIViewRepresentable {

    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent =
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
            + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        view.allowsBackForwardNavigationGestures = true
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            LogStore.info("weblogin", "页面加载完 \(LogStore.safePath(webView.url?.absoluteString ?? ""))")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            LogStore.warn("weblogin", "页面失败 \(error.localizedDescription)")
        }
    }
}
