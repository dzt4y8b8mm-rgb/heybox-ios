import Foundation
import SwiftUI
import CryptoKit
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - 平台定义

/// 支持的所有平台。小黑盒走原来的专用通道（StoredAccount + HeyboxClient），
/// 其余平台走这里的通用通道（PlatformAccount + PlatformDriver）。
enum PlatformKind: String, Codable, CaseIterable, Identifiable {
    case heybox
    case bilibili
    case tieba
    case netease
    case mihoyo
    case skland
    case kuro
    case sonkwo
    case weibo
    case smzdm
    case cloud189
    /// 夸克网盘：官方扫码换 service_ticket，签到时本地现算 kps/sign/vcode。
    case quark
    /// vivo 社区：网页登录拿社区 Cookie，`signIn/querySignInfo` 每日签到。
    case vivo
    /// 再漫画：手机版网页登录拿 Bearer JWT，`task/sign_in` 每日签到并领签到积分。
    case zaimanhua
    /// 百度网盘：网页登录（同一套百度通行证）拿 BDUSS，成长值签到 / 每日答题 / PC 积分签到三槽。
    case baidupan
    /// 起点读书：没有网页签到入口，粘贴抓包拿到的 QDInfo / SDKSign / ywkey / ywguid 四项后签到。
    case qidian
    /// WorkBuddy：OAuth 插件授权拿令牌，`billing/meter` 的每日签到一槽（成长中心单独排期）。
    case workbuddy
    /// OPPO 商城：网页登录（欢太账号）拿商城 Cookie，积分商城活动页解析出签到 id 后签到 + 领累计奖。
    case oppo

    var id: String { rawValue }

    var label: String {
        switch self {
        case .heybox: return "小黑盒"
        case .bilibili: return "哔哩哔哩"
        case .tieba: return "百度贴吧"
        case .netease: return "网易云音乐"
        case .mihoyo: return "米游社"
        case .skland: return "森空岛"
        case .kuro: return "库街区"
        case .sonkwo: return "杉果"
        case .weibo: return "微博"
        case .smzdm: return "什么值得买"
        case .cloud189: return "天翼云盘"
        case .quark: return "夸克网盘"
        case .vivo: return "vivo社区"
        case .zaimanhua: return "再漫画"
        case .baidupan: return "百度网盘"
        case .qidian: return "起点读书"
        case .workbuddy: return "WorkBuddy"
        case .oppo: return "OPPO商城"
        }
    }

    /// 这个平台在 iOS 版里是否已经能登录 + 跑日常。
    var available: Bool {
        switch self {
        case .heybox, .bilibili, .mihoyo, .kuro, .tieba, .weibo, .sonkwo, .smzdm, .skland,
             .netease, .cloud189, .quark, .vivo, .zaimanhua, .baidupan, .qidian,
             .workbuddy, .oppo: return true
        default: return false
        }
    }

    var symbol: String {
        switch self {
        case .heybox: return "shippingbox.fill"
        case .bilibili: return "play.tv.fill"
        case .tieba: return "bubble.left.and.bubble.right.fill"
        case .netease: return "music.note"
        case .mihoyo: return "gamecontroller.fill"
        case .skland: return "cube.transparent.fill"
        case .kuro: return "waveform.path"
        case .sonkwo: return "bag.fill"
        case .weibo: return "eye.fill"
        case .smzdm: return "tag.fill"
        case .cloud189: return "cloud.fill"
        case .quark: return "square.stack.3d.up.fill"
        case .vivo: return "bolt.horizontal.fill"
        case .zaimanhua: return "book.fill"
        case .baidupan: return "externaldrive.fill"
        case .qidian: return "books.vertical.fill"
        case .workbuddy: return "sparkles"
        case .oppo: return "cart.fill"
        }
    }

    var tint: Color {
        switch self {
        case .heybox: return Color(red: 0.87, green: 0.55, blue: 0.22)
        case .bilibili: return Color(red: 0.00, green: 0.63, blue: 0.84)
        case .tieba: return Color(red: 0.20, green: 0.52, blue: 1.00)
        case .netease: return Color(red: 0.76, green: 0.05, blue: 0.05)
        case .mihoyo: return Color(red: 0.29, green: 0.56, blue: 0.89)
        case .skland: return Color(red: 0.35, green: 0.38, blue: 0.42)
        case .kuro: return Color(red: 0.15, green: 0.32, blue: 0.55)
        case .sonkwo: return Color(red: 0.90, green: 0.35, blue: 0.20)
        case .weibo: return Color(red: 0.90, green: 0.25, blue: 0.15)
        case .smzdm: return Color(red: 0.93, green: 0.28, blue: 0.26)
        case .cloud189: return Color(red: 0.13, green: 0.45, blue: 0.85)
        case .quark: return Color(red: 0.20, green: 0.36, blue: 0.94)
        case .vivo: return Color(red: 0.26, green: 0.38, blue: 0.95)
        case .zaimanhua: return Color(red: 0.96, green: 0.45, blue: 0.30)
        case .baidupan: return Color(red: 0.18, green: 0.42, blue: 0.90)
        case .qidian: return Color(red: 0.69, green: 0.22, blue: 0.20)
        case .workbuddy: return Color(red: 0.35, green: 0.30, blue: 0.85)
        case .oppo: return Color(red: 0.18, green: 0.62, blue: 0.36)
        }
    }

    /// 任务槽。每个平台自己定义，界面按顺序渲染。
    var taskSlots: [String] {
        switch self {
        case .heybox: return ["sign", "1", "31", "19"]
        case .bilibili: return ["watch", "manga", "vip", "share"]
        case .mihoyo: return ["bbs", "genshin", "hkrpg", "zzz", "bh3", "hyg"]
        case .kuro: return ["wuthering", "pgr"]
        case .tieba: return ["sign"]
        case .weibo: return ["topics"]
        case .sonkwo: return ["clock_in"]
        case .smzdm: return ["checkin"]
        case .skland: return ["arknights", "endfield"]
        case .netease: return ["sign", "yunbei", "vip"]
        case .cloud189: return ["sign"]
        case .quark: return ["sign"]
        case .vivo: return ["checkin"]
        case .zaimanhua: return ["checkin"]
        case .baidupan: return ["growth", "answer", "points"]
        case .qidian: return ["checkin"]
        case .workbuddy: return ["checkin"]
        case .oppo: return ["checkin"]
        default: return []
        }
    }

    var taskTitles: [String: String] {
        switch self {
        case .heybox:
            return ["sign": "每日签到", "1": "分享帖子", "31": "分享评论", "19": "分享游戏"]
        case .bilibili:
            return ["watch": "观看视频", "manga": "漫画签到", "vip": "大会员权益", "share": "分享视频"]
        case .mihoyo:
            return [
                "bbs": "原神酒馆打卡领米游币", "genshin": "原神", "hkrpg": "崩铁",
                "zzz": "绝区零", "bh3": "崩坏3", "hyg": "星布谷地"
            ]
        case .kuro:
            return ["wuthering": "鸣潮", "pgr": "战双"]
        case .tieba:
            return ["sign": "贴吧签到"]
        case .weibo:
            return ["topics": "超话签到"]
        case .sonkwo:
            return ["clock_in": "每日签到"]
        case .smzdm:
            return ["checkin": "每日签到"]
        case .skland:
            return ["arknights": "明日方舟", "endfield": "终末地"]
        case .netease:
            return ["sign": "成长值签到", "yunbei": "云贝签到", "vip": "黑胶乐签"]
        case .cloud189:
            return ["sign": "每日签到"]
        case .quark:
            return ["sign": "每日签到"]
        case .vivo:
            // vivo 社区 App 里有三个独立签到（社区签到抽奖 / V币商城 / 成长等级），
            // 这一槽只对应官网社区那个「签到抽奖」，标题写清范围，避免用户以为全签了。
            return ["checkin": "社区签到"]
        case .zaimanhua:
            return ["checkin": "每日签到"]
        case .baidupan:
            // 三槽对应的奖励不同：成长值走会员成长任务，答题 3 点，积分签到每天一次。
            return ["growth": "成长值签到", "answer": "每日答题", "points": "积分签到"]
        case .qidian:
            return ["checkin": "每日签到"]
        case .workbuddy:
            // 成长中心（六个动态槽）按拍板不进首批，这一槽只对应计费中心的每日签到。
            return ["checkin": "每日签到"]
        case .oppo:
            // 只做积分商城的每日签到（累计签到奖励随签到一起领），任务中心 / 抽奖 / 浏览商品不做。
            return ["checkin": "每日签到"]
        default:
            return [:]
        }
    }

    /// 默认不跑的任务。账号第一次进来（还没动过开关）时按这个算；
    /// 用户手动开过之后以保存的选择为准，这里不再影响。
    ///
    /// B 站「分享视频」会发一条公开动态，米游社「崩坏3」没角色就白占一格完成度，
    /// 这两项默认关，和账号页添加时的说明一致。
    var defaultOffSlots: Set<String> {
        switch self {
        case .bilibili: return ["share"]
        case .mihoyo: return ["bh3"]
        // 黑胶乐签照上游 vipSign 默认关：没开它的人不会被多打一组 weapi 请求。
        case .netease: return ["vip"]
        default: return []
        }
    }

    /// 收益单位（余额卡上的那行小字）。
    var balanceUnit: String {
        switch self {
        case .heybox: return "H 币"
        case .bilibili: return "B 币"
        case .mihoyo: return "米游币"
        // 库街区一个账号可能两个游戏都签，货币不同，不能只写星声。
        case .kuro: return "星声 / 螺母"
        case .tieba: return "已签到吧"
        case .weibo: return "已签超话"
        case .sonkwo: return "果豆"
        case .smzdm: return "积分"
        // 天翼没有「余额」，只有签到送的存储空间与账号总容量。
        case .cloud189: return "总容量 (MB)"
        case .quark: return "总容量 (MB)"
        case .vivo: return "积分"
        case .zaimanhua: return "积分"
        case .baidupan: return "积分"
        // 起点余额「点币」的单位上游没写清，0.25.0 不展示余额；这里保留一个名字备用。
        case .qidian: return "点币"
        case .workbuddy: return "积分"
        case .oppo: return "积分"
        default: return "余额"
        }
    }
}

/// 一个非小黑盒平台账号。cookies 等价于登录凭据，整体只落钥匙串。
struct PlatformAccount: Codable, Identifiable, Equatable {
    var platform: PlatformKind
    var accountId: String
    var displayName: String
    var cookies: [String: String]
    var addedAt: Date
    var enabled: Bool

    var id: String { "\(platform.rawValue):\(accountId)" }

    var display: String {
        if !displayName.isEmpty { return displayName }
        // 贴吧的 accountId 是 BDUSS 哈希，读不出来源，别塞进名字里。
        return platform == .tieba ? "百度贴吧账号" : "\(platform.label) \(accountId.shortId)"
    }

    /// 列表里统一遮成「前 2 位***后 2 位」：长短一致、不撑行，也顺带不把完整账号 id 摊在屏幕上。
    var subtitle: String {
        "ID \(accountId.maskedId)"
    }

    /// 二级页才显示完整 id。
    var fullIdText: String {
        "ID \(accountId)"
    }
}

extension String {
    /// 列表里的 id：前 2 位 + `***` + 后 2 位，所有账号看起来一样长。
    var maskedId: String {
        guard count > 5 else { return self }
        return String(prefix(2)) + "***" + String(suffix(2))
    }

    /// 超过 14 个字符就在中间省略，列表/标题里够看又不撑行。
    var shortId: String {
        guard count > 14 else { return self }
        return String(prefix(6)) + "…" + String(suffix(4))
    }
}

/// 账号标识的稳定派生：不把凭据明文写进账号列表。
enum AccountHash {
    static func short(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }
}

// MARK: - 账号存储

enum PlatformAccountStore {

    private static let storeKey = "platform-accounts"

    /// 串行队列：见 `AccountStore` 的说明。快捷指令并发跑多账号时会同时写这里，
    /// 没有这把锁就是「后写的整段覆盖先写的」，一个账号的 cookie 直接消失。
    private static let queue = DispatchQueue(label: "cn.heybox.store.platform-account")
    /// 存储后端：生产是钥匙串，测试换 `MemoryBackend`。
    static var backend: StoreBackend = KeychainBackend()

    static func all() -> [PlatformAccount] { queue.sync { allLocked() } }

    /// 无锁读：只允许在 `queue` 内部调用。
    private static func allLocked() -> [PlatformAccount] {
        guard let data = backend.read(storeKey),
              let list = try? JSONDecoder().decode([PlatformAccount].self, from: data) else {
            return []
        }
        return list.sorted { $0.addedAt < $1.addedAt }
    }

    static func find(_ id: String) -> PlatformAccount? {
        all().first { $0.id == id }
    }

    static func enabled() -> [PlatformAccount] {
        all().filter { $0.enabled }
    }

    /// 返回 nil 表示没写进去——调用方要弹窗，不能当成添加成功。
    @discardableResult
    static func upsert(_ account: PlatformAccount) -> PlatformAccount? {
        queue.sync {
            var list = allLocked()
            let index: Int
            if let existing = list.firstIndex(where: { $0.id == account.id }) {
                var merged = account
                merged.addedAt = list[existing].addedAt
                merged.enabled = list[existing].enabled
                // 重新登录同一个账号时，备注名是用户自己起的，不能被登录返回的默认名冲掉。
                merged.displayName = list[existing].displayName
                list[existing] = merged
                index = existing
            } else {
                list.append(account)
                index = list.count - 1
            }
            guard saveLocked(list) else { return nil }
            return list[index]
        }
    }

    @discardableResult
    static func setCookies(_ id: String, _ cookies: [String: String]) -> Bool {
        queue.sync {
            var list = allLocked()
            guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
            list[index].cookies = cookies
            return saveLocked(list)
        }
    }

    @discardableResult
    static func setEnabled(_ id: String, _ enabled: Bool) -> Bool {
        queue.sync {
            var list = allLocked()
            guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
            list[index].enabled = enabled
            return saveLocked(list)
        }
    }

    @discardableResult
    static func rename(_ id: String, _ name: String) -> Bool {
        queue.sync {
            var list = allLocked()
            guard let index = list.firstIndex(where: { $0.id == id }) else { return false }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            list[index].displayName = trimmed.isEmpty
                ? "\(list[index].platform.label) \(list[index].accountId)"
                : trimmed
            return saveLocked(list)
        }
    }

    @discardableResult
    static func remove(_ id: String) -> Bool {
        queue.sync {
            var list = allLocked()
            list.removeAll { $0.id == id }
            return saveLocked(list)
        }
    }

    /// 无锁写：只允许在 `queue` 内部调用。
    private static func saveLocked(_ list: [PlatformAccount]) -> Bool {
        guard let data = try? JSONEncoder().encode(list) else { return false }
        return backend.write(data, account: storeKey)
    }
}

// MARK: - 执行结果

enum PlatformTaskState: String, Codable {
    case waiting
    case executed
    case finish
    /// 这一项今天跑不了（没开通大会员、没绑角色、任务被默认关掉）。
    /// 不算失败，也不该算进完成度的分母。
    case skip
    /// 风控 / 人机验证暂停中：自动执行跳过，详情页开关置灰，完成度分母剔除。
    /// 与 `.skip` 不同，`skip` 只表示资格不适用；暂停是临时状态，手动执行仍可试一次。
    case paused

    var isDone: Bool { self == .finish }
}

struct PlatformRunResult {
    var success: Bool
    var summary: String
    var tasks: [String: PlatformTaskState] = [:]
    var rewards: [String: Int64] = [:]
    /// 奖励的显示名（键与 rewards 对应）：库街区每天的奖励材料会变，不能把名字写死。
    var labels: [String: String] = [:]
    var balance: Int64? = nil
    var error: String? = nil
    /// 失败分类，见 `FailureKind`。为 nil 表示这次不是失败（成功，或被 in-flight 挡下）。
    var errorKind: FailureKind? = nil
    /// 凭据失效：**只能由 `errorKind` 推导，不再是一个可以独立写错的布尔。**
    ///
    /// 以前它是独立字段，各处 `failure(..., expired: true)` 自己记，于是「断网误判成登录过期」
    /// 反复出现。现在只有 `.sessionExpired` 能让它为 true。
    var sessionExpired: Bool { errorKind == .sessionExpired }
    var refreshedCookies: [String: String]? = nil
    /// 这次根本没跑：同一个账号已经有一份执行在跑，被 `Inflight` 挡下了。
    /// 调用方看到它**不能记失败、不能 merge 记录**。
    var skipped: Bool = false
    /// 「请求成功、但没核对到账」的项（B 站观看/分享未结算、再漫画签到积分待重领）。
    /// 对应槽仍是未完成、照进分母；这里只负责让摘要与记录页说清是哪一项没核对上。
    /// 不放进 `errorKind`：它不是失败，报失败会让槽状态和完成度两头都错。
    var verifyNotes: [String] = []
    /// 断网预检没过：这次根本没发请求。
    ///
    /// **不是失败**——调用方看到它不能写当天记录、不能进完成度分母、不能挂锁屏实时活动、
    /// 不能记风控暂停；界面上按「网络未连接」弹一句就完事。
    var offline: Bool = false
    /// 需要用户去官方 App 手动处理的事：槽 → 给用户的一句话
    /// （如社区打卡要人机验证，去米游社 App 手动打卡一次）。
    /// 不算失败也不进摘要弹窗，持久化后显示在详情页「每日任务」下方的小卡片。
    var manualActions: [String: String] = [:]

    /// 带分类的失败。第一批起新代码都走这个。
    static func failure(_ message: String, kind: FailureKind) -> PlatformRunResult {
        PlatformRunResult(success: false, summary: message, error: message, errorKind: kind)
    }

    /// 旧签名：过渡期兼容，`expired: true` 等价 `.sessionExpired`，否则 `.unknown`。
    /// 第一批会逐平台换成 `failure(_:kind:)`；换完后 driver 里不应再出现 `expired: true`。
    static func failure(_ message: String, expired: Bool = false) -> PlatformRunResult {
        failure(message, kind: expired ? .sessionExpired : .unknown)
    }

    /// 同账号已有执行在跑：不是失败，是「这次没跑」。
    static func alreadyRunning() -> PlatformRunResult {
        PlatformRunResult(
            success: true,
            summary: "这个账号正在执行，已跳过本次重复触发",
            skipped: true
        )
    }

    /// 预检没过：这次没跑，也不算失败。`summary` 用给用户看的那一句。
    static func notConnected() -> PlatformRunResult {
        PlatformRunResult(
            success: false,
            summary: NetworkGate.offlineText,
            errorKind: nil,
            offline: true
        )
    }
}

/// 扫码登录的轮询状态。
enum QrPoll {
    case waiting
    case scanned
    case success(cookies: [String: String], accountId: String, displayName: String?)
    case expired
    case failed(String)
}

/// 平台驱动协议：加一个平台 = 实现一个 driver + 在 registry 里注册一行。
protocol PlatformDriver {
    static var platform: PlatformKind { get }
    /// 生成二维码，返回二维码内容（给 CIFilter 画）。
    func generateQR() async throws -> (url: String, key: String)
    /// 轮询扫码结果。
    func pollQR(key: String) async throws -> QrPoll
    /// 一次日常执行。`onStep` 上报每一槽的实时阶段（等待 / 执行中 / 完成 / 失败），
    /// 账号详情页靠它显示「转圈 / 勾 / 等待」。
    func runDaily(
        _ account: PlatformAccount,
        options: Set<String>,
        onStep: (@Sendable (String, TaskStatus) -> Void)?
    ) async -> PlatformRunResult
}

extension PlatformDriver {
    /// 不关心进度的调用方用这个，行为完全一样。
    func runDaily(_ account: PlatformAccount, options: Set<String>) async -> PlatformRunResult {
        await runDaily(account, options: options, onStep: nil)
    }
}

enum PlatformRegistry {
    static func driver(for platform: PlatformKind) -> PlatformDriver? {
        switch platform {
        case .bilibili: return BilibiliDriver()
        case .mihoyo: return MiHoYoDriver()
        case .kuro: return KuroDriver()
        case .tieba: return TiebaDriver()
        case .weibo: return WeiboDriver()
        case .sonkwo: return SonkwoDriver()
        case .smzdm: return SmzdmDriver()
        case .skland: return SklandDriver()
        case .netease: return NeteaseDriver()
        case .cloud189: return Cloud189Driver()
        case .quark: return QuarkDriver()
        case .vivo: return VivoDriver()
        case .zaimanhua: return ZaimanhuaDriver()
        case .baidupan: return BaiduPanDriver()
        case .qidian: return QidianDriver()
        case .workbuddy: return WorkBuddyDriver()
        case .oppo: return OppoDriver()
        default: return nil
        }
    }
}

// MARK: - 通用 HTTP

enum PlatformHTTP {

    struct Response {
        let status: Int
        let body: String
        let headers: [AnyHashable: Any]
        let cookies: [String: String]

        var json: [String: Any]? {
            guard let data = body.data(using: .utf8) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }

        var jsonObject: [String: Any] { json ?? [:] }

        func int(_ key: String) -> Int { (json?[key] as? NSNumber)?.intValue ?? 0 }
        func string(_ key: String) -> String { json?[key] as? String ?? "" }
        func data() -> [String: Any] { json?["data"] as? [String: Any] ?? [:] }
    }

    /// 独立会话：不读写系统 Cookie 存储，Cookie 全部由调用方显式传入，避免串号。
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func formEncode(_ text: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        allowed.insert(charactersIn: " ")
        return (text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text)
            .replacingOccurrences(of: " ", with: "+")
    }

    static func cookieHeader(_ cookies: [String: String]) -> String? {
        let pairs = cookies.filter { !$0.value.isEmpty }.map { "\($0.key)=\($0.value)" }
        return pairs.isEmpty ? nil : pairs.joined(separator: "; ")
    }

    static func request(
        _ url: String,
        method: String = "GET",
        form: [String: String]? = nil,
        bodyText: String? = nil,
        cookies: [String: String] = [:],
        headers: [String: String] = [:]
    ) async throws -> Response {
        guard let target = URL(string: url) else {
            throw PlatformError.message("地址无效")
        }
        var request = URLRequest(url: target)
        request.httpMethod = method
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let cookie = cookieHeader(cookies) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if let bodyText {
            request.httpBody = bodyText.data(using: .utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("text/plain; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            }
        }
        if let form {
            let body = form.map { "\(formEncode($0.key))=\(formEncode($0.value))" }.joined(separator: "&")
            request.httpBody = body.data(using: .utf8)
            // 调用方显式写了 Content-Type（库街区要带 charset=UTF-8）就照它的来，不覆盖。
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
        }
        // 每个请求都落一条：接口、状态码、耗时、脱敏后的响应体。
        // 排查"某个任务为什么没完成"时，缺的就是这一环。
        let startedAt = Date()
        let label = "\(method) \(LogStore.safePath(url))"
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
            LogStore.error("http", "\(label) ✗ \(ms)ms \(error.localizedDescription)")
            throw error
        }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
        let snippet = LogStore.redact(String(text.prefix(2000)))
        if status >= 400 || status == 0 {
            LogStore.warn("http", "\(label) → \(status) \(ms)ms \(snippet)")
        } else {
            LogStore.info("http", "\(label) → \(status) \(ms)ms \(snippet)")
        }
        var parsedCookies: [String: String] = [:]
        if let http {
            for cookie in HTTPCookie.cookies(withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:], for: target) {
                parsedCookies[cookie.name] = cookie.value
            }
        }
        let responseHeaders: [AnyHashable: Any] = http?.allHeaderFields ?? [:]
        return Response(status: status, body: text, headers: responseHeaders, cookies: parsedCookies)
    }

    /// 原始 JSON 体：米游社的扫码、社区打卡、游戏签到都吃这个。
    /// 发原文 body（不是表单、也不是 JSON）：夸克的 UOP 通道收的是加密后的 query 串。
    static func postText(
        _ url: String,
        body: String,
        cookies: [String: String] = [:],
        headers: [String: String] = [:]
    ) async throws -> Response {
        try await request(url, method: "POST", bodyText: body, cookies: cookies, headers: headers)
    }

    static func postJSON(
        _ url: String,
        body: String,
        cookies: [String: String] = [:],
        headers: [String: String] = [:]
    ) async throws -> Response {
        guard let target = URL(string: url) else { throw PlatformError.message("地址无效") }
        var request = URLRequest(url: target)
        request.httpMethod = "POST"
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let cookie = cookieHeader(cookies) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        request.httpBody = body.data(using: .utf8)
        if request.value(forHTTPHeaderField: "Content-Type") == nil {
            request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        }

        let startedAt = Date()
        let label = "POST \(LogStore.safePath(url))"
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
            LogStore.error("http", "\(label) ✗ \(ms)ms \(error.localizedDescription)")
            throw error
        }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let text = String(data: data, encoding: .utf8) ?? ""
        let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
        let snippet = LogStore.redact(String(text.prefix(2000)))
        if status >= 400 || status == 0 {
            LogStore.warn("http", "\(label) → \(status) \(ms)ms \(snippet)")
        } else {
            LogStore.info("http", "\(label) → \(status) \(ms)ms \(snippet)")
        }
        var parsedCookies: [String: String] = [:]
        if let http {
            for cookie in HTTPCookie.cookies(
                withResponseHeaderFields: http.allHeaderFields as? [String: String] ?? [:],
                for: target
            ) {
                parsedCookies[cookie.name] = cookie.value
            }
        }
        let responseHeaders: [AnyHashable: Any] = http?.allHeaderFields ?? [:]
        return Response(status: status, body: text, headers: responseHeaders, cookies: parsedCookies)
    }

    static func get(_ url: String, cookies: [String: String] = [:], headers: [String: String] = [:]) async throws -> Response {
        try await request(url, cookies: cookies, headers: headers)
    }

    static func postForm(_ url: String, form: [String: String], cookies: [String: String] = [:], headers: [String: String] = [:]) async throws -> Response {
        try await request(url, method: "POST", form: form, cookies: cookies, headers: headers)
    }
}

enum PlatformError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

// MARK: - 记录

/// 非小黑盒平台的一天一条记录。任务用平台自己的 id，不与小黑盒的四件混在一起。
struct PlatformDailyRecord: Codable, Identifiable {
    let account: String
    let day: String
    var tasks: [String: String]
    var summary: String
    var balance: Int64?
    /// 今日实际到手的东西（星声、米游币之类）；余额接口不存在时拿它顶上。
    var rewards: [String: Int64] = [:]
    /// 奖励的真实名字（键与 rewards 对应），接口当天给什么就显示什么。
    var labels: [String: String] = [:]
    var updatedAt: Date

    var id: String { "\(account)-\(day)" }

    init(account: String, day: String, tasks: [String: String], summary: String,
         balance: Int64?, updatedAt: Date) {
        self.account = account
        self.day = day
        self.tasks = tasks
        self.summary = summary
        self.balance = balance
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case account, day, tasks, summary, balance, rewards, labels, updatedAt
    }

    /// 缺字段按默认值补，避免旧记录整批解码失败被当成「没有记录」。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        account = try c.decodeIfPresent(String.self, forKey: .account) ?? ""
        day = try c.decodeIfPresent(String.self, forKey: .day) ?? ""
        tasks = try c.decodeIfPresent([String: String].self, forKey: .tasks) ?? [:]
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        balance = try c.decodeIfPresent(Int64.self, forKey: .balance)
        rewards = try c.decodeIfPresent([String: Int64].self, forKey: .rewards) ?? [:]
        labels = try c.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        updatedAt = (try? c.decodeIfPresent(Date.self, forKey: .updatedAt)).flatMap { $0 } ?? Date()
    }

    var doneCount: Int { tasks.values.filter { $0 == PlatformTaskState.finish.rawValue }.count }

    /// 只看启用的任务槽：关掉的任务不该拖累分母。
    func doneCount(in slots: Set<String>) -> Int {
        tasks.filter { slots.contains($0.key) && $0.value == PlatformTaskState.finish.rawValue }.count
    }

    /// 今天不适用（跳过）的槽，分母里要剔掉，否则没开通大会员的账号永远差一项。
    func isSkipped(_ slot: String) -> Bool {
        tasks[slot] == PlatformTaskState.skip.rawValue
    }

    /// 风控 / 人机验证暂停中的槽，和跳过一样不占分母。
    func isPaused(_ slot: String) -> Bool {
        tasks[slot] == PlatformTaskState.paused.rawValue
    }

    /// 真正计入分母的槽：启用，且今天没有标记跳过或暂停。
    /// 全被暂停时保留原槽，避免显示 0/0。
    func countedSlots(_ slots: Set<String>) -> Set<String> {
        let applicable = Set(slots.filter { !isSkipped($0) })
        return TaskPauseStore.countableSlots(applicable, excluding: Set(applicable.filter { isPaused($0) }))
    }

    /// 今日进度（分子/分母）。分母已经剔掉跳过的项。
    func progress(in slots: Set<String>) -> (done: Int, total: Int) {
        let counted = countedSlots(slots)
        return (doneCount(in: counted), counted.count)
    }

    func isDone(_ slot: String) -> Bool { tasks[slot] == PlatformTaskState.finish.rawValue }
}

enum PlatformRecordStore {

    private static let key = "platform-day-records"
    private static let keepDays = 120

    /// 串行队列：见 `AccountStore` 的说明。快捷指令并发跑多账号时会同时 merge，
    /// 没有这把锁就是「后写的整段覆盖先写的」，一个账号当天的记录直接消失。
    private static let queue = DispatchQueue(label: "cn.heybox.store.platform-record")
    /// 存储后端：生产是 UserDefaults（和改造前一致），测试换 `MemoryBackend`。
    static var backend: StoreBackend = UserDefaultsBackend()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func todayKey(_ date: Date = Date()) -> String {
        dayFormatter.string(from: date)
    }

    static func all() -> [PlatformDailyRecord] { queue.sync { allLocked() } }

    /// 无锁读：只允许在 `queue` 内部调用。
    private static func allLocked() -> [PlatformDailyRecord] {
        guard let data = backend.read(key),
              let list = try? JSONDecoder().decode([PlatformDailyRecord].self, from: data) else {
            return []
        }
        return list.filter { !$0.account.isEmpty && !$0.day.isEmpty }.sorted { $0.day > $1.day }
    }

    static func records(account: String) -> [PlatformDailyRecord] {
        all().filter { $0.account == account }
    }

    static func today(account: String) -> PlatformDailyRecord? {
        let day = todayKey()
        return all().first { $0.account == account && $0.day == day }
    }

    /// 合并一次执行结果：完成的任务只增不减，摘要取最新一次。
    @discardableResult
    static func merge(_ result: PlatformRunResult, account: String) -> PlatformDailyRecord {
        queue.sync {
            let day = todayKey()
            var list = allLocked()
            var record = list.first { $0.account == account && $0.day == day } ?? PlatformDailyRecord(
                account: account, day: day, tasks: [:], summary: "", balance: nil, updatedAt: Date()
            )

            for (slot, state) in result.tasks where state == .finish {
                record.tasks[slot] = PlatformTaskState.finish.rawValue
            }
            for (slot, state) in result.tasks where state == .skip {
                if record.tasks[slot] != PlatformTaskState.finish.rawValue {
                    record.tasks[slot] = PlatformTaskState.skip.rawValue
                }
            }
            for (slot, state) in result.tasks where state == .paused {
                if record.tasks[slot] != PlatformTaskState.finish.rawValue {
                    record.tasks[slot] = PlatformTaskState.paused.rawValue
                }
            }
            for (slot, state) in result.tasks where state == .executed {
                if record.tasks[slot] != PlatformTaskState.finish.rawValue {
                    record.tasks[slot] = PlatformTaskState.executed.rawValue
                }
            }
            if !result.summary.isEmpty { record.summary = result.summary }
            if let balance = result.balance { record.balance = balance }
            for (key, value) in result.rewards { record.rewards[key] = value }
            for (key, value) in result.labels where !value.isEmpty { record.labels[key] = value }
            record.updatedAt = Date()

            list.removeAll { $0.account == account && $0.day == day }
            list.append(record)

            var trimmed = list.sorted { $0.day > $1.day }
            if trimmed.count > keepDays * 4 { trimmed = Array(trimmed.prefix(keepDays * 4)) }
            if let data = try? JSONEncoder().encode(trimmed) {
                _ = backend.write(data, account: key)
            }
            return record
        }
    }

    /// 用户手动把某项任务打开：把今天这条记录里「不适用（跳过）」的旧判定撤掉，
    /// 否则界面上开着、分母里却还当它不存在，看起来就像开关没生效。
    static func clearSkip(account: String, slot: String) {
        queue.sync {
            let day = todayKey()
            var list = allLocked()
            guard let index = list.firstIndex(where: { $0.account == account && $0.day == day }) else { return }
            guard list[index].tasks[slot] == PlatformTaskState.skip.rawValue else { return }
            list[index].tasks.removeValue(forKey: slot)
            if let data = try? JSONEncoder().encode(list) {
                _ = backend.write(data, account: key)
            }
        }
    }

    /// 连续「今天该做的都做完」的天数，今天没完成不算断。
    /// 分母按每个记录自己的口径算（跳过的项剔除），所以没开通大会员的账号也能连上。
    static func streak(account: String, slots: Set<String>) -> Int {
        guard !slots.isEmpty else { return 0 }
        let doneDays = Set(
            records(account: account)
                .filter { record in
                    let p = record.progress(in: slots)
                    return p.total > 0 && p.done >= p.total
                }
                .map { $0.day }
        )
        guard !doneDays.isEmpty else { return 0 }

        var count = 0
        var day = Date()
        var skippedToday = false
        while count < 400 {
            let key = todayKey(day)
            if doneDays.contains(key) {
                count += 1
            } else if !skippedToday && Calendar.current.isDateInToday(day) {
                skippedToday = true
            } else {
                break
            }
            day = day.addingTimeInterval(-86_400)
        }
        return count
    }
}

// MARK: - 手动处理事项（详情页小卡片）

/// 「需要你手动处理」的持久化事项：槽 → 一句话。
///
/// 和 `RiskGuard`（账号级当日暂停）、`BiliShareGuard`（B 站分享 7 天暂停）分工：
/// 这里存 driver 在**一次成功/部分成功的结果里**带出来的槽级人工步骤，
/// 比如米游社社区打卡要人机验证（其它游戏照样签成功，结果不是失败，所以不能靠失败分类弹窗）。
/// 按账号持久化、跨天保留；对应槽成功 / 不适用 / 待补凭据（finish / skip / waiting）或账号删除时清掉。
enum ManualActionStore {

    /// 存储后端：生产是 UserDefaults，测试换 `MemoryBackend`。
    static var backend: StoreBackend = UserDefaultsBackend()
    private static let prefix = "platform-manual-actions-"
    private static let queue = DispatchQueue(label: "cn.heybox.store.manual-actions")

    /// 这个账号当前所有手动处理事项（槽 → 文案）。
    static func all(account: String) -> [String: String] {
        queue.sync { load(account) }
    }

    private static func load(_ account: String) -> [String: String] {
        guard let data = backend.read(prefix + account),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return map
    }

    private static func save(_ map: [String: String], account: String) {
        if map.isEmpty {
            backend.delete(prefix + account)
        } else if let data = try? JSONEncoder().encode(map) {
            _ = backend.write(data, account: prefix + account)
        }
    }

    /// 合并一次执行结果：成功 / 不适用 / 待补凭据的槽清掉旧提示，新带出来的手动事项写进去。
    static func merge(account: String, result: PlatformRunResult) {
        queue.sync {
            var map = load(account)
            for (slot, state) in result.tasks {
                switch state {
                case .finish, .skip, .waiting, .paused:
                    // 暂停说明已经由 TaskPauseStore 的暂停卡片接管，手动处理卡片让位，避免同一件事写两遍。
                    map.removeValue(forKey: slot)
                case .executed:
                    break
                }
            }
            for (slot, text) in result.manualActions where !text.isEmpty {
                map[slot] = text
            }
            save(map, account: account)
        }
    }

    static func clearAll(account: String) {
        queue.sync { save([:], account: account) }
    }
}

// MARK: - 二维码

/// 把字符串画成二维码。用 CIFilter 本地生成，不联网、不依赖第三方库。
struct QRCodeImage: View {

    let content: String
    var size: CGFloat = 220

    var body: some View {
        Group {
            if let image = Self.makeImage(content) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .padding(10)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(.secondarySystemBackground))
                    .frame(width: size, height: size)
                    .overlay(Text("二维码生成失败").font(.footnote).foregroundStyle(.secondary))
            }
        }
    }

    static func makeImage(_ content: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - 平台图标

/// 统一平台图标：圆角底色 + SF Symbol。小黑盒沿用原来的暖橙配色。
struct PlatformBadge: View {

    let platform: PlatformKind
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(platform.tint.opacity(0.18))
            Image(systemName: platform.symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(platform.tint)
        }
        .frame(width: size, height: size)
    }
}
