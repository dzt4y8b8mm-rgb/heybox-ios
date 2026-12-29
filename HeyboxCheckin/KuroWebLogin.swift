import SwiftUI
import WebKit

/// 库街区网页登录：照上游 `KuroWebLoginPane` 的做法。
///
/// 上游注释写得很清楚：H5 发码接口现在会要求极验（geeTest），纯接口走不通；
/// 网页登录页自己带极验，用户在网页里滑一下，我们从 `localStorage.auth_token` 读回登录态。
/// 所以网页登录是主路径，手机号只是备用。
///
/// 页面对手机 UA 会跳下载页，必须用桌面 UA。
struct KuroWebLoginSheet: View {

    /// 读回来的凭据：token / user_id / distinct_id / devcode。
    let onSuccess: ([String: String], String, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var web: WKWebView?
    @State private var hint = "在下面完成登录，登录成功会自动带回来"
    @State private var busy = false
    @State private var errorText: String?
    /// 网页里的登录弹窗是不是开着：开着时「关闭」先把弹窗关掉，再点才退出。
    @State private var dialogOpen = false
    @State private var finished = false

    private static let homeURL = URL(string: "https://www.kurobbs.com/mc/home/9")!
    private static let hosts = ["kurobbs.com", "kurogame.com", "kurogame.net"]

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

                KuroWebView(
                    url: Self.homeURL,
                    onWebView: { web = $0 },
                    onMessage: handle(payload:),
                    onDialog: { dialogOpen = $0 },
                    onBlocked: { url in
                        errorText = "只允许在库街区官方页面完成登录，刚才那个地址（\(url)）不是库街区的。"
                    },
                    onFinishLoad: {
                        // 页面加载完先尝试自动点开头像 →「立即登录」，再持续读 localStorage。
                        web?.evaluateJavaScript(Self.webJS, completionHandler: nil)
                    }
                )
            }
            .navigationTitle("登录库街区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if dialogOpen {
                            // 弹窗是网页 DOM，不是浏览历史，先关弹窗。
                            web?.evaluateJavaScript(Self.closeJS, completionHandler: nil)
                            dialogOpen = false
                        } else {
                            dismiss()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? "读取中" : "我已登录") { readNow() }
                        .disabled(busy)
                }
            }
            .errorAlert($errorText)
        }
    }

    private func readNow() {
        guard let web else { return }
        busy = true
        web.evaluateJavaScript(Self.readJS) { result, _ in
            busy = false
            guard let text = result as? String, !text.isEmpty else {
                errorText = "还没读到登录态，先在网页里完成登录。"
                return
            }
            handle(payload: text)
        }
    }

    /// 网页里读回来的 JSON：token / auth（里面有 userId、userName）/ dc / distinct_id。
    private func handle(payload: String) {
        guard !finished else { return }
        guard let data = payload.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let token = (json["token"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty else { return }

        var auth: [String: Any] = [:]
        if let text = json["auth"] as? String, let raw = text.data(using: .utf8) {
            auth = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] ?? [:]
        }
        let userId = auth["userId"] as? String ?? ""
        let name = auth["userName"] as? String ?? ""

        var cookies: [String: String] = ["token": token]
        if let dc = json["dc"] as? String, !dc.isEmpty { cookies["devcode"] = dc }
        if let distinct = json["distinct_id"] as? String, !distinct.isEmpty { cookies["distinct_id"] = distinct }
        if !userId.isEmpty { cookies["user_id"] = userId }

        finished = true
        hint = "登录成功，正在写入账号"
        LogStore.info("kuro", "网页登录读到 token，账号 \(userId.isEmpty ? "kuro" : LogStore.maskId(userId))")
        onSuccess(cookies, userId.isEmpty ? "kuro" : userId, name.isEmpty ? nil : name)
        dismiss()
    }

    // MARK: - 注入脚本（照上游 KURO_*_JS）

    private static let webJS = """
    (function(){
      if (window.__hxKuroTimer) clearInterval(window.__hxKuroTimer);
      if (window.__hxKuroDialogTimer) clearInterval(window.__hxKuroDialogTimer);
      function send(){
        try {
          var t = localStorage.getItem('auth_token') || '';
          if (!t) return;
          HxKuro.onAuth(JSON.stringify({
            token: t,
            auth: localStorage.getItem('auth') || '',
            dc: localStorage.getItem('dc') || '',
            distinct_id: localStorage.getItem('distinct_id') || ''
          }));
        } catch(e) {}
      }
      function openLogin(){
        try {
          var avatar = document.querySelector('.kr-avatar.cursor-pointer') ||
                       document.querySelector('.main-avatar.pointer');
          if (avatar && avatar.getBoundingClientRect().width > 0) {
            avatar.dispatchEvent(new MouseEvent('click', {bubbles: true}));
          }
          setTimeout(function(){
            var btn = document.querySelector('.personal-popover.un-login .btn');
            if (btn) btn.dispatchEvent(new MouseEvent('click', {bubbles: true}));
          }, 500);
        } catch(e) {}
      }
      function watchDialog(){
        try {
          var d = document.querySelector('.login-dialog');
          var open = !!(d && (d.offsetWidth > 0 || d.offsetHeight > 0));
          HxKuro.onDialog(open ? '1' : '0');
        } catch(e) {}
      }
      send();
      window.__hxKuroTimer = setInterval(send, 1500);
      window.__hxKuroDialogTimer = setInterval(watchDialog, 800);
      setTimeout(openLogin, 1200);
      setTimeout(openLogin, 3500);
    })();
    """

    private static let closeJS = """
    (function(){
      try {
        var btn = document.querySelector('.login-dialog .close-btn') ||
                  document.querySelector('.login-dialog .el-dialog__close');
        if (btn) btn.dispatchEvent(new MouseEvent('click', {bubbles: true}));
      } catch(e) {}
    })();
    """

    private static let readJS = """
    (function(){
      try {
        var t = localStorage.getItem('auth_token') || '';
        if (!t) return '';
        return JSON.stringify({
          token: t,
          auth: localStorage.getItem('auth') || '',
          dc: localStorage.getItem('dc') || '',
          distinct_id: localStorage.getItem('distinct_id') || ''
        });
      } catch(e) { return ''; }
    })();
    """
}

// MARK: - WKWebView 包装

private struct KuroWebView: UIViewRepresentable {

    let url: URL
    let onWebView: (WKWebView) -> Void
    let onMessage: (String) -> Void
    let onDialog: (Bool) -> Void
    let onBlocked: (String) -> Void
    let onFinishLoad: () -> Void

    /// 上游同款桌面 UA：库街区网页对手机 UA 会跳下载页。
    private static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    private static let hosts = ["kurobbs.com", "kurogame.com", "kurogame.net"]

    static func allowed(_ urlString: String?) -> Bool {
        guard let urlString, let host = URL(string: urlString)?.host else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 不落盘会话：换号不会自动登进上一个。
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "HxKuro")
        config.userContentController.add(context.coordinator, name: "HxKuroDialog")
        config.userContentController.addUserScript(WKUserScript(
            source: KuroWebLoginSheet.bridgeSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))

        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = Self.desktopUA
        view.allowsBackForwardNavigationGestures = true
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        DispatchQueue.main.async { onWebView(view) }
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onMessage: onMessage, onDialog: onDialog, onBlocked: onBlocked, onFinishLoad: onFinishLoad)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {

        let onMessage: (String) -> Void
        let onDialog: (Bool) -> Void
        let onBlocked: (String) -> Void
        let onFinishLoad: () -> Void

        init(onMessage: @escaping (String) -> Void,
             onDialog: @escaping (Bool) -> Void,
             onBlocked: @escaping (String) -> Void,
             onFinishLoad: @escaping () -> Void) {
            self.onMessage = onMessage
            self.onDialog = onDialog
            self.onBlocked = onBlocked
            self.onFinishLoad = onFinishLoad
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            // 只信主文档、且必须是酷街区自己的 HTTPS 页面：子 frame / 被注入的第三方页面
            // 不能通过 messageHandlers 伪造 token / userId 写进账号。
            guard message.frameInfo.isMainFrame,
                  KuroWebView.hosts.contains(where: {
                      let host = message.frameInfo.securityOrigin.host
                      return host == $0 || host.hasSuffix("." + $0)
                  }) else { return }
            switch message.name {
            case "HxKuro":
                if let text = message.body as? String { onMessage(text) }
            case "HxKuroDialog":
                if let text = message.body as? String { onDialog(text == "1") }
            default:
                break
            }
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let target = navigationAction.request.url
            // 只允许 HTTPS 白名单（外加 WebView 内部空白页）：明文 http 会泄露账号密码和 Cookie，
            // 唤起 App 的自定义 scheme 也拦掉。
            let scheme = target?.scheme?.lowercased() ?? ""
            let internalBlank = scheme == "about" && target?.absoluteString.lowercased() == "about:blank"
            if scheme != "https" && !internalBlank {
                decisionHandler(.cancel)
                return
            }
            if internalBlank {
                decisionHandler(.allow)
                return
            }
            if let text = target?.absoluteString, !KuroWebView.allowed(text) {
                decisionHandler(.cancel)
                onBlocked(text)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            LogStore.info("kuro", "网页登录页加载完 \(LogStore.safePath(webView.url?.absoluteString ?? ""))")
            onFinishLoad()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            LogStore.warn("kuro", "网页登录页失败 \(error.localizedDescription)")
        }
    }
}

extension KuroWebLoginSheet {
    /// 给 UIViewRepresentable 用的桥接脚本（脚本本体只在这里定义一份）。
    static var bridgeSource: String { bridgeScript }
    private static var bridgeScript: String {
        """
        window.HxKuro = {
          onAuth: function(v) {
            try { window.webkit.messageHandlers.HxKuro.postMessage(v); } catch (e) {}
          },
          onDialog: function(v) {
            try { window.webkit.messageHandlers.HxKuroDialog.postMessage(v); } catch (e) {}
          }
        };
        """
    }
}
