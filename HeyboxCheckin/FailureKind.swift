import Foundation

/// 失败按「用户接下来能做什么」分类，而不是按异常类型或 summary 文案分。
///
/// 为什么要有它：签到失败最怕「不知道怎么回事、也不知道要不要管」。网络问题等下一次
/// 就好，登录过期必须自己去重登，人机验证是自动签到永远过不去的一道墙。这三件事在通知、
/// 记录页、账号详情里必须长得不一样，否则用户只能猜。
///
/// 以前这件事是一个布尔 `sessionExpired`，由每个 driver 自己在 `failure(_:expired:)` 里记，
/// 于是「断网被误判成登录过期」修了三次（0.24.1、0.24.2 各一次，还有几处没修）。
/// 现在失败只有这一个分类出口，`sessionExpired` 由它推导，不再允许第二处独立写。
///
/// 口径说明（与上游 `huututu939/heybox-checkin` 的 `data/Failure.kt` 对照）：
/// - 本仓库分 9 类；上游的 `VERIFY`（请求发出去了但没核对到账）在第二批拆成独立的
///   `verify` 类。它**不走 `errorKind`**：这是「成功但没核对上」，不是请求失败，
///   由 `PlatformRunResult.verifyNotes` 带出去，对应槽仍算未完成、照进分母。
/// - `notApplicable` 与 `skipped` 不是一回事：`notApplicable` 是**平台说今天没有这项任务**
///   （如库里街区 1505 活动已结束），`skipped` 是**同账号正在别处跑、这次根本没发请求**。
///   两者都不算失败，但原因和处理完全不同，不要混用。
enum FailureKind: String, CaseIterable {
    /// 断网、DNS、超时、连接被重置：多半是环境问题，等自动重试。
    case network
    /// 429 或平台自己说「请求太频繁」：继续重试只会更糟。
    case rateLimited
    /// 403/412 风控挑战页、账号异常、被平台限制：先停，别连环打。
    case riskBlocked
    /// 登录态失效：不重登会一直失败。
    case sessionExpired
    /// 命中人机验证：自动签到过不去，只能人工处理一次。
    case captcha
    /// 平台明确说「今天没这项任务 / 活动已结束」：不是失败。
    case notApplicable
    /// 请求成功了、但没核对到账（B 站观看/分享未结算、再漫画签到积分待重领）。
    /// 不是请求失败，所以不通过 `errorKind` 报；由 `verifyNotes` 带出，下次执行复查一遍。
    case verify
    /// 5xx、返回无法解析、接口字段变了。
    case serverChanged
    case unknown

    /// 界面上的一句话类别名。
    var label: String {
        switch self {
        case .network: return "网络"
        case .rateLimited: return "限流"
        case .riskBlocked: return "风控"
        case .sessionExpired: return "登录"
        case .captcha: return "验证"
        case .notApplicable: return "不适用"
        case .verify: return "待核对"
        case .serverChanged: return "服务"
        case .unknown: return "其它"
        }
    }

    /// 只有登录失效才给「重新登录」入口。
    ///
    /// 这是「断网不提示重登」的结构性保证：`network` / `serverChanged` / `rateLimited`
    /// 在类型层就拿不到重登入口，界面不需要再自己判一遍。
    var needsRelogin: Bool { self == .sessionExpired }

    /// 值得**当场**自动重试的只有网络与限流（`RetryPolicy` 用这个白名单）。
    /// 登录要人重登、验证码要人去过、风控越试越重，重试只会空跑；
    /// `verify` 是「等下次执行复查」，不是当场再打一次，所以也不在这里。
    var canAutoRetry: Bool { self == .network || self == .rateLimited }

    /// 「成功但没核对到账」：下一轮执行再问一次平台，不当场重试。
    var needsVerify: Bool { self == .verify }

    /// 风控类失败后应暂停该账号一段时间，不在当次连环重试。
    var shouldPause: Bool { self == .riskBlocked }

    /// 这一类算不算「失败」。`notApplicable` 只是没这项任务，不该计入失败与分母。
    var isFailure: Bool { self != .notApplicable }

    /// 给用户看的下一步。记录页与通知共用这一份，避免两处各写一套文案。
    var guidance: String {
        switch self {
        case .network:
            return "网络未连接：先连上 Wi-Fi 或移动网络，再点「执行」重跑一次。飞行模式、信号弱、刚切网时最常见。"
        case .rateLimited:
            return "平台说请求太频繁，别连续手动点，等一会儿再试。"
        case .riskBlocked:
            return "平台判定这次请求有风险，先停一天再试；反复出现就到设置 → 运行状态做一次自检。"
        case .sessionExpired:
            return "点「重新登录」重新走一次登录，历史和定时任务都不会丢。"
        case .captcha:
            return "自动签到过不去这一关：打开对应平台的官方 App 手动签一次或过一次验证，之后盒签会恢复。"
        case .notApplicable:
            return "平台说今天没有这项任务，不用管。"
        case .verify:
            return "任务已提交但没核对到账，下次执行会再查一次；连续两天这样请贴日志。"
        case .serverChanged:
            return "平台返回的内容和预期不一样，可能接口改了；稍后会自动重试，一直这样就贴日志反馈。"
        case .unknown:
            return "可以点「立即重试」再跑一次；反复失败就到设置 → 运行状态做一次自检。"
        }
    }

    /// HTTP 状态码的通用归类。平台自己有更精确的错误码时，以平台的映射为准。
    static func fromHTTPStatus(_ status: Int) -> FailureKind {
        switch status {
        case 401: return .sessionExpired
        case 403, 412: return .riskBlocked
        case 408: return .network
        case 429: return .rateLimited
        case 500...599: return .serverChanged
        default: return .unknown
        }
    }

    /// 底层异常归类：URL 层错误一律算网络，其余留给各平台自己映射。
    static func from(_ error: Error) -> FailureKind {
        if error is URLError { return .network }
        return .unknown
    }
}
