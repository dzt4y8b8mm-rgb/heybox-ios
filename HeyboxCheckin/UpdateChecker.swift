import Foundation

/// 检查 GitHub Releases 上有没有新版本。
/// 只读公开接口，一天最多自动查一次；手动点不受缓存限制。
enum UpdateChecker {

    enum Status {
        /// 已经是最新（或本地比远端还新，比如自己编译的开发版）。
        case upToDate
        /// 远端有更新的版本。`ipa` 是 Release 里那个 .ipa 资产的直链，可能没有。
        case newer(version: String, url: URL, ipa: URL?)
        case failed(String)
    }

    // MARK: 启动提示

    /// 启动检查到的新版本：根视图拿它弹「下载到本地 / 跳过此版本 / 稍后」。
    struct Prompt: Equatable, Codable {
        let version: String
        let pageURL: URL
        /// Release 里那个 .ipa 资产的直链，可能没有。
        let ipaURL: URL?
    }

    private static let repo = "dzt4y8b8mm-rgb/heybox-ios"
    private static let lastCheckKey = "update-last-check"
    /// 下次进设置时先拿这个显示，不用等网络。
    private static let latestIPAVersionKey = "update-latest-ipa-url"
    private static let latestKey = "update-latest-version"
    /// 上次查到的新版本（整份 Prompt 的 JSON）。装上新版后自动作废。
    private static let newerCacheKey = "update-newer"
    /// 用户点过「跳过此版本」的版本号：只有这一版不再弹启动提示。
    private static let skippedVersionKey = "update-skipped-version"
    private static let cacheSeconds: TimeInterval = 24 * 60 * 60

    // MARK: 本地版本

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    static var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }

    static var currentDisplay: String {
        "\(currentVersion)（\(currentBuild)）"
    }

    // MARK: 查询

    /// 缓存没过期就直接返回 nil（静默，不打扰）。
    static func checkIfStale() async -> Status? {
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        if last > 0, Date().timeIntervalSince1970 - last < cacheSeconds {
            return nil
        }
        return await check()
    }

    static func check() async -> Status {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            return .failed("地址不对")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("HeyboxCheckin-iOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failed("没有响应")
            }
            guard http.statusCode == 200 else {
                return .failed("GitHub 返回 \(http.statusCode)")
            }
            guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = root["tag_name"] as? String,
                  let page = root["html_url"] as? String,
                  let pageURL = URL(string: page) else {
                return .failed("返回内容看不懂")
            }

            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
            UserDefaults.standard.set(tag, forKey: latestKey)

            // 顺手把 .ipa 的直链抓出来，交给 SideStore 安装时要它，不用自己下载。
            let ipa = ipaAsset(in: root)
            UserDefaults.standard.set(ipa?.absoluteString, forKey: latestIPAVersionKey)

            let remote = normalized(tag)
            if isNewer(remote, than: currentVersion) {
                cacheNewer(Prompt(version: remote, pageURL: pageURL, ipaURL: ipa))
                return .newer(version: remote, url: pageURL, ipa: ipa)
            }
            cacheNewer(nil)
            return .upToDate
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: 打开 App 的更新提示

    /// 打开 App 时调用：一天最多查一次（`checkIfStale` 的 24 小时缓存）。
    /// 有新版本且不是用户跳过的那一版，就返回 Prompt 交给根视图弹窗；
    /// 「稍后」什么都不记，明天缓存过期后再查时会再弹。
    static func promptIfNeeded() async -> Prompt? {
        guard let status = await checkIfStale() else { return nil }
        guard case .newer(let version, let url, let ipa) = status else { return nil }
        guard shouldPrompt(version: version, skipped: skippedVersion) else { return nil }
        return Prompt(version: version, pageURL: url, ipaURL: ipa)
    }

    /// 已经跳过的那一版不再弹；跳过的只是那一版，更新的版本照样提示。
    static func shouldPrompt(version: String, skipped: String?) -> Bool {
        guard let skipped, !skipped.isEmpty else { return true }
        return normalized(skipped) != normalized(version)
    }

    /// 用户点过「跳过此版本」的版本号；写 nil 就是清掉。
    static var skippedVersion: String? {
        get { UserDefaults.standard.string(forKey: skippedVersionKey) }
        set {
            if let newValue {
                UserDefaults.standard.set(normalized(newValue), forKey: skippedVersionKey)
            } else {
                UserDefaults.standard.removeObject(forKey: skippedVersionKey)
            }
        }
    }

    static func skip(version: String) {
        skippedVersion = version
    }

    /// 上次检查发现的新版本（本地缓存）：设置页今天不用再打网络也能亮「有新版本」。
    /// 已经装上这一版（或更新）后返回 nil。
    static var cachedNewer: Prompt? {
        guard let data = UserDefaults.standard.data(forKey: newerCacheKey),
              let prompt = try? JSONDecoder().decode(Prompt.self, from: data) else { return nil }
        return isNewer(prompt.version, than: currentVersion) ? prompt : nil
    }

    private static func cacheNewer(_ prompt: Prompt?) {
        if let prompt, let data = try? JSONEncoder().encode(prompt) {
            UserDefaults.standard.set(data, forKey: newerCacheKey)
        } else {
            UserDefaults.standard.removeObject(forKey: newerCacheKey)
        }
    }

    private static func ipaAsset(in root: [String: Any]) -> URL? {
        guard let assets = root["assets"] as? [[String: Any]] else { return nil }
        for asset in assets {
            guard let name = asset["name"] as? String, name.lowercased().hasSuffix(".ipa"),
                  let link = asset["browser_download_url"] as? String,
                  let url = URL(string: link) else { continue }
            return url
        }
        return nil
    }

    // MARK: 交给 SideStore 安装

    /// `v0.12.6` → `0.12.6`
    static func normalized(_ tag: String) -> String {
        var text = tag
        while let first = text.first, first == "v" || first == "V" || first == " " {
            text.removeFirst()
        }
        return text
    }

    /// 逐段比较数字，`0.12.6` > `0.12.5`。
    static func isNewer(_ remote: String, than local: String) -> Bool {
        let right = numbers(remote)
        let left = numbers(local)
        for index in 0..<max(right.count, left.count) {
            let a = index < right.count ? right[index] : 0
            let b = index < left.count ? left[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    private static func numbers(_ version: String) -> [Int] {
        normalized(version)
            .split(separator: ".")
            .map { part in Int(part.prefix(while: { $0.isNumber })) ?? 0 }
    }
}
