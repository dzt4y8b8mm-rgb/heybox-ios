import XCTest
@testable import HeyboxCheckin

/// 0.26.0 网易云黑胶乐签：weapi 加密（两层 AES-128-CBC + RSA 纯模幂）、乐签卡片读数、请求体拼接。
/// 加密向量是拿 Python 的 cryptography 库按上游 `WeApi.kt` 的口径独立算出来的，锁死实现别跑偏。
final class NeteaseVipTests: XCTestCase {

    private let payload = "{\"csrf_token\":\"csrf-1\"}"
    private let secret = "1234567890abcdef"

    // MARK: - weapi 加密

    func testFirstAesLayerVector() {
        let first = NeteaseWeApi.aesCbcBase64(key: NeteaseWeApi.presetKey, text: payload)
        XCTAssertEqual(first, "ahnHYpGkSLvlZogtNONuQgqXMDOYN+QbXMVqXzgo6NY=")
    }

    func testSecondAesLayerVector() {
        let first = NeteaseWeApi.aesCbcBase64(key: NeteaseWeApi.presetKey, text: payload)
        let second = NeteaseWeApi.aesCbcBase64(key: secret, text: first)
        XCTAssertEqual(second, "mtIP9i1mfYqMYwv7Tmpp/pdFgF/Vb6HPmpWA/M/cECyqJobn4N9NWTYtX2j1499k")
    }

    func testRsaEncryptVector() {
        // 上游把 secretKey 倒序后做纯模幂：1234567890abcdef → fedcba0987654321
        let hex = NeteaseWeApi.rsaEncrypt(String(secret.reversed()))
        XCTAssertEqual(hex.count, 256, "1024 位模数，定长 256 位十六进制")
        XCTAssertEqual(hex, "bc05a756cb87b1a2674efda9e90a27d641dcbbe2e6b7be3b61193e47315c2981"
            + "83d409578ac80502bd441d82bf1611d6d9238bcaf64794d096417b726373fdd8"
            + "cf4a9e9d31d198d6d785ffa3d0a2e8c621b4d6c019fabe0ca6f3a815d9f2a487"
            + "5a0bcab968f331f394566e1162603ed1dd002aa89b47fd8dcbc77d2c6976efed")
    }

    func testEncryptWithInjectedSecret() {
        let form = NeteaseWeApi.encrypt(payload, secret: secret)
        XCTAssertEqual(form["params"], "mtIP9i1mfYqMYwv7Tmpp/pdFgF/Vb6HPmpWA/M/cECyqJobn4N9NWTYtX2j1499k")
        XCTAssertEqual(form["encSecKey"]?.count, 256)
        XCTAssertFalse(form["encSecKey"]?.isEmpty ?? true)
    }

    func testRandomKeyIs16Alphanumeric() {
        let key = NeteaseWeApi.randomKey()
        XCTAssertEqual(key.count, 16)
        XCTAssertTrue(key.allSatisfy { $0.isLetter || $0.isNumber })
    }

    // MARK: - 黑胶乐签的请求体与卡片读数

    func testVipCheckinDetailPayload() {
        // 照上游单测：带毫秒时间、type=1、csrf；引号要转义
        let date = Date(timeIntervalSince1970: 1_797_500_000)
        let body = NeteaseDriver.vipCheckinDetailPayload(now: date, csrf: "a\"b")
        XCTAssertEqual(body, "{\"signDayTime\":\"1797500000000\",\"type\":\"1\",\"csrf_token\":\"a\\\"b\"}")
    }

    func testVipSignedPrefersTodayFlag() {
        let list: [[String: Any]] = [
            ["dayText": "17日", "sign": true, "today": false],
            ["dayText": "28日", "sign": false, "today": true],
        ]
        XCTAssertEqual(NeteaseDriver.vipSigned(in: list, today: 28), false)
    }

    func testVipSignedFallsBackToDayText() {
        // 未登录时卡片不标 today，只有「N日」文字
        let list: [[String: Any]] = [
            ["dayText": "17日", "sign": true],
            ["dayText": "28日", "sign": true],
        ]
        XCTAssertEqual(NeteaseDriver.vipSigned(in: list, today: 28), true)
    }

    func testVipSignedNilWhenCardCannotTell() {
        // 认不出今天就不当成已签：否则会从此一天都不再签
        XCTAssertNil(NeteaseDriver.vipSigned(in: [], today: 28))
        let list: [[String: Any]] = [["dayText": "17日", "sign": true]]
        XCTAssertNil(NeteaseDriver.vipSigned(in: list, today: 28))
    }

    // MARK: - 会员判据与资格检测（0.26.1：没开黑胶 VIP → `vip` 槽不适用）

    private func dict(_ text: String) -> [String: Any] {
        let data = Data(text.utf8)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func testIsVipUserLevelMatchesUpstreamFixtures() {
        // 上游夹具 vipBasic：黑胶 vipType 100 / latestVipType 100 / latestVipStatus 1
        XCTAssertTrue(NeteaseDriver.isVipUserLevel(dict(#"{"vipType":100,"latestVipType":100,"latestVipStatus":1}"#)))
        // 非黑胶：vipType -2 / latestVipType 100 / latestVipStatus 0
        XCTAssertFalse(NeteaseDriver.isVipUserLevel(dict(#"{"vipType":-2,"latestVipType":100,"latestVipStatus":0}"#)))
        // 状态是 1 但两个类型都不大于 0：不算黑胶
        XCTAssertFalse(NeteaseDriver.isVipUserLevel(dict(#"{"vipType":0,"latestVipType":-1,"latestVipStatus":1}"#)))
        // 没有 userLevel（有些账号 / 接口版本不回）：按非黑胶
        XCTAssertFalse(NeteaseDriver.isVipUserLevel(nil))
        XCTAssertFalse(NeteaseDriver.isVipUserLevel([:]))
    }

    func testEligibilityReportForVipSlot() {
        let vip = NeteaseDriver.eligibilityReport(vip: true)
        XCTAssertEqual(vip.slots["vip"], .eligible)
        XCTAssertEqual(vip.notEligibleSlots, [])

        let normal = NeteaseDriver.eligibilityReport(vip: false)
        XCTAssertEqual(normal.slots["vip"], .notEligible(reason: "需要黑胶 VIP"))
        XCTAssertEqual(normal.notEligibleSlots, ["vip"])
        XCTAssertEqual(normal.rows.count, 1)
        XCTAssertEqual(normal.rows.first?.bound, false)

        let unknown = NeteaseDriver.eligibilityReport(vip: nil)
        XCTAssertFalse(unknown.hasVerdicts, "没查成不写结论，不能判不适用")
        XCTAssertTrue(unknown.rows.isEmpty)
    }

    // MARK: - 槽位

    func testNeteaseVipSlotIsOffByDefault() {
        XCTAssertTrue(PlatformKind.netease.taskSlots.contains("vip"))
        XCTAssertEqual(PlatformKind.netease.taskTitles["vip"], "黑胶乐签")
        XCTAssertTrue(PlatformKind.netease.defaultOffSlots.contains("vip"), "照上游 vipSign 默认关")
    }
}