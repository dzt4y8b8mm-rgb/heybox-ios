import Foundation

/// 账号在线状态。灰点 = 掉线/未确认，绿点 = 正常。
enum AccountStatus: Equatable {
    case unknown
    case checking
    case ok
    case expired
    case failed(String)

    var isOnline: Bool { self == .ok }

    var label: String {
        switch self {
        case .unknown: return "未检测"
        case .checking: return "检测中"
        case .ok: return "正常"
        case .expired: return "登录已失效"
        case .failed: return "网络异常"
        }
    }
}

/// 一次刷新的结果：登录是否有效 + 今天四个任务的完成情况 + H 币余额快照。
struct ProbeResult {
    let status: AccountStatus
    let snapshot: TaskSnapshot?
    let done: Set<TaskKind>
    let at: Date

    static func failed(_ status: AccountStatus) -> ProbeResult {
        ProbeResult(status: status, snapshot: nil, done: [], at: Date())
    }
}

/// 用「任务列表」这一个请求同时拿到三样东西：登录是否还有效、今天哪几件做完了、
/// 当前 H 币余额与经验。比单独再打一次 get_sign_state 更省请求。
enum AccountProbe {

    static func check(_ config: HeyboxConfig) async -> AccountStatus {
        await refresh(config).status
    }

    static func refresh(_ config: HeyboxConfig) async -> ProbeResult {
        let client = HeyboxClient(config: config)
        let masked = LogStore.maskId(config.session.heyboxId)
        do {
            let root = try await client.tasks()
            let snapshot = try TaskParser.snapshot(root, account: config.session.heyboxId)
            var done: Set<TaskKind> = []
            for kind in TaskKind.allCases where snapshot.isFinished(kind.taskId) {
                done.insert(kind)
            }
            LogStore.info("probe", "\(masked) → 正常，已完成 \(done.count)/4")
            return ProbeResult(status: .ok, snapshot: snapshot, done: done, at: Date())
        } catch let error as HeyboxError {
            let status = classify(error)
            LogStore.warn("probe", "\(masked) → \(status.label)：\(error.localizedDescription)")
            return .failed(status)
        } catch {
            let status = AccountStatus.failed(error.localizedDescription)
            LogStore.warn("probe", "\(masked) → \(status.label)：\(error.localizedDescription)")
            return .failed(status)
        }
    }

    private static func classify(_ error: HeyboxError) -> AccountStatus {
        switch error {
        case .sessionExpired, .deviceTokenInvalid:
            return .expired
        case .api(_, let status, _) where status == "relogin":
            return .expired
        default:
            return .failed(error.localizedDescription)
        }
    }
}

/// 只读探测的结论，外加这一步顺手换出来的新凭据。
///
/// 会刷新的平台（杉果、天翼、森空岛、夸克）探测一次就可能把旧的 refresh_token / cred /
/// 票据用掉换成新的。不写回的话，手里那张已经作废，下一趟探测就被判「登录已过期」。
/// 上游 `SessionHealth.rememberRefreshed` 就是这么修的。
struct ProbeOutcome {
    var status: AccountStatus
    var refreshed: [String: String]?

    init(_ status: AccountStatus, refreshed: [String: String]? = nil) {
        self.status = status
        self.refreshed = refreshed
    }
}

/// `PlatformCheckinService.inspect` 的返回：登录态 + 服务端能确认的完成项 + 要写回的凭据。
struct Inspection {
    var status: AccountStatus
    var done: Set<String>
    var refreshed: [String: String]?

    init(_ status: AccountStatus, done: Set<String> = [], refreshed: [String: String]? = nil) {
        self.status = status
        self.done = done
        self.refreshed = refreshed
    }
}
