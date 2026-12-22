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

/// 用最贴近实际执行的一步请求判断账号还能不能用。
/// get_sign_state 是签到前必调的接口：能正常返回就说明 pkey 和登录态都还在。
enum AccountProbe {

    static func check(_ config: HeyboxConfig) async -> AccountStatus {
        let client = HeyboxClient(config: config)
        let status: AccountStatus
        do {
            _ = try await client.signState()
            status = .ok
        } catch let error as HeyboxError {
            status = classify(error)
        } catch {
            status = .failed(error.localizedDescription)
        }
        LogStore.info("probe", "\(LogStore.maskId(config.session.heyboxId)) → \(status.label)")
        return status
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
