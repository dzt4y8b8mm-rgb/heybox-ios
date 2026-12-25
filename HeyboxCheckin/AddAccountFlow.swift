import SwiftUI

// MARK: - 登录方式

/// 一个平台支持的登录方式。点进列表里的某一行，就跳到对应方式的登录页。
enum PlatformLoginMethod: String, Identifiable, CaseIterable {
    case sms
    case qr
    case web

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sms: return "手机号验证码"
        case .qr: return "扫码登录"
        case .web: return "网页登录"
        }
    }

    var symbol: String {
        switch self {
        case .sms: return "message.badge"
        case .qr: return "qrcode"
        case .web: return "safari"
        }
    }

    var note: String {
        switch self {
        case .sms: return "用手机号收验证码"
        case .qr: return "用官方 App 扫，不用输密码"
        case .web: return "在页面里登录一次，凭据更全"
        }
    }
}

extension PlatformKind {

    /// 这个平台能走的登录方式；空数组 = 还没移植。
    var loginMethods: [PlatformLoginMethod] {
        switch self {
        case .heybox: return [.sms]
        case .bilibili: return [.qr]
        case .mihoyo: return [.qr, .web]
        case .kuro: return [.sms]
        default: return []
        }
    }
}

// MARK: - 添加账号：先选平台和方式

/// 添加账号第一页：只列平台和它支持的登录方式，不在这里直接登录。
/// 点某一行 → 跳到那个方式的登录页，一次只做一件事。
struct AddAccountView: View {

    /// 添加成功的账号显示名。父视图据此在关闭后弹「添加成功」。
    let onAdded: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(PlatformKind.allCases.filter { $0.available }) { kind in
                    Section {
                        ForEach(kind.loginMethods) { method in
                            NavigationLink {
                                AddAccountLoginView(platform: kind, method: method) { name in
                                    // 登录页自己会把账号写进存储，这里只负责收尾：
                                    // 通知上一层弹「添加成功」，再把这个 sheet 关掉。
                                    onAdded(name)
                                    dismiss()
                                }
                            } label: {
                                row(kind, method)
                            }
                        }
                    } header: {
                        HStack(spacing: 8) {
                            PlatformBadge(platform: kind, size: 20)
                            Text(kind.label)
                        }
                    }
                }

                if !unavailable.isEmpty {
                    Section {
                        ForEach(unavailable) { kind in
                            HStack(spacing: 10) {
                                PlatformBadge(platform: kind, size: 22)
                                Text(kind.label)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("即将支持")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text("还没移植")
                    } footer: {
                        Text("这些平台上游有，iOS 版还没写驱动，点了也登不上，所以先列在这里。")
                    }
                }
            }
            .navigationTitle("添加账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private var unavailable: [PlatformKind] {
        PlatformKind.allCases.filter { !$0.available }
    }

    private func row(_ kind: PlatformKind, _ method: PlatformLoginMethod) -> some View {
        HStack(spacing: 10) {
            Image(systemName: method.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(kind.tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(method.label)
                    .font(.subheadline.weight(.medium))
                Text(method.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 登录页

/// 某个平台某一种登录方式的独立页面。成功即写账号并回上一层。
struct AddAccountLoginView: View {

    let platform: PlatformKind
    let method: PlatformLoginMethod
    /// 成功后的收尾：由上层关掉整个添加流程。
    let onFinished: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var heyboxLogin = LoginFlow()

    @State private var phone = ""
    @State private var code = ""
    @State private var busy = false
    /// 进度 / 成功这类结果留页面里。
    @State private var message: String?
    /// 报错统一走弹窗。
    @State private var errorText: String?
    @State private var duplicateId: String?
    @State private var showQR = false
    @State private var showWebLogin = false
    /// 风控（人机验证）单独弹一次，按钮是「再试一次」。
    @State private var captchaAlert = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                header

                switch method {
                case .sms:
                    smsPanel
                case .qr:
                    qrPanel
                case .web:
                    webPanel
                }

                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(20)
        }
        .errorAlert($errorText)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("\(platform.label) · \(method.label)")
        .navigationBarTitleDisplayMode(.inline)
        .alert("这个账号已经添加过了", isPresented: Binding(
            get: { duplicateId != nil },
            set: { if !$0 { duplicateId = nil } }
        )) {
            Button("好") { duplicateId = nil }
        } message: {
            Text("ID \(duplicateId ?? "") 已经在账号列表里，不会重复添加。要加别的号，换一个手机号或换一个账号再登一次。")
        }
        .alert("要求人机验证", isPresented: $captchaAlert) {
            Button("再试一次") { Task { await requestSms() } }
            Button("知道了", role: .cancel) {}
        } message: {
            Text("这一步 App 里过不了。等 3–5 分钟再点「获取验证码」，通常就放行了。")
        }
        .sheet(isPresented: $showQR) {
            QRLoginSheet(platform: platform) {
                let latest = PlatformAccountStore.all()
                    .filter { $0.platform == platform }
                    .max { $0.addedAt < $1.addedAt }
                onFinished(latest?.display ?? "\(platform.label) 账号")
            }
        }
        .sheet(isPresented: $showWebLogin) {
            WebLoginSheet(
                platform: .mihoyo,
                startURL: URL(string: "https://user.mihoyo.com/#/login/captcha")!,
                requiredCookieKeys: ["ltoken_v2", "ltoken"],
                accountIdKeys: ["ltuid_v2", "ltuid", "account_id_v2", "account_id", "stuid"],
                cookieDomains: ["mihoyo.com", "miyoushe.com"]
            ) { cookies, accountId in
                let normalized = MiHoYoDriver.normalize(cookies)
                let account = PlatformAccount(
                    platform: .mihoyo,
                    accountId: accountId,
                    displayName: "米游社 \(accountId)",
                    cookies: normalized,
                    addedAt: Date(),
                    enabled: true
                )
                let saved = PlatformAccountStore.upsert(account)
                PlatformAccountStore.setCookies(saved.id, normalized)
                LogStore.info("mihoyo", "网页登录写入账号 \(accountId) 有 ltoken=\(normalized["ltoken"] != nil)")
                onFinished("米游社 \(accountId)")
            }
        }
    }

    // MARK: 上半部分

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                PlatformBadge(platform: platform, size: 26)
                Text(method.label)
                    .font(.headline)
            }
            Text(summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: String {
        switch (platform, method) {
        case (.heybox, _):
            return "输入手机号收验证码即可登录；登录后自动加入账号列表并默认参与签到。"
        case (.kuro, _):
            return "用库街区账号的手机号收验证码。登录后按绑定的角色签到：鸣潮、战双各算一项，没绑角色的那项自动跳过、不计入完成度。"
        case (.bilibili, _):
            return "用手机上的哔哩哔哩 App 扫二维码，不需要输入密码。登录后默认执行：观看视频、漫画签到、大会员权益；分享视频默认关。"
        case (.mihoyo, .web):
            return "在下面的页面登录一次，能拿全凭据，游戏签到才能跑。这个页面不会记住登录状态，换号不会自动登进上一个。"
        case (.mihoyo, _):
            return "用米游社 App 扫码，能跑社区打卡。游戏签到还需要 ltoken，扫完再来一次网页登录。"
        default:
            return ""
        }
    }

    // MARK: 手机号验证码

    private var smsPanel: some View {
        VStack(spacing: 14) {
            TextField("手机号", text: $phone)
                .keyboardType(.numberPad)
                .textContentType(.telephoneNumber)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            SecondaryButton("获取验证码", enabled: !busy) {
                Task { await requestSms() }
            }

            TextField("短信验证码", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            PrimaryButton("登录并添加", enabled: !busy) {
                Task { await submitSms() }
            }
        }
    }

    private func requestSms() async {
        let raw = phone.trimmingCharacters(in: .whitespaces)
        guard raw.count >= 11 else {
            errorText = "手机号要填 11 位"
            return
        }
        busy = true
        message = "正在发送验证码…"
        defer { busy = false }

        if platform == .kuro {
            switch await KuroDriver.requestSms(phone: raw) {
            case .sent:
                message = "验证码已发出，收到后填在下面"
            case .needCaptcha:
                message = nil
                captchaAlert = true
            case .failed(let text):
                message = nil
                errorText = text
            }
            return
        }

        // 小黑盒：设备指纹在首次要十几秒
        do {
            message = try await heyboxLogin.requestCode(rawPhone: raw)
        } catch {
            message = nil
            errorText = error.localizedDescription
        }
    }

    private func submitSms() async {
        let raw = phone.trimmingCharacters(in: .whitespaces)
        let sms = code.trimmingCharacters(in: .whitespaces)
        guard raw.count >= 11, !sms.isEmpty else {
            errorText = "手机号和验证码都要填"
            return
        }
        busy = true
        defer { busy = false }

        if platform == .kuro {
            do {
                let payload = try await KuroDriver.login(phone: raw, code: sms)
                code = ""
                let exists = PlatformAccountStore.all().contains {
                    $0.platform == .kuro && $0.accountId == payload.accountId
                }
                if exists {
                    duplicateId = payload.accountId
                    return
                }
                let account = PlatformAccount(
                    platform: .kuro,
                    accountId: payload.accountId,
                    displayName: payload.displayName ?? "库街区 \(payload.accountId)",
                    cookies: payload.cookies,
                    addedAt: Date(),
                    enabled: true
                )
                let saved = PlatformAccountStore.upsert(account)
                PlatformAccountStore.setCookies(saved.id, payload.cookies)
                LogStore.info("kuro", "短信登录写入账号 \(payload.accountId)")
                onFinished(saved.display)
                return
            } catch {
                let text = error.localizedDescription
                if text.contains("人工验证") {
                    captchaAlert = true
                } else {
                    errorText = text
                }
                return
            }
        }

        do {
            // 先记下登录前有哪些号：登录成功本身会写一次钥匙串，写完之后就分不清新旧了。
            let before = Set(AccountStore.all().map(\.id))
            let config = try await heyboxLogin.verify(code: sms)
            code = ""
            if before.contains(config.session.heyboxId) {
                duplicateId = config.session.heyboxId
                return
            }
            onFinished(AccountStore.defaultAlias(config.session.heyboxId))
        } catch {
            errorText = error.localizedDescription
        }
    }

    // MARK: 扫码 / 网页

    private var qrPanel: some View {
        VStack(spacing: 14) {
            PrimaryButton("打开扫码") {
                showQR = true
            }
            Text("二维码由\(platform.label)官方接口生成，扫码只是把登录凭据交给本机，不经过任何第三方服务器。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var webPanel: some View {
        VStack(spacing: 14) {
            PrimaryButton("打开登录页") {
                showWebLogin = true
            }
            Text("登录页是官方通行证页面，登录成功自动带回来。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
