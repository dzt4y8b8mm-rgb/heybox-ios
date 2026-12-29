import XCTest
@testable import HeyboxCheckin

/// 重试策略的纯逻辑守卫：只重试网络与限流、有上限、有完成项就不重跑。
///
/// 全部注入假执行器与假 sleep——真等 2 秒 / 60 秒的用例跑不了 CI。
final class RetryPolicyTests: XCTestCase {

    private var waits: [TimeInterval] = []

    override func setUp() {
        super.setUp()
        waits = []
    }

    /// 去掉抖动，间隔才能精确断言。
    private func strict(_ base: RetryPolicy = .standard) -> RetryPolicy {
        var policy = base
        policy.jitter = { $0 }
        return policy
    }

    /// 按顺序返回预设结果；跑完最后一条就一直返回它。
    private func scripted(_ results: [PlatformRunResult]) -> (() async -> PlatformRunResult, () -> Int) {
        var index = 0
        let attempt: () async -> PlatformRunResult = {
            defer { index += 1 }
            return results[min(index, results.count - 1)]
        }
        return (attempt, { index })
    }

    // MARK: - 白名单

    func testNetworkRetriesTwiceThenSucceeds() async {
        let (attempt, calls) = scripted([
            PlatformRunResult.failure("断网", kind: .network),
            PlatformRunResult.failure("断网", kind: .network),
            PlatformRunResult(success: true, summary: "签到成功"),
        ])
        let result = await RetryRunner.run(
            policy: strict(),
            failureKind: { $0.errorKind },
            sleep: { self.waits.append($0) },
            attempt: attempt
        )
        XCTAssertTrue(result.success)
        XCTAssertEqual(calls(), 3, "最多重试 2 次：1 次原始 + 2 次重试")
        XCTAssertEqual(waits, [2, 6], "网络退避序列是 2 秒、6 秒")
    }

    func testRateLimitedRespectsBudgetAndStopsEarly() async {
        let (attempt, calls) = scripted([PlatformRunResult.failure("太频繁", kind: .rateLimited)])
        let result = await RetryRunner.run(
            policy: strict(),
            failureKind: { $0.errorKind },
            sleep: { self.waits.append($0) },
            attempt: attempt
        )
        XCTAssertEqual(result.errorKind, .rateLimited)
        // 限流退避是 15s、60s；15+60=75 超过 60 秒预算，所以第二次退避会被预算砍掉。
        // 这比「无限重试」安全：宁可报失败，不让一键执行挂死。
        XCTAssertEqual(calls(), 2, "限流只重试 1 次，第二次被 60 秒预算挡住")
        XCTAssertEqual(waits, [15])
    }

    func testNonRetryableKindsNeverRetry() async {
        let kinds: [FailureKind] = [.sessionExpired, .riskBlocked, .captcha, .verify, .serverChanged, .notApplicable, .unknown]
        for kind in kinds {
            waits = []
            let (attempt, calls) = scripted([PlatformRunResult.failure("x", kind: kind)])
            _ = await RetryRunner.run(
                policy: strict(),
                failureKind: { $0.errorKind },
                sleep: { self.waits.append($0) },
                attempt: attempt
            )
            XCTAssertEqual(calls(), 1, "\(kind.rawValue) 不该重试")
            XCTAssertTrue(waits.isEmpty, "\(kind.rawValue) 不该产生退避等待")
        }
    }

    // MARK: - 不重跑的两种情形

    func testNoRetryWhenSomethingAlreadyFinished() async {
        var partial = PlatformRunResult.failure("分享失败", kind: .network)
        partial.tasks = ["watch": .finish, "share": .waiting]
        let (attempt, calls) = scripted([partial, PlatformRunResult(success: true, summary: "ok")])
        _ = await RetryRunner.run(
            policy: strict(),
            failureKind: { $0.errorKind },
            hasProgress: { $0.tasks.values.contains(.finish) },
            sleep: { self.waits.append($0) },
            attempt: attempt
        )
        XCTAssertEqual(calls(), 1, "已经有完成项时重跑会把成功的请求再打一遍")
    }

    func testDisabledPolicyNeverRetries() async {
        let (attempt, calls) = scripted([PlatformRunResult.failure("断网", kind: .network)])
        _ = await RetryRunner.run(
            policy: .disabled,
            failureKind: { $0.errorKind },
            sleep: { self.waits.append($0) },
            attempt: attempt
        )
        XCTAssertEqual(calls(), 1, "快捷指令路径不重试")
        XCTAssertTrue(waits.isEmpty)
    }

    // MARK: - 预算

    func testBudgetStopsFurtherBackoff() async {
        var policy = strict()
        policy.budget = 5
        let (attempt, calls) = scripted([PlatformRunResult.failure("断网", kind: .network)])
        _ = await RetryRunner.run(
            policy: policy,
            failureKind: { $0.errorKind },
            sleep: { self.waits.append($0) },
            attempt: attempt
        )
        // 第一次退避 2 秒（花 2 秒），第二次要 6 秒 → 2+6=8 > 5，放弃。
        XCTAssertEqual(calls(), 2)
        XCTAssertEqual(waits, [2])
    }

    /// 任务被取消后不能再继续重试（快捷指令超时会 cancel 后台操作）。
    func testCancelledTaskStopsRetrying() async {
        let (attempt, calls) = scripted([PlatformRunResult.failure("断网", kind: .network)])
        let task = Task {
            await RetryRunner.run(
                policy: strict(),
                failureKind: { $0.errorKind },
                sleep: { self.waits.append($0) },
                attempt: attempt
            )
        }
        task.cancel()
        _ = await task.value
        XCTAssertEqual(calls(), 1, "已取消的任务不该再进入重试")
        XCTAssertTrue(waits.isEmpty)
    }

    func testDelayNilForSuccess() {
        XCTAssertNil(strict().delay(for: nil, attempt: 0, spent: 0), "成功不该退避")
    }
}
