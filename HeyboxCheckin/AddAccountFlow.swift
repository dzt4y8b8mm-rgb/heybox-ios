import SwiftUI

// MARK: - 登录方式

/// 一个平台支持的登录方式。点进列表里的某一行，就跳到对应方式的登录页。
enum PlatformLoginMethod: String, Identifiable, CaseIterable {
    case sms
    case qr
    case web
    /// 没有网页签到入口的平台（起点读书）：只能把抓包里的凭据整段粘进来。
    case paste

    var id: String { rawValue }

    var label: String {
        switch self {
        case .sms: return "手机号验证码"
        case .qr: return "扫码登录"
        case .web: return "网页登录"
        case .paste: return "粘贴凭据"
        }
    }

    var symbol: String {
        switch self {
        case .sms: return "message.badge"
        case .qr: return "qrcode"
        case .web: return "safari"
        case .paste: return "doc.on.clipboard"
        }
    }

    var note: String {
        switch self {
        case .sms: return "用手机号收验证码"
        case .qr: return "用官方 App 扫，不用输密码"
        case .web: return "在官方网页里登录，App 读回登录态"
        case .paste: return "从抓包里复制一段，App 自己解析"
        }
    }
}

extension PlatformKind {

    /// 这个平台能走的登录方式；空数组 = 还没移植。
    var loginMethods: [PlatformLoginMethod] {
        switch self {
        case .heybox: return [.sms]
        case .bilibili: return [.qr, .web]
        // 米游社上游只做网页通行证登录；扫码是「补 stoken」那个例外用的，不放在这里。
        case .mihoyo: return [.web]
        case .kuro: return [.web]
        // 贴吧上游也是网页登录取 BDUSS，外加粘 Cookie 兜底。
        case .tieba: return [.web]
        // 微博照上游走网页登录：Cookie 里的 SUB 就是登录态。
        case .weibo: return [.web]
        case .sonkwo: return [.web]
        case .smzdm: return [.web]
        // 森空岛照上游走 App 扫码：扫完换 OAuth token 再换 cred。
        case .skland: return [.qr]
        case .netease: return [.web]
        // 天翼云盘上游走官方扫码换 accessToken / refreshToken。
        case .cloud189: return [.qr]
        // vivo 社区只走网页登录：会话 Cookie（refresh_token）只在社区域上，扫码入口官方没开。
        case .vivo: return [.web]
        // 再漫画照上游走网页登录：手机版登录页，登录态是 Cookie 里的 Bearer JWT。
        case .zaimanhua: return [.web]
        // 百度网盘和贴吧共用百度通行证，只有网页登录。
        case .baidupan: return [.web]
        // 起点读书没有可用的网页签到入口，只能粘抓包凭据。
        case .qidian: return [.paste]
        case .workbuddy: return [.web]
        // OPPO 商城照上游只走网页登录：欢太账号手机号 + 短信验证码，登完读商城 Cookie。
        case .oppo: return [.web]
        // 夸克照上游走官方扫码：扫完换 service_ticket，签到时本地现算签名。
        case .quark: return [.qr]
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
    /// 从账号详情页「重新登录」进来时带上当前账号 id：同一个号登回来不算重复，
    /// 直接刷新那条账号的凭据（任务开关、备注名都不动）。
    var reloginId: String? = nil

    /// 重登要放行的平台账号 id。详情页传进来的可能是 `平台:账号`（平台页），
    /// 也可能是纯 heyboxId（小黑盒页），统一成 `平台:账号` 再往下传。
    private var reloginPlatformId: String? {
        guard let reloginId, !reloginId.isEmpty else { return nil }
        return reloginId.contains(":") ? reloginId : "\(platform.rawValue):\(reloginId)"
    }

    @Environment(\.dismiss) private var dismiss
    @StateObject private var heyboxLogin = LoginFlow()

    @State private var phone = ""
    @State private var code = ""
    @State private var busy = false
    /// 进度 / 成功这类结果留页面里。
    @State private var message: String?
    /// 报错统一走弹窗。
    @State private var errorText: String?
    @State private var prompt: CommitPrompt?

    /// 钥匙串写不进去时的统一提示：说清「没保存上」和「旧凭据没被动过」，
    /// 用户关掉弹窗还停在当前页，填过的内容不清空。
    static let writeFailedText = "钥匙串写入失败，这个账号没保存上。原来的登录信息没被动过，可以再试一次。"

    @State private var showQR = false
    @State private var showWebLogin = false
    /// 起点读书的粘贴面板：粘进来的原文 + 正在解析。
    @State private var pasteText = ""
    @State private var pasteRunning = false
    /// 风控（人机验证）单独弹一次，按钮是「再试一次」。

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
                case .paste:
                    pastePanel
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
        .toolbar {
            // 从详情页「重新登录」进来是 sheet 弹出，外面没有导航返回箭头；
            // 不给一个关闭按钮，用户只能靠下滑手势退出去。
            if reloginId != nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("\(platform.label) · \(method.label)")
        .navigationBarTitleDisplayMode(.inline)
        .alert(prompt?.title ?? "", isPresented: Binding(
            get: { prompt != nil },
            set: { if !$0 { prompt = nil } }
        )) {
            if prompt?.kind == .otherAccountAdded {
                Button("知道了") {
                    let heyboxId = prompt?.displayId ?? ""
                    prompt = nil
                    onFinished(AccountStore.defaultAlias(heyboxId))
                }
            } else {
                Button("好") { prompt = nil }
            }
        } message: {
            if prompt?.kind == .otherAccountAdded {
                Text(prompt?.message ?? "")
            } else {
                Text("ID \(prompt?.displayId ?? "") 已经在账号列表里，不会重复添加。要加别的号，换一个手机号再登一次；如果只是想刷新这个号的登录，去账号详情页点「重新登录」。")
            }
        }
        .sheet(isPresented: $showQR) {
            QRLoginSheet(platform: platform, reloginId: reloginPlatformId) {
                let list = PlatformAccountStore.all().filter { $0.platform == platform }
                let target = list.first { $0.id == reloginPlatformId }
                    ?? list.max { $0.addedAt < $1.addedAt }
                onFinished(target?.display ?? "\(platform.label) 账号")
            }
        }
        .sheet(isPresented: $showWebLogin) {
            if platform == .kuro {
                KuroWebLoginSheet { cookies, accountId, name in
                    let account = PlatformAccount(
                        platform: .kuro,
                        accountId: accountId,
                        displayName: name ?? "库街区 \(accountId)",
                        cookies: cookies,
                        addedAt: Date(),
                        enabled: true
                    )
                    guard let saved = PlatformAccountStore.upsert(account) else {
                        errorText = Self.writeFailedText
                        return
                    }
                    guard PlatformAccountStore.setCookies(saved.id, cookies) else {
                        errorText = Self.writeFailedText
                        return
                    }
                    LogStore.info("kuro", "网页登录写入账号 \(LogStore.maskId(accountId))")
                    onFinished(saved.display)
                }
            } else if platform == .workbuddy {
                // 不是网页读 Cookie，是 OAuth 插件授权：先申请 state 再交给 WebView。
                WorkBuddyLoginSheet { cookies, accountId, name in
                    writeWorkBuddyAccount(cookies: cookies, accountId: accountId, name: name)
                }
            } else if platform == .baidupan {
                WebLoginSheet(
                    platform: .baidupan,
                    // 照上游：带 `u=pan.baidu.com` 的通行证登录页，登录完跳回网盘，BDUSS 才落在 .baidu.com 上。
                    // 停在 wappass 首页也能登，但跳不回网盘就没法确认登录真的对网盘生效。
                    startURL: URL(string: "https://wappass.baidu.com/passport/?login&u=https%3A%2F%2Fpan.baidu.com%2F")!,
                    requiredCookieKeys: ["BDUSS"],
                    accountIdKeys: ["BDUSS"],
                    cookieDomains: ["pan.baidu.com", "wappass.baidu.com", "baidu.com"],
                    // 和贴吧同一个通行证：一个号登过贴吧，网盘这边可能一进页面就自动登上了。
                    initialHint: "和贴吧同一个百度账号，登完自动跳回网盘",
                    accountIdBuilder: { cookies in BaiduPanDriver.accountId(for: cookies) },
                    reloginId: reloginPlatformId,
                    onSuccess: { cookies, accountId in
                        writeBaiduPanAccount(cookies: cookies, accountId: accountId)
                    }
                )
            } else if platform == .tieba {
                WebLoginSheet(
                    platform: .tieba,
                    // 直接停在百度登录页（贴吧模板）：tieba.baidu.com 首页本身不弹登录框，
                    // 停在那儿用户会以为登录页没打开。
                    startURL: URL(string: "https://wappass.baidu.com/passport/?login&tpl=tb&u=https%3A%2F%2Ftieba.baidu.com%2F")!,
                    requiredCookieKeys: ["BDUSS"],
                    accountIdKeys: ["STOKEN"],
                    cookieDomains: ["baidu.com"],
                    initialHint: "下面的登录页是百度通行证",
                    accountIdBuilder: { cookies in TiebaDriver.accountId(for: cookies) },
                    reloginId: reloginPlatformId,
                    onSuccess: { cookies, accountId in
                        writeTiebaAccount(cookies: cookies, accountId: accountId, name: nil)
                    }
                )
            } else if platform == .weibo {
                WebLoginSheet(
                    platform: .weibo,
                    // 直接用 passport 的登录表单页：`weibo.com/login.php` 会被 302 到
                    // `passport.weibo.com/visitor/visitor`（一个只有跳转脚本的空壳，标题是
                    // Sina Visitor System），看着就是"页面打开了但没有登录框"。
                    // sso/signin 才是带「登录 - 微博」标题的真正表单页。
                    startURL: URL(string: "https://passport.weibo.com/sso/signin?entry=miniblog&source=miniblog&url=https%3A%2F%2Fweibo.com")!,
                    requiredCookieKeys: ["SUB"],
                    accountIdKeys: ["SUB"],
                    cookieDomains: ["weibo.com"],
                    initialHint: "账号密码或短信验证码都行",
                    useDesktopUA: true,
                    accountIdBuilder: { cookies in WeiboDriver.accountId(for: cookies) },
                    // 微博会给「访客」也发 SUB，只有 getPrivacy 认这个 cookie 才算真登录
                    verify: { cookies in await WeiboDriver.hasSession(cookies) },
                    reloginId: reloginPlatformId,
                    onSuccess: { cookies, accountId in
                        writeWeiboAccount(cookies: cookies, accountId: accountId)
                    }
                )
            } else if platform == .sonkwo {
                WebLoginSheet(
                    platform: .sonkwo,
                    // 照上游：杉果的登录页是移动端 `/mobile/sign_in`（PC 站登录是弹窗，要自己点右上角）。
                    startURL: URL(string: "https://www.sonkwo.cn/mobile/sign_in")!,
                    requiredCookieKeys: ["access_token"],
                    accountIdKeys: ["id"],
                    cookieDomains: ["sonkwo.cn", "api.sonkwo.cn"],
                    initialHint: "页面出来要等一两秒，登录框是脚本画的",
                    accountIdBuilder: { cookies in SonkwoDriver.accountId(for: cookies) },
                    reloginId: reloginPlatformId,
                    onSuccess: { cookies, accountId in
                        writeSonkwoAccount(cookies: cookies, accountId: accountId)
                    }
                )
            } else if platform == .smzdm {
                WebLoginSheet(
                    platform: .smzdm,
                    startURL: URL(string: "https://zhiyou.smzdm.com/user/")!,
                    requiredCookieKeys: ["sess"],
                    accountIdKeys: ["smzdm_id"],
                    cookieDomains: ["smzdm.com"],
                    initialHint: nil,
                    accountIdBuilder: { cookies in SmzdmDriver.accountId(for: cookies) },
                    reloginId: reloginPlatformId,
                    onSuccess: { cookies, accountId in
                        writeSmzdmAccount(cookies: cookies, accountId: accountId)
                    }
                )
            } else if platform == .netease {
                WebLoginSheet(
                    platform: .netease,
                    // 首页不会自动弹登录框；PC 版 `/login` 才是带着手机号表单的登录页。
                    startURL: URL(string: "https://music.163.com/login")!,
                    requiredCookieKeys: ["MUSIC_U"],
                    accountIdKeys: ["userId"],
                    cookieDomains: ["163.com"],
                    initialHint: "选「手机号登录」或扫二维码都行",
                    useDesktopUA: true,
                    accountIdBuilder: { cookies in NeteaseDriver.accountId(for: cookies) },
                    verify: { cookies in await NeteaseDriver.account(cookies) != nil },
                    reloginId: reloginPlatformId,
                    onSuccess: { cookies, accountId in
                        writeNeteaseAccount(cookies: cookies, accountId: accountId)
                    }
                )
            } else if platform == .vivo {
                WebLoginSheet(
                    platform: .vivo,
                    // 照上游：带 redirect_uri 的通行证授权页，登录完跳回社区页，社区会话 Cookie 才落得下来；
                    // 不带 redirect_uri 会停在「账号中心」，社区凭据永远读不到。
                    startURL: URL(string: "https://passport.vivo.com.cn/v3/web/login/authorize?client_id=10&response_type=code&redirect_uri=https%3A%2F%2Fbbs.vivo.com.cn%2Fnewbbs%2F")!,
                    requiredCookieKeys: ["refresh_token", "BBS-CSRF-TOKEN"],
                    accountIdKeys: ["openId"],
                    // 加上父域：vivo 的会话 token 有可能落在 `.vivo.com.cn` 上，只查两个子域会整条漏读。
                    cookieDomains: ["bbs.vivo.com.cn", "passport.vivo.com.cn", "vivo.com.cn"],
                    initialHint: "输手机号收验证码，登完会自动跳回社区",
                    // 手机 UA 下登录页会把「同意条款」排到屏幕外，用电脑版布局才点得到
                    useDesktopUA: true,
                    resolve: { cookies in await VivoDriver.resolveProfile(cookies) },
                    // 服务端不认时把原因问出来写进提示，别让用户干等。
                    diagnose: { cookies in await VivoDriver.resolveFailureText(cookies) },
                    // 跳回社区时 URL 上带着 openid，正是 vivo 的账号 id：服务端读不到就用它兜底。
                    urlAccountIdKeys: ["openid"],
                    reloginId: reloginPlatformId,
                    onSuccess: { cookies, accountId in
                        writeVivoAccount(cookies: cookies, accountId: accountId)
                    }
                )
            } else if platform == .zaimanhua {
                WebLoginSheet(
                    platform: .zaimanhua,
                    // 照上游 1045d7f：对的是手机版登录页（账号密码 / 手机验证码都在这一页）；
                    // PC 登录页要自己找登录框、按 1200px 宽度缩进手机屏，体验很差。
                    startURL: URL(string: ZaimanhuaDriver.loginURL)!,
                    // 登录态可能是 lginfo / addinfo，也可能只是单独一枚 token。
                    requiredCookieKeys: ["lginfo", "addinfo", "token"],
                    accountIdKeys: [],
                    // 主域在前：手机版登录页会把 token 写在 .zaimanhua.com 上，另两个域是备用。
                    cookieDomains: ["m.zaimanhua.com", "i.zaimanhua.com", "zaimanhua.com"],
                    initialHint: "账号密码或手机验证码都行",
                    // 账号 id 不在 Cookie 里（要拿 JWT 问 userInfo/get），只能走服务端解析。
                    resolve: { cookies in await ZaimanhuaDriver.resolveProfile(cookies) },
                    reloginId: reloginPlatformId,
                    onSuccess: { cookies, accountId in
                        writeZaimanhuaAccount(cookies: cookies, accountId: accountId)
                    }
                )
            } else if platform == .oppo {
                WebLoginSheet(
                    platform: .oppo,
                    // 照上游：欢太账号登录页带 callback 指回积分商城活动页，登录完商城借这一跳把
                    // 会话 Cookie 落到 hd.opposhop.cn / msec.opposhop.cn 上。
                    startURL: URL(string: OppoDriver.loginURL)!,
                    // 会话 Cookie 名上游没公开核实过：不猜名字，只看主域 hd.opposhop.cn 上有没有 Cookie
                    // （id.oppo.com 未登录时也会下发匿名 Cookie，不能当登录态）。
                    requiredCookieKeys: [],
                    accountIdKeys: [],
                    cookieDomains: OppoDriver.cookieDomains,
                    initialHint: "手机号 + 短信验证码登录欢太账号，登完自动跳回积分商城",
                    // 登录页是响应式的：手机 UA / 手机视口宽度只出手机版（没有账号登录入口），
                    // 照上游用电脑版 UA + 1200px 桌面视口。
                    useDesktopUA: true,
                    resolve: { cookies in await OppoDriver.resolveProfile(cookies) },
                    diagnose: { cookies in await OppoDriver.resolveFailureText(cookies) },
                    credentialCheck: { cookies in !cookies.isEmpty },
                    credentialDomains: [OppoDriver.credentialDomain],
                    desktopViewportWidth: 1200,
                    reloginId: reloginPlatformId,
                    onSuccess: { cookies, accountId in
                        writeOppoAccount(cookies: cookies, accountId: accountId)
                    }
                )
            } else if platform == .bilibili {
                WebLoginSheet(
                    platform: .bilibili,
                    startURL: URL(string: "https://passport.bilibili.com/login")!,
                    requiredCookieKeys: ["SESSDATA"],
                    accountIdKeys: ["DedeUserID"],
                    cookieDomains: ["bilibili.com"],
                    reloginId: reloginPlatformId
                ) { cookies, accountId in
                    let account = PlatformAccount(
                        platform: .bilibili,
                        accountId: accountId,
                        displayName: "哔哩哔哩 \(accountId)",
                        cookies: cookies.filter { !$0.value.isEmpty },
                        addedAt: Date(),
                        enabled: true
                    )
                    guard let saved = PlatformAccountStore.upsert(account) else {
                        errorText = Self.writeFailedText
                        return
                    }
                    guard PlatformAccountStore.setCookies(saved.id, account.cookies) else {
                        errorText = Self.writeFailedText
                        return
                    }
                    LogStore.info("bilibili", "网页登录写入账号 \(LogStore.maskId(accountId))")
                    onFinished(saved.display)
                }
            } else {
            WebLoginSheet(
                platform: .mihoyo,
                startURL: URL(string: "https://user.mihoyo.com/#/login/captcha")!,
                requiredCookieKeys: ["ltoken_v2", "ltoken"],
                accountIdKeys: ["ltuid_v2", "ltuid", "account_id_v2", "account_id", "stuid"],
                cookieDomains: ["mihoyo.com", "miyoushe.com"],
                reloginId: reloginPlatformId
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
                guard let saved = PlatformAccountStore.upsert(account) else {
                    errorText = Self.writeFailedText
                    return
                }
                guard PlatformAccountStore.setCookies(saved.id, normalized) else {
                    errorText = Self.writeFailedText
                    return
                }
                LogStore.info("mihoyo", "网页登录写入账号 \(LogStore.maskId(accountId)) 有 ltoken=\(normalized["ltoken"] != nil)")
                onFinished("米游社 \(accountId)")
            }
            }
        }
    }

    /// vivo 社区账号落库：refresh_token 是登录态，uid 与昵称由 resolve 给出，昵称后台再补一次。
    private func writeVivoAccount(cookies: [String: String], accountId: String) {
        let clean = cookies.filter { !$0.value.isEmpty }
        let account = PlatformAccount(
            platform: .vivo,
            accountId: accountId,
            displayName: "vivo社区账号",
            cookies: clean,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, clean) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("vivo", "网页登录写入账号 \(LogStore.maskId(accountId))")
        finishAfterProfile(saved) {
            if let profile = await VivoDriver.resolveProfile(clean),
               let name = profile.name, !name.isEmpty {
                PlatformAccountStore.rename(saved.id, name)
            }
        }
    }

    /// 后台补昵称：查完再以最终显示名回调，列表不会停在占位名；查不到也照常收尾。
    private func finishAfterProfile(_ saved: PlatformAccount, _ work: @escaping () async -> Void) {
        message = "正在读取账号信息…"
        Task { @MainActor in
            await work()
            let finalName = PlatformAccountStore.find(saved.id)?.display ?? saved.display
            message = nil
            onFinished(finalName)
        }
    }

    /// 再漫画账号落库：Cookie 里的 JWT 是登录态，uid 由 resolve 给出，昵称后台再补一次。
    private func writeZaimanhuaAccount(cookies: [String: String], accountId: String) {
        let clean = cookies.filter { !$0.value.isEmpty }
        let account = PlatformAccount(
            platform: .zaimanhua,
            accountId: accountId,
            displayName: "再漫画账号",
            cookies: clean,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, clean) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("zaimanhua", "网页登录写入账号 \(LogStore.maskId(accountId))")
        finishAfterProfile(saved) {
            if let profile = await ZaimanhuaDriver.resolveProfile(clean),
               let name = profile.name, !name.isEmpty {
                PlatformAccountStore.rename(saved.id, name)
            }
        }
    }

    /// OPPO 商城账号落库：商城 Cookie 是登录态，uid 与会员名由 resolve（member/check）给出，昵称后台再补一次。
    private func writeOppoAccount(cookies: [String: String], accountId: String) {
        let clean = cookies.filter { !$0.value.isEmpty }
        let account = PlatformAccount(
            platform: .oppo,
            accountId: accountId,
            displayName: "OPPO商城账号",
            cookies: clean,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, clean) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("oppo", "网页登录写入账号 \(LogStore.maskId(accountId))")
        finishAfterProfile(saved) {
            if let profile = await OppoDriver.resolveProfile(clean),
               let name = profile.name, !name.isEmpty {
                PlatformAccountStore.rename(saved.id, name)
            }
        }
    }

    /// 网易云账号落库：MUSIC_U 是登录态，id 先用派生值，真实数字 id 与昵称后台补。
    private func writeNeteaseAccount(cookies: [String: String], accountId: String) {
        let clean = cookies.filter { !$0.value.isEmpty }
        let account = PlatformAccount(
            platform: .netease,
            accountId: accountId,
            displayName: "网易云账号",
            cookies: clean,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, clean) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("netease", "网页登录写入账号 \(LogStore.maskId(accountId))")
        finishAfterProfile(saved) {
            if let info = await NeteaseDriver.account(clean) {
                if let nickname = info.nickname, !nickname.isEmpty {
                    PlatformAccountStore.rename(saved.id, nickname)
                }
                LogStore.info("netease", "读到账号 uid=\(LogStore.maskId(info.id))")
            }
        }
    }

    /// 什么值得买账号落库：只需要一枚 sess；真实 smzdm_id 与昵称后台补。
    private func writeSmzdmAccount(cookies: [String: String], accountId: String) {
        let clean = cookies.filter { !$0.value.isEmpty }
        let account = PlatformAccount(
            platform: .smzdm,
            accountId: accountId,
            displayName: "什么值得买账号",
            cookies: clean,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, clean) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("smzdm", "网页登录写入账号 \(LogStore.maskId(accountId))")
        finishAfterProfile(saved) {
            if case .ok(let profile) = await SmzdmDriver.profileState(clean) {
                if let name = profile.name, !name.isEmpty {
                    PlatformAccountStore.rename(saved.id, name)
                    LogStore.info("smzdm", "读到昵称 \(LogStore.maskId(name))")
                }
                PlatformAccountStore.setCookies(saved.id, profile.cookies)
            }
        }
    }

    /// 杉果账号落库：access_token 是 Bearer，Cookie 里的 id 就是账号标识。
    private func writeSonkwoAccount(cookies: [String: String], accountId: String) {
        let clean = cookies.filter { !$0.value.isEmpty }
        let account = PlatformAccount(
            platform: .sonkwo,
            accountId: accountId,
            displayName: "杉果账号",
            cookies: clean,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, clean) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("sonkwo", "网页登录写入账号 \(LogStore.maskId(accountId))")
        onFinished(saved.display)
    }

    /// 微博账号落库：SUB 是密码等价物，id 用它的哈希；昵称后台补，拿不到不影响签到。
    private func writeWeiboAccount(cookies: [String: String], accountId: String) {
        let clean = cookies.filter { !$0.value.isEmpty }
        let account = PlatformAccount(
            platform: .weibo,
            accountId: accountId,
            displayName: "微博账号",
            cookies: clean,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, clean) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("weibo", "网页登录写入账号 \(LogStore.maskId(accountId))")
        finishAfterProfile(saved) {
            // 昵称必须真读到才算登录成功，所以这里只是补显示名。
            if let profile = await WeiboDriver.profile(clean), !profile.name.isEmpty {
                PlatformAccountStore.rename(saved.id, profile.name)
                LogStore.info("weibo", "读到微博昵称 \(LogStore.maskId(profile.name)) uid=\(LogStore.maskId(profile.uid))")
            }
        }
    }

    /// 贴吧账号落库：BDUSS 是密码等价物，id 用它的哈希，显示名取不到昵称就用 id 尾号。
    /// 百度网盘账号落库：和贴吧同一张通行证、同一个 BDUSS 哈希当 id，
    /// 但平台不同，各自一个账号条目，签到记录也分开算。
    private func writeWorkBuddyAccount(cookies: [String: String], accountId: String, name: String?) {
        let fallbackName: String
        if WorkBuddyDriver.regionOf(cookies) == .intl {
            let uid = WorkBuddyDriver.uidOf(cookies) ?? accountId
            let short = uid.count > 12 ? String(uid.prefix(12)) + "…" : uid
            fallbackName = "WorkBuddy 国际版 \(short)"
        } else {
            fallbackName = "WorkBuddy \(accountId)"
        }
        let account = PlatformAccount(
            platform: .workbuddy,
            accountId: accountId,
            displayName: name ?? fallbackName,
            cookies: cookies,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, cookies) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("workbuddy", "插件授权写入账号 \(LogStore.maskId(accountId))")
        onFinished(saved.display)
    }

    private func writeBaiduPanAccount(cookies: [String: String], accountId: String) {
        let clean = cookies.filter { !$0.value.isEmpty }
        let account = PlatformAccount(
            platform: .baidupan,
            accountId: accountId,
            displayName: "百度网盘账号",
            cookies: clean,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, clean) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("baidupan", "网页登录写入账号 \(LogStore.maskId(accountId))")
        // 昵称能读到就补上，读不到不影响签到。
        finishAfterProfile(saved) {
            if let profile = await BaiduPanDriver.resolveProfile(clean),
               let name = profile.name, !name.isEmpty {
                PlatformAccountStore.rename(saved.id, name)
                LogStore.info("baidupan", "读到网盘昵称 \(LogStore.maskId(name))")
            }
        }
    }

    private func writeTiebaAccount(cookies: [String: String], accountId: String, name: String?) {
        let clean = cookies.filter { !$0.value.isEmpty }
        let account = PlatformAccount(
            platform: .tieba,
            accountId: accountId,
            displayName: name ?? "百度贴吧 \(accountId.prefix(6))",
            cookies: clean,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, clean) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("tieba", "网页登录写入账号 \(LogStore.maskId(accountId))")
        // 昵称能拿到就补上，拿不到不影响签到。
        finishAfterProfile(saved) {
            if let name = await TiebaDriver.userName(clean), !name.isEmpty {
                PlatformAccountStore.rename(saved.id, name)
                LogStore.info("tieba", "读到贴吧昵称 \(LogStore.maskId(name))")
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
        case (.kuro, .web):
            return "在库街区官方网页里登录（页面自带人机验证，滑块在网页里完成），App 从登录态里读回 token。这是上游推荐的方式。登录后按绑定的角色签到：鸣潮、战双各算一项，没绑角色的那项自动跳过。"
        case (.bilibili, .qr):
            return "用手机上的哔哩哔哩 App 扫二维码，不需要输入密码。登录后默认执行：观看视频、漫画签到、大会员权益；分享视频默认关。"
        case (.bilibili, _):
            return "在 B 站官方登录页用手机号登录（上游的备用通道）。注意：没注册过的手机号会被 B 站自动注册成新账号。"
        case (.mihoyo, .web):
            return "米哈游通行证官方页面，登录后自动读取凭据。能拿全 ltoken 与 cookie_token，游戏签到才能跑。页面不会记住登录状态，换号不会自动登进上一个。"
        case (.mihoyo, _):
            return "用米游社 App 扫码，能跑原神酒馆打卡领米游币。游戏签到还需要 ltoken，扫完再来一次网页登录。"
        default:
            return ""
        }
    }

    // MARK: 粘贴凭据（起点读书）

    /// 起点没有网页签到入口，签到只在 App 里，所以只能抓一次包。
    /// 面板只做一件事：把抓包原文粘进来 → 解析四项 → 问一次服务端拿账号 id → 落库。
    private var pastePanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("从起点 App 抓一次包，复制两段东西")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                Text("1. 打开抓包工具（Stream / Charles / Surge 都行），让手机上所有请求都经过它。")
                Text("2. 打开起点 App → 我的 → 福利中心，点一下「签到」再返回，让请求发生。")
                Text("3. 找到域名是 `h5.if.qidian.com` 的那条请求，把它的 **Cookie** 整段和请求头里的 **SDKSign** 一起复制。")
                Text("4. 粘到下面。整段 cURL、几行请求头、或一行 Cookie 都能识别，App 自己挑出需要的四项。")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            TextEditor(text: $pasteText)
                .font(.system(.footnote, design: .monospaced))
                .frame(minHeight: 160)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            Button {
                applyPaste()
            } label: {
                HStack(spacing: 8) {
                    if pasteRunning { ProgressView().controlSize(.small) }
                    Text(pasteRunning ? "正在解析…" : "解析并添加")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(pasteRunning || pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Text("抓不到也没关系：这一项可以跳过，其它平台照常能签。起点凭据（`ywkey`）会过期，过期后回到这里重新粘一次。")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func applyPaste() {
        let cookies = QidianDriver.parseCredentials(pasteText)
        guard QidianDriver.loginInfo(cookies) != nil else {
            errorText = "没解析出可用的四项凭据（QDInfo / SDKSign / ywkey / ywguid）。检查一下是不是把 Cookie 整段和 SDKSign 都复制全了——只复制 Cookie 是不够的。"
            return
        }
        pasteRunning = true
        Task {
            let profile = await QidianDriver.profile(cookies)
            await MainActor.run {
                pasteRunning = false
                guard let profile else {
                    errorText = "凭据解析出来了，但服务端没认出这个账号（可能已经过期，或者抓的是另一个号的包）。在起点 App 里重新抓一次再试。"
                    return
                }
                writeQidianAccount(cookies: cookies, accountId: profile.accountId, name: profile.name)
            }
        }
    }

    /// 起点账号落库：四项凭据整体存钥匙串，账号 id 用服务端给的 UserId（稳定，换 ywkey 也不变）。
    private func writeQidianAccount(cookies: [String: String], accountId: String, name: String?) {
        let clean = cookies.filter { !$0.value.isEmpty }
        let account = PlatformAccount(
            platform: .qidian,
            accountId: accountId,
            displayName: name.flatMap { $0.isEmpty ? nil : $0 } ?? "起点读书账号",
            cookies: clean,
            addedAt: Date(),
            enabled: true
        )
        guard let saved = PlatformAccountStore.upsert(account) else {
            errorText = Self.writeFailedText
            return
        }
        guard PlatformAccountStore.setCookies(saved.id, clean) else {
            errorText = Self.writeFailedText
            return
        }
        LogStore.info("qidian", "粘贴凭据写入账号 \(LogStore.maskId(accountId))")
        onFinished(saved.display)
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

        do {
            // 先记下登录前有哪些号：登录成功本身会写一次钥匙串，写完之后就分不清新旧了。
            let before = Set(AccountStore.all().map(\.id))
            let config = try await heyboxLogin.verify(code: sms)
            code = ""
            // 判重口径和网页、扫码两条路一致。
            let verdict = DuplicateCheck.outcome(
                existing: Set(before.map { DuplicateCheck.id(platform: "heybox", accountId: $0) }),
                candidate: DuplicateCheck.id(platform: "heybox", accountId: config.session.heyboxId),
                reloginId: reloginPlatformId
            )
            switch verdict {
            case .alreadyAdded(let id):
                prompt = CommitPrompt(kind: .alreadyAdded, accountId: id)
                return
            case .otherAccount(let id):
                // 这条路的凭据在 verify 里已经写进钥匙串了，撤不回来，只能事后说清楚。
                prompt = CommitPrompt(kind: .otherAccountAdded, accountId: id)
                return
            case .proceed:
                break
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

    /// 夸克：没有网页可登，只要一次抓包链接。粘进来当场调一次接口验参数。
    private var webPanel: some View {
        VStack(spacing: 14) {
            PrimaryButton("打开登录页") {
                showWebLogin = true
            }
        }
    }
}
