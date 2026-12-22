import Foundation
import ActivityKit

/// 「还有几个账号没签」的实时活动数据。
///
/// 主 App 负责 start/update/end，桌面与灵动岛的 UI 由 Widget Extension 渲染，
/// 所以这份结构两边都要编译（放在 Shared 目录，两个 target 各编译一份）。
struct MissedActivityAttributes: ActivityAttributes {

    struct ContentState: Codable, Hashable {
        /// 还没签完的账号数。
        var remaining: Int
        /// 每个账号一行说明，最多取前三条展示。
        var items: [String]
        var updatedAt: Date
    }

    /// 这次统计覆盖的账号总数（展示「N 个账号」用）。
    var accountCount: Int
}
