import Foundation

/// 失败后的「当场重试」策略：只对网络与限流，其余类别零重试。
///
/// 四条硬约束（第二批拍板）：
/// 1. 白名单只有 `network` / `rateLimited`。登录要人重登、验证码要人去过、风控越试越重、
///    `verify` 是「下次执行复查」，都不当场重打。
/// 2. 单账号累计退避不超过 `budget`（默认 60 秒）：宁可报一次失败，也不让一键执行挂死。
/// 3. 本轮已经有完成项时不重跑——重跑会把已经成功的请求再打一遍，还多一次风控机会。
/// 4. 快捷指令路径用 `.disabled`：那边每个账号只有 20 秒预算（`QuickCheckin.perAccountSeconds`）。
struct RetryPolicy {

    /// 最多重试几次（不含第一次执行）。
    var maxRetries: Int
    /// 网络类失败的退避序列，超长就用最后一项。
    var networkDelays: [TimeInterval]
    /// 限流类失败的退避序列。比网络长，因为「请求太频繁」需要真的一段时间。
    var rateLimitDelays: [TimeInterval]
    /// 单账号累计退避上限。
    var budget: TimeInterval
    /// 抖动：多账号同时失败时避免同一拍重试。测试里注入恒等函数。
    var jitter: (TimeInterval) -> TimeInterval

    /// 一键执行 / 手动执行用这个。
    static let standard = RetryPolicy(
        maxRetries: 2,
        networkDelays: [2, 6],
        rateLimitDelays: [15, 60],
        budget: 60,
        jitter: { $0 * Double.random(in: 0.8...1.2) }
    )

    /// 快捷指令用这个：不做任何重试。
    static let disabled = RetryPolicy(
        maxRetries: 0,
        networkDelays: [],
        rateLimitDelays: [],
        budget: 0,
        jitter: { $0 }
    )

    /// 这一次失败值不值得重试；返回要等多久，nil 表示不重试。
    /// - Parameters:
    ///   - kind: 失败分类；nil（成功）直接不重试。
    ///   - attempt: 已经重试过几次，0 表示第一次失败。
    ///   - spent: 本轮已经为退避花掉的时间。
    func delay(for kind: FailureKind?, attempt: Int, spent: TimeInterval) -> TimeInterval? {
        guard maxRetries > 0, let kind, kind.canAutoRetry, attempt < maxRetries else { return nil }
        let table = kind == .network ? networkDelays : rateLimitDelays
        guard !table.isEmpty else { return nil }
        let wait = jitter(table[min(attempt, table.count - 1)])
        guard wait > 0, spent + wait <= budget else { return nil }
        return wait
    }
}

/// 「跑一次 + 按策略重试」的执行器。
///
/// 抽成纯函数是为了能注入假执行器：真去等 2 秒 / 60 秒的测试跑不了 CI。
enum RetryRunner {

    /// - Parameters:
    ///   - failureKind: 从结果里取失败分类。
    ///   - hasProgress: 这一轮结果里是否已经有「确实完成了的东西」，为真时不重跑。
    ///   - sleep: 退避用的等待，测试注入记录器。
    ///   - attempt: 真正执行一次。
    static func run<T>(
        policy: RetryPolicy,
        failureKind: (T) -> FailureKind?,
        hasProgress: (T) -> Bool = { _ in false },
        sleep: (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        },
        attempt: () async -> T
    ) async -> T {
        var result = await attempt()
        var spent: TimeInterval = 0
        var tries = 0
        while true {
            // 任务被取消（快捷指令超时 / 用户离开）就停，别再拿取消当网络失败继续重试。
            guard !Task.isCancelled else { break }
            // 已经有完成项：不重跑。
            guard !hasProgress(result) else { break }
            guard let wait = policy.delay(for: failureKind(result), attempt: tries, spent: spent) else { break }
            spent += wait
            tries += 1
            await sleep(wait)
            guard !Task.isCancelled else { break }
            result = await attempt()
        }
        return result
    }
}
