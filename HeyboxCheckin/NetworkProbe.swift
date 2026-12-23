import Foundation

/// 网络连通性探测。
///
/// iOS 没有「无线数据」权限的查询接口（国行首次联网时系统自己弹框，App 读不到状态），
/// 所以只能用一次真实请求间接判断「现在到底通不通」。
enum NetworkProbe {

    /// 发一个极轻的 HEAD 请求。返回 true 表示能连上外网。
    static func run() async -> Bool {
        guard let url = URL(string: "https://api.github.com/repos/dzt4y8b8mm-rgb/heybox-ios") else {
            return false
        }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 8
        request.setValue("HeyboxCheckin-iOS", forHTTPHeaderField: "User-Agent")

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse) != nil
        } catch {
            return false
        }
    }
}
