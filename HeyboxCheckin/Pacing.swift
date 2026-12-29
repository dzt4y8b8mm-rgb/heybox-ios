import Foundation

/// 签到流程里的「等待节奏」。
///
/// 上游 Android 版跑在常驻服务里，可以慢慢来：模拟人工点击的间隔、等服务端结算，
/// 一个账号走完要几十秒。iOS 的快捷指令（AppIntent）有执行时间上限，
/// 这么等必然被系统掐断——表现就是快捷指令报 timeout。
///
/// 所以分两档：
/// - 快捷指令模式（fast = true）：等待压到最短，先把结果跑出来；
/// - App 内（fast = false）：保持上游原来的节奏，尽量降低风控风险。
enum CheckinPace {

    /// 任务局部值：多个快捷指令动作并发时各自设置，先结束的那个不会把别的切回慢速。
    /// 由 AppIntent 用 `$fast.withValue(true)` 包住整次执行。
    @TaskLocal static var fast = false

    /// 固定等待。
    static func wait(_ seconds: Double) async {
        let value = fast ? min(seconds, 0.4) : seconds
        guard value > 0, !Task.isCancelled else { return }
        try? await Task.sleep(nanoseconds: UInt64(value * 1_000_000_000))
    }

    /// 随机等待（模拟人工操作间隔）。
    static func randomWait(_ range: ClosedRange<Double>) async {
        guard !Task.isCancelled else { return }
        let base = Double.random(in: range)
        let value = fast ? max(0.15, base / 4) : base
        try? await Task.sleep(nanoseconds: UInt64(value * 1_000_000_000))
    }

    // MARK: - 轮询计划

    /// 签到提交后确认到账的轮询间隔。
    static var signPollWaits: [Double] {
        fast ? [1.2, 1.8] : [2.0, 4.0, 6.0]
    }

    /// 分享上报后等服务端置 finish 的轮询间隔。
    static var finishPollWaits: [Double] {
        fast ? [0.8, 1.2] : [2.0, 3.0, 5.0, 8.0]
    }

    /// 核对经验入账的轮数（B 站）。
    static var expCheckRounds: Int {
        fast ? 2 : 3
    }

    /// 执行后回读服务端、确认任务真的结算了的轮数（B 站）。
    static var progressRounds: Int {
        fast ? 2 : 4
    }
}
