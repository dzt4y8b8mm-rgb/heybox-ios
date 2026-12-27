import Foundation

/// 账号 / 记录这类「整段读—改—写」的存储后端。
///
/// 抽这一层只为两个目的：
/// 1. 四个 store 的读改写逻辑能被单测覆盖（测试注入 `MemoryBackend`，不碰真钥匙串 / UserDefaults）；
/// 2. 测试能在读与写之间插入延迟，把「无锁时的竞态窗口」放大，让并发用例真的能抓到丢更新——
///    没有这个钩子，并发用例在无锁实现下也可能碰巧跑绿，等于没测。
protocol StoreBackend {
    func read(_ account: String) -> Data?
    func write(_ data: Data, account: String) -> Bool
    func delete(_ account: String)
}

/// 钥匙串后端：账号列表这类带凭据的数据走它。
struct KeychainBackend: StoreBackend {

    func read(_ account: String) -> Data? {
        KeychainStore.read(account: account).flatMap { $0.data(using: .utf8) }
    }

    func write(_ data: Data, account: String) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        if case .failure(let error) = KeychainStore.write(text, account: account) {
            LogStore.error("keychain", "\(account) 写入失败：\(error.localizedDescription)")
            return false
        }
        return true
    }

    func delete(_ account: String) {
        _ = KeychainStore.delete(account: account)
    }
}

/// UserDefaults 后端：纯本地记录（每日签到结果）走它，和改造前完全一致。
struct UserDefaultsBackend: StoreBackend {

    func read(_ account: String) -> Data? {
        UserDefaults.standard.data(forKey: account)
    }

    func write(_ data: Data, account: String) -> Bool {
        UserDefaults.standard.set(data, forKey: account)
        return true
    }

    func delete(_ account: String) {
        UserDefaults.standard.removeObject(forKey: account)
    }
}

/// 内存后端。测试用，不落盘。
///
/// `beforeRead` / `beforeWrite` 是给并发用例准备的刹车：
/// 在读之后、写之前停一下，两个线程就会都拿到旧值、各自写回，丢更新立刻可见。
/// 加了串行队列之后，停顿发生在队列内，后来的写只能排队，所以结果一定是全的。
final class MemoryBackend: StoreBackend, @unchecked Sendable {

    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    /// 读之前调用（在锁外）：测试用来把「读—改—写」的窗口拉开。
    var beforeRead: ((String) -> Void)?
    /// 写之前调用（在锁外）：同上。
    var beforeWrite: ((String, Data) -> Void)?
    /// 累计写入次数，用来断言「同账号重复触发只真跑一次」这类行为。
    private(set) var writeCount = 0

    init(_ seed: [String: Data] = [:]) {
        storage = seed
    }

    func read(_ account: String) -> Data? {
        beforeRead?(account)
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    func write(_ data: Data, account: String) -> Bool {
        beforeWrite?(account, data)
        lock.lock()
        defer { lock.unlock() }
        storage[account] = data
        writeCount += 1
        return true
    }

    func delete(_ account: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[account] = nil
    }

    /// 直接看一眼存了什么（断言用）。
    func raw(_ account: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }
}
