import XCTest
@testable import HeyboxCheckin

/// 逐平台的失败分类映射守卫。
///
/// 这一批要守住的核心行为：**断网只能算网络失败，绝不能变成「登录已过期」**。
/// 以前 `sessionExpired` 是个能随手置 true 的布尔，0.24.1 / 0.24.2 连着修了两次同类误判；
/// 现在每个平台都有一个可被喂异常、返回分类的纯函数，这里逐平台钉一遍。
final class PlatformFailureMappingTests: XCTestCase {

    /// 每个平台的「异常 → 分类」函数。新增平台时必须在这里补一行，否则这条用例会漏掉它。
    private static let mappers: [(name: String, map: (Error) -> FailureKind)] = [
        ("小黑盒", HeyboxError.failureKind(of:)),
        ("哔哩哔哩", BilibiliDriver.failureKind),
        ("百度贴吧", TiebaDriver.failureKind),
        ("库街区", KuroDriver.failureKind),
        ("米游社", MiHoYoDriver.failureKind),
        ("森空岛", SklandDriver.failureKind),
        ("微博", WeiboDriver.failureKind),
        ("杉果", SonkwoDriver.failureKind),
        ("什么值得买", SmzdmDriver.failureKind),
        ("网易云音乐", NeteaseDriver.failureKind),
        ("天翼云盘", Cloud189Driver.failureKind),
        ("夸克网盘", QuarkDriver.failureKind),
        ("vivo社区", VivoDriver.failureKind),
        ("再漫画", ZaimanhuaDriver.failureKind),
        ("百度网盘", BaiduPanDriver.failureKind),
        ("起点读书", QidianDriver.failureKind),
        ("WorkBuddy", WorkBuddyDriver.failureKind),
        ("OPPO商城", OppoDriver.failureKind),
    ]

    /// 断网、超时、DNS 失败：18 个平台全部只能落到 `.network`，且都不给重登入口。
    func testEveryPlatformTreatsNetworkErrorAsNetwork() {
        let networkErrors: [Error] = [
            URLError(.notConnectedToInternet),
            URLError(.timedOut),
            URLError(.cannotFindHost),
            URLError(.networkConnectionLost),
        ]
        for mapper in Self.mappers {
            for error in networkErrors {
                let kind = mapper.map(error)
                XCTAssertEqual(
                    kind, .network,
                    "\(mapper.name)：\(error.localizedDescription) 被归成了 \(kind.rawValue)，断网不能算别的"
                )
                XCTAssertFalse(kind.needsRelogin, "\(mapper.name) 断网时不该给「重新登录」")
            }
        }
    }

    /// 覆盖表的平台数必须与 `PlatformKind` 一致（少一个就是漏接）。
    func testMapperTableCoversAllPlatforms() {
        XCTAssertEqual(
            Self.mappers.count, 18,
            "平台数变了（当前 PlatformKind 有 18 个平台），分类映射表要同步补/删"
        )
    }

    // MARK: - 代表性错误码

    func testHeyboxErrorMapping() {
        XCTAssertEqual(HeyboxError.sessionExpired.failureKind, .sessionExpired)
        XCTAssertEqual(HeyboxError.deviceTokenInvalid.failureKind, .sessionExpired)
        XCTAssertEqual(HeyboxError.http(401, "").failureKind, .sessionExpired)
        XCTAssertEqual(HeyboxError.http(403, "").failureKind, .riskBlocked)
        XCTAssertEqual(HeyboxError.http(429, "").failureKind, .rateLimited)
        XCTAssertEqual(HeyboxError.http(500, "").failureKind, .serverChanged)
        XCTAssertEqual(HeyboxError.api(endpoint: "/x", status: "show_captcha", msg: "").failureKind, .captcha)
        XCTAssertEqual(HeyboxError.api(endpoint: "/x", status: "fail", msg: "请求太频繁").failureKind, .rateLimited)
        XCTAssertEqual(HeyboxError.api(endpoint: "/x", status: "fail", msg: "系统繁忙").failureKind, .serverChanged)
        XCTAssertEqual(HeyboxError.network("断网").failureKind, .network)
        XCTAssertEqual(HeyboxError.response("不是 JSON").failureKind, .serverChanged)
        XCTAssertEqual(HeyboxError.crypto("签名失败").failureKind, .unknown)
    }

    func testKuroErrorMapping() {
        XCTAssertEqual(KuroDriver.failureKind(KuroDriver.KuroError.sessionExpired), .sessionExpired)
        // 库街区的「验证码/人机验证/安全验证/频繁/风控」是一句文案，必须按关键字拆开。
        XCTAssertEqual(KuroDriver.failureKind(KuroDriver.KuroError.message("库街区要求人工验证：请完成安全验证")), .captcha)
        XCTAssertEqual(KuroDriver.failureKind(KuroDriver.KuroError.message("请求过于频繁")), .rateLimited)
        XCTAssertEqual(KuroDriver.failureKind(KuroDriver.KuroError.message("触发风控")), .riskBlocked)
        XCTAssertEqual(KuroDriver.failureKind(KuroDriver.KuroError.message("本月签到活动已结束")), .notApplicable)
        XCTAssertEqual(KuroDriver.failureKind(KuroDriver.KuroError.message("未知错误")), .unknown)
    }

    func testCloud189IpMismatchIsNetworkNotExpired() {
        // 天翼把 sessionKey 绑在换发时的出口 IP 上：换网络就能解，判成过期会让用户白重扫。
        let kind = Cloud189Driver.failureKind(Cloud189Driver.CloudError.ipMismatch("1.2.3.4"))
        XCTAssertEqual(kind, .network)
        XCTAssertFalse(kind.needsRelogin)
        XCTAssertEqual(Cloud189Driver.failureKind(Cloud189Driver.CloudError.rejected("拒绝")), .sessionExpired)
    }

    func testSonkwoAlreadyIsNotApplicable() {
        XCTAssertEqual(SonkwoDriver.failureKind(SonkwoDriver.SonkwoError.already), .notApplicable)
        XCTAssertFalse(SonkwoDriver.failureKind(SonkwoDriver.SonkwoError.already).isFailure)
        XCTAssertEqual(SonkwoDriver.failureKind(SonkwoDriver.SonkwoError.sessionExpired), .sessionExpired)
    }

    func testOtherPlatformExpiredMapping() {
        XCTAssertEqual(QuarkDriver.failureKind(QuarkDriver.QuarkError.expired), .sessionExpired)
        XCTAssertEqual(VivoDriver.failureKind(VivoDriver.VivoError.expired), .sessionExpired)
        XCTAssertEqual(WeiboDriver.failureKind(WeiboDriver.WeiboError.sessionExpired), .sessionExpired)
        XCTAssertEqual(SklandDriver.failureKind(SklandDriver.SklandError.sessionExpired), .sessionExpired)
        XCTAssertEqual(MiHoYoDriver.failureKind(MiHoYoDriver.MiHoYoError.sessionExpired), .sessionExpired)
        XCTAssertEqual(ZaimanhuaDriver.failureKind(ZaimanhuaDriver.ZaimanhuaError.message("任务失败")), .unknown)
    }

    /// 平台自定义的「非过期」错误不许被通用兜底翻成过期。
    func testCustomErrorsNeverBecomeSessionExpiredByDefault() {
        XCTAssertEqual(QuarkDriver.failureKind(QuarkDriver.QuarkError.message("签到失败")), .unknown)
        XCTAssertEqual(VivoDriver.failureKind(VivoDriver.VivoError.message("签到失败")), .unknown)
        XCTAssertEqual(WeiboDriver.failureKind(WeiboDriver.WeiboError.message("签到失败")), .unknown)
        XCTAssertEqual(SklandDriver.failureKind(SklandDriver.SklandError.message("签到失败")), .unknown)
        XCTAssertEqual(MiHoYoDriver.failureKind(MiHoYoDriver.MiHoYoError.message("签到失败")), .unknown)
        XCTAssertEqual(TiebaDriver.failureKind(TiebaDriver.TiebaError.message("签到失败")), .unknown)
    }
}
