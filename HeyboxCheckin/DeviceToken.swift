import Foundation
import UIKit
import WebKit

/// 用 WKWebView 跑官方的设备指纹 SDK，拿 x_xhh_tokenid（"B" + 88 位）。
/// 移植自 heybox-checkin 的 device/DeviceTokenProvider.kt：Android 用 WebView，
/// iOS 这里换成 WKWebView，注入的 _smConf 与 SDK 地址完全一致。
@MainActor
final class DeviceTokenProvider: NSObject, WKNavigationDelegate {

    static let shared = DeviceTokenProvider()

    private static let sdkURL = "https://static.portal101.cn/dist/web/v3.0.0/fp.min.js"
    private static let baseURL = URL(string: "https://www.xiaoheihe.cn/")!

    private static let smConf = """
    {"organization":"0yD85BjYvGFAvHaSQ1mc","appId":"heybox_website",\
    "publicKey":"MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQCXj9exmI4nQjmT52iwr+yf7hAQ06bfSZHTAHUfRBYiagCf/whhd8es0R79wBigpiHLd28TKA8b8mGR8OiiI1hV+qfynCWihvp3mdj8MiiH6SU3lhro2hkfYzImZB0RmWr2zE4Xt1+A6Oyp6bf+W7JSxYUXHw3nNv7Td4jw4jEFKQIDAQAB",\
    "staticHost":"static.portal101.cn","protocol":"https","noNeedRetry":true}
    """

    private static let userAgent =
        "Mozilla/5.0 (Linux; Android 14; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/143.0.7499.192 Mobile Safari/537.36"

    private static let pollJS =
        "(function(){try{if(window.SMSdk&&window.SMSdk.getDeviceId){var t=window.SMSdk.getDeviceId();return t?String(t):''}return ''}catch(e){return ''}})()"

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<String, Error>?
    private var pollTimer: Timer?
    private var deadline = Date()
    private var sdkSource = ""
    private var lastError: String?
    private var isRunning = false

    /// 拉取设备令牌。失败的常见原因：网络到 portal101 不通、WebView 指纹采集失败。
    func fetch(timeout: TimeInterval = 25) async throws -> String {
        guard !isRunning else { throw HeyboxError.input("设备令牌正在采集中，请稍候") }
        let source = try await Self.downloadSDK()

        return try await withCheckedThrowingContinuation { cont in
            isRunning = true
            continuation = cont
            sdkSource = source
            lastError = nil
            deadline = Date().addingTimeInterval(timeout)
            startWebView()
        }
    }

    private static func downloadSDK() async throws -> String {
        guard let url = URL(string: sdkURL) else {
            throw HeyboxError.network("SDK 地址非法")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                throw HeyboxError.network("设备指纹组件下载失败：HTTP \(code)")
            }
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
                throw HeyboxError.network("设备指纹组件内容为空")
            }
            return text
        } catch let error as HeyboxError {
            throw error
        } catch {
            throw HeyboxError.network("设备指纹组件下载失败：\(error.localizedDescription)")
        }
    }

    private func startWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: configuration)
        webView.navigationDelegate = self
        webView.customUserAgent = Self.userAgent
        webView.isHidden = true
        self.webView = webView

        if let window = Self.keyWindow() {
            window.addSubview(webView)
        }

        let html = """
        <!doctype html><html><head><meta charset="utf-8"></head><body>
        <script>
        window._smConf = \(Self.smConf);
        window._smReadyFuncs = [];
        window.SMSdk = {};
        window.__heyboxErrors = [];
        (function(){
          var origError = console.error;
          console.error = function(){
            try { window.__heyboxErrors.push(Array.prototype.join.call(arguments, ' ').slice(0, 200)); } catch(e) {}
            origError.apply(console, arguments);
          };
        })();
        </script>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: Self.baseURL)
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
        for scene in scenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if let key = windowScene.windows.first(where: { $0.isKeyWindow }) { return key }
            if let first = windowScene.windows.first { return first }
        }
        return nil
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript(sdkSource) { [weak self] _, error in
            if let error {
                Task { @MainActor in self?.fail("指纹组件执行失败：\(error.localizedDescription)") }
            }
        }
        startPolling()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fail("页面加载失败：\(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail("页面加载失败：\(error.localizedDescription)")
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollOnce() }
        }
    }

    private func pollOnce() {
        guard let webView else { return }
        if Date() > deadline {
            fail("等待设备令牌超时（指纹组件没有返回 B 开头 88 位令牌）")
            return
        }
        webView.evaluateJavaScript(Self.pollJS) { [weak self] value, _ in
            guard let self else { return }
            let token = (value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if HeyboxCrypto.isValidToken(token) {
                Task { @MainActor in self.succeed(token) }
            }
        }
    }

    private func succeed(_ token: String) {
        guard isRunning else { return }
        finish()
        continuation?.resume(returning: token)
        continuation = nil
    }

    private func fail(_ message: String) {
        guard isRunning else { return }
        finish()
        continuation?.resume(throwing: HeyboxError.network(message))
        continuation = nil
    }

    private func finish() {
        isRunning = false
        pollTimer?.invalidate()
        pollTimer = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
    }
}
