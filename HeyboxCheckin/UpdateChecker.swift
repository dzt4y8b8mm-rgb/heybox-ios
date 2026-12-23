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

    private static let repo = "dzt4y8b8mm-rgb/heybox-ios"
    private static let lastCheckKey = "update-last-check"
    /// 下次进设置时先拿这个显示，不用等网络。
    private static let latestIPAVersionKey = "update-latest-ipa-url"
    private static let latestKey = "update-latest-version"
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
                return .newer(version: remote, url: pageURL, ipa: ipa)
            }
            return .upToDate
        } catch {
            return .failed(error.localizedDescription)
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

    /// `sidestore://install?url=<ipa 直链>`，SideStore 会自己下载、签名、装上去。
    static func installerURL(ipa: URL, scheme: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "install"
        comps.queryItems = [URLQueryItem(name: "url", value: ipa.absoluteString)]
        return comps.url
    }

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
