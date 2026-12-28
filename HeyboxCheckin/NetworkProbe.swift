import Foundation

/// 网络连通性探测。
///
/// iOS 没有「无线数据」权限的查询接口（国行首次联网时系统自己弹框，App 读不到状态），
/// 所以只能用一次真实请求间接判断「现在到底通不通」。
enum NetworkProbe {

    /// iOS 自带用来判断「有没有被强制门户拦住」的地址，比第三方域名更适合当连通性探针。
    ///
    /// 之前探的是 api.github.com：国内访问 GitHub 偶发慢或不通，拿它当判据会把
    /// 「网是好的、GitHub 不通」误报成断网，从而整批账号都不跑。
    private static let probeURL = "https://captive.apple.com/hotspot-detect.html"

    /// 发一个极轻的 HEAD 请求。返回 true 表示能连上外网。
    static func run() async -> Bool {
        guard let url = URL(string: probeURL) else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        // 预检要快：8 秒等于白等 8 秒才告诉用户没网。
        request.timeoutInterval = 3
        request.setValue("HeyboxCheckin-iOS", forHTTPHeaderField: "User-Agent")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse) != nil
        } catch {
            return false
        }
    }
}
