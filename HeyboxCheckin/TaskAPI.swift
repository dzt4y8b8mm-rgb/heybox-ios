import Foundation

/// 分享任务需要的几个 web 接口：素材来源 + 行为上报。
extension HeyboxClient {

    /// 帖子候选。一次拉 20 条，从中随机挑，避免每天分享同一条。
    func feeds() async throws -> [(linkId: String, hSrc: String)] {
        let raw = try await web(
            endpoint: "/bbs/app/feeds",
            extra: [("offset", "0"), ("limit", "20"), ("pull", "1"), ("last_pull", "1")]
        )
        return TaskParser.posts(try Self.unwrap(endpoint: "/bbs/app/feeds", raw: raw))
    }

    /// 推荐游戏。响应近九万字，一次执行只拉一次，「分享游戏」和「分享评论」共用。
    func recommendedGames() async throws -> [(appId: String, hSrc: String)] {
        let raw = try await web(endpoint: "/game/all_recommend/v2")
        return TaskParser.games(try Self.unwrap(endpoint: "/game/all_recommend/v2", raw: raw))
    }

    func gameComments(appId: String) async throws -> [(userid: String, linkId: String)] {
        let raw = try await web(
            endpoint: "/bbs/app/link/game/comments",
            extra: [("appid", appId), ("api_version", "4"), ("offset", "0"), ("limit", "20")]
        )
        return TaskParser.reviews(try Self.unwrap(endpoint: "/bbs/app/link/game/comments", raw: raw))
    }

    /// 拿到某条游戏评论真正的分享 id。
    func commentShareLinkId(appId: String, userid: String) async throws -> String? {
        let raw = try await web(
            endpoint: "/game/comment/share_data/",
            extra: [("appid", appId), ("userid", userid)]
        )
        return TaskParser.reviewLinkId(try Self.unwrap(endpoint: "/game/comment/share_data/", raw: raw))
    }

    /// 上报一条分享行为事件。失败不抛给上层——被限流时继续打只会更糟，
    /// 由调用方按任务状态决定后续。
    func report(sessionId: String, eventsJson: String) async throws {
        let payload = try ReportCrypto.encryptReport(eventsJson: eventsJson)
        let raw = try await web(
            endpoint: "/account/data_report/",
            extra: [("type", "104"), ("time_", payload.time), ("session_id", sessionId)],
            host: "data.xiaoheihe.cn",
            body: ["data": payload.data, "key": payload.key, "sid": payload.sid]
        )
        _ = try Self.unwrap(endpoint: "/account/data_report/", raw: raw)
    }
}
