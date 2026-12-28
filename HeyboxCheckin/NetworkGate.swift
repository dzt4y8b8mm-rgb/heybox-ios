import Foundation

/// 断网的两层守卫。
///
/// 只做一层都不够：
/// - **只做预检**：抓不到「跑到一半断了」，会照样刷一排平台错误；
/// - **只做聚合**：一开始就没网时，会先把每个账号都打一遍失败才收敛。
///
/// 所以：执行前预检一次，不通就整批不跑；执行中再按失败聚合，判定全局断网就中止剩余。
/// 两种情况下被跳过的账号都**不写失败记录、不进未完成分母、不触发锁屏实时活动**。
enum NetworkGate {

    /// 层 1：执行前预检。true 表示能连上外网。
    static func preflight() async -> Bool {
        let ok = await NetworkProbe.run()
        recordProbe(ok)
        return ok
    }

    // MARK: - 离线周期

    /// 「这一段离线」的编号。**只在「在线 → 离线」这一次转变时 +1**，持续离线不变，恢复在线也不归零。
    ///
    /// 存在的唯一目的：让启动、单账号执行、一键执行三个入口共用一个弹窗配额——
    /// 同一段离线只弹第一次，用户不会因为点了几次执行就被弹几次。
    ///
    /// 必须是**只增不减**的：如果恢复在线就把编号清回 0，下一次离线会又拿到 1，
    /// 而「已经提示过第 1 段」的记录还在，第二段离线就永远不弹了（这个坑在 0.24.10 的 CI 里被测试抓到）。
    private static let episodeLock = NSLock()
    private static var lastProbeOnline: Bool?
    private static var currentEpisode = 0

    /// 每次探测结果都过这里。周期只在这一处维护，调用方不用自己记。
    static func recordProbe(_ ok: Bool) {
        episodeLock.lock()
        defer { episodeLock.unlock() }
        let wasOffline = lastProbeOnline == false
        lastProbeOnline = ok
        // 上一次是在线（或还没探过）而现在没网：这是一段新离线的开始。
        // 恢复在线只把「上次状态」改回在线，编号继续往上走，绝不回退。
        if !ok, !wasOffline {
            currentEpisode += 1
        }
    }

    static var episode: Int {
        episodeLock.lock()
        defer { episodeLock.unlock() }
        return currentEpisode
    }

    /// 测试用：把周期与上次探测结果清干净。
    static func resetEpisode() {
        episodeLock.lock()
        lastProbeOnline = nil
        currentEpisode = 0
        episodeLock.unlock()
    }

    private static let cacheLock = NSLock()
    private static var cached: (at: Date, ok: Bool)?
    /// 预检结果复用 5 秒：一次「一键执行」会连着问小黑盒与平台两处，
    /// 不缓存就要打两次 HEAD、最坏多等 6 秒。
    private static let cacheTTL: TimeInterval = 5

    static func preflightCached(now: Date = Date()) async -> Bool {
        cacheLock.lock()
        if let cached, now.timeIntervalSince(cached.at) < cacheTTL {
            cacheLock.unlock()
            return cached.ok
        }
        cacheLock.unlock()

        let ok = await preflight()
        cacheLock.lock()
        cached = (now, ok)
        cacheLock.unlock()
        return ok
    }

    /// 测试用：清掉缓存，保证每次断言的是这一轮预检的结果。
    static func resetCache() {
        cacheLock.lock()
        cached = nil
        cacheLock.unlock()
    }

    /// 层 2：串行执行的断网聚合。
    ///
    /// 判定条件两条同时成立：本轮**一个都没跑成**（`successes == 0`），
    /// 且**连续** `threshold` 个账号都是网络类失败。中间只要有一次成功、
    /// 或出现非网络类失败（说明请求确实发出去了），计数就清零。
    struct Aggregator {

        var threshold: Int
        private(set) var successes = 0
        private(set) var consecutiveNetworkFailures = 0

        init(threshold: Int = 2) {
            self.threshold = threshold
        }

        /// 记一次执行结果；返回 true 表示「已判定断网，调用方应中止剩余账号」。
        mutating func record(success: Bool, kind: FailureKind?) -> Bool {
            if success {
                successes += 1
                consecutiveNetworkFailures = 0
            } else if kind == .network {
                consecutiveNetworkFailures += 1
            } else if kind != nil {
                // 别的失败说明网是通的（比如登录过期、接口变了），断网计数清零。
                consecutiveNetworkFailures = 0
            }
            return successes == 0 && consecutiveNetworkFailures >= threshold
        }
    }

    /// 给用户看的那一句，App 内与快捷指令共用。
    static let offlineText = "网络未连接，这次没有执行。连上 Wi-Fi 或移动网络后再试一次。"
    /// 执行到一半判定断网时的提示（带剩余账号数）。
    static func abortedText(remaining: Int) -> String {
        "网络未连接：已中止剩余 \(remaining) 个账号，连上网络后再点一次执行"
    }

    /// 打开 App 时那一句：不是「没执行」，是「现在什么都做不了」。
    static let offlineLaunchText = "现在连不上外网。签到、更新、登录都用不了，连上 Wi-Fi 或移动网络后会自动恢复。"
    /// 用户主动点「一键执行」但没网：说清「什么都没动」，让他放心再点一次。
    static let offlineRunAllText = "现在没网，这次没有开始执行：账号记录和今天的进度都没动，连上 Wi-Fi 或移动网络后再点一次就行。"
    /// 用户主动点单个账号的「执行」但没网：同上，强调这一个号既没跑也没记失败。
    static let offlineSingleText = "现在没网，这个号这次没执行，也没记成失败。连上 Wi-Fi 或移动网络后再点一次就行。"
}
