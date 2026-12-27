import Foundation

/// 「这个账号已经在跑了」的进程内登记表。
///
/// 为什么要它：一键执行、快捷指令「全部账号」、快捷指令「指定账号」、后台刷新
/// 最后都会走到同两个执行入口（`CheckinService.run` / `PlatformCheckinService.run`）。
/// 同一个账号被两条路同时触发时，会给平台打两遍请求（风控风险翻倍），
/// 还会把同一条当天记录来回 merge。这里做一层占位：谁先占谁跑，后到的直接返回，
/// **不排队**——排队会让用户的点击莫名延迟十几秒，而且结果早就过时了。
///
/// 粒度是账号（`平台:账号` / heyboxId），不细到任务槽：同账号不同槽共用一份 cookie，
/// 本来就不该并行。
/// 占位用的 key 统一从这里拼，避免两处各写一个格式（`heybox:123` vs `123`）判不出同一个账号。
enum InflightKey {
    static func heybox(_ id: String) -> String { "heybox:\(id)" }
    /// 平台账号本身就是 `平台:账号`，直接用。
    static func platform(_ id: String) -> String { id }
}

enum Inflight {

    private static let lock = NSLock()
    private static var running: Set<String> = []

    /// 占位成功返回 true；已经有任务在跑返回 false。
    static func claim(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !running.contains(id) else { return false }
        running.insert(id)
        return true
    }

    static func release(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        running.remove(id)
    }

    /// 当前正在跑的账号 id，测试和诊断用。
    static var current: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    /// 测试收尾用：把登记表清空，避免用例之间串状态。
    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        running.removeAll()
    }
}
