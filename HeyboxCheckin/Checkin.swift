import Foundation

/// 一次签到的结果，给界面和快捷指令共用。
struct CheckinOutcome {
    let ok: Bool
    let message: String
    var coin: Int64 = 0
    var exp: Int64 = 0
    var streak: Int64 = 0

    static func failure(_ text: String) -> CheckinOutcome {
        CheckinOutcome(ok: false, message: text)
    }
}

/// 小黑盒每日签到。只做签到，不做别的平台，也不做 App 内定时。
enum CheckinService {

    /// 服务端的 signed_date 是「北京时间第几天」。
    static func beijingDay(_ now: Date = Date()) -> Int64 {
        Int64(floor((now.timeIntervalSince1970 + 8 * 3600) / 86400))
    }

    static func run() async -> CheckinOutcome {
        guard let config = SessionStore.load() else {
            return .failure("还没有登录小黑盒，请先在 App 里登录一次")
        }
        let client = HeyboxClient(config: config)

        do {
            let before = try await client.signState()
            if isSignedToday(before) {
                let reward = parseReward(before)
                return CheckinOutcome(
                    ok: true,
                    message: "今日已签到" + reward.suffix,
                    coin: reward.coin,
                    exp: reward.exp,
                    streak: reward.streak
                )
            }

            let submitted = try await client.sign()
            let first = parseReward(submitted)

            // 服务端到账有延迟，轮询几次确认，别把失败当成功报给用户。
            var confirmed = false
            var latest = first
            for wait in [2.0, 4.0, 6.0] {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if let state = try? await client.signState() {
                    let reward = parseReward(state)
                    if reward.coin != 0 || reward.exp != 0 { latest = reward }
                    if isSignedToday(state) {
                        confirmed = true
                        break
                    }
                }
            }

            guard confirmed else {
                return .failure("签到请求已发出，但没确认到账，稍后可在 App 里复查")
            }

            return CheckinOutcome(
                ok: true,
                message: "签到成功" + latest.suffix,
                coin: latest.coin,
                exp: latest.exp,
                streak: latest.streak
            )
        } catch let error as HeyboxError {
            switch error {
            case .sessionExpired:
                return .failure("登录已过期，请在 App 里重新登录")
            case .deviceTokenInvalid:
                return .failure("设备令牌失效，请在 App 里重新登录")
            default:
                return .failure(error.localizedDescription)
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - 解析

    private struct Reward {
        var coin: Int64 = 0
        var exp: Int64 = 0
        var streak: Int64 = 0

        var suffix: String {
            var parts: [String] = []
            if coin != 0 { parts.append("+\(coin) H 币") }
            if exp != 0 { parts.append("+\(exp) 经验") }
            if streak > 1 { parts.append("连签 \(streak) 天") }
            return parts.isEmpty ? "" : "（" + parts.joined(separator: "，") + "）"
        }
    }

    private static func isSignedToday(_ result: [String: Any]) -> Bool {
        let state = result["state"] as? String ?? ""
        guard state == "ok" || state == "ignore" else { return false }
        guard let signedDate = int64(result["signed_date"]) else { return false }
        return signedDate == beijingDay()
    }

    /// 奖励可能平铺在 result 顶层，也可能塞在 popup.data 里（服务端灰度过两版）。
    private static func parseReward(_ result: [String: Any]) -> Reward {
        let popup = (result["popup"] as? [String: Any])?["data"] as? [String: Any]
        func value(_ key: String) -> Int64? {
            if let v = int64(result[key]) { return v }
            if let popup, let v = int64(popup[key]) { return v }
            return nil
        }
        return Reward(
            coin: value("sign_in_coin") ?? value("coin") ?? 0,
            exp: value("sign_in_exp") ?? value("exp") ?? 0,
            streak: value("sign_in_streak") ?? value("streak") ?? 0
        )
    }

    private static func int64(_ any: Any?) -> Int64? {
        switch any {
        case let v as Int: return Int64(v)
        case let v as Int64: return v
        case let v as Double: return Int64(v)
        case let v as NSNumber: return v.int64Value
        case let v as String: return Int64(v.trimmingCharacters(in: .whitespaces))
        default: return nil
        }
    }
}
