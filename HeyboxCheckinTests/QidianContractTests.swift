import XCTest
@testable import HeyboxCheckin

/// 起点读书契约：三种粘贴形态的解析、3DES 签名往返、`|` 分段与时间戳替换、
/// 查询串归一化（Hash(URL) 的输入）、报文解析，以及平台能力开关。
///
/// 夹具照上游 `QidianContractTest.kt` 的响应形状手写；QDInfo / SDKSign 用测试自己
/// 加密出来的假串（真实抓包样本没有、也不该进仓库）。走网络的三段靠真机验。
final class QidianContractTests: XCTestCase {

    // MARK: - 造一份合法的假凭据

    /// 造 QDInfo 明文：第 1 / 5 / 7 / 8 / 9 / 12 段是签名要读的位置。
    private func qdInfoPlain(timestamp: String = "1700000000000") -> String {
        // 0..12 共 13 段，只有签名关心的位置填真值，其余填占位。
        var parts = (0...12).map { "seg\($0)" }
        parts[1] = "7.9.486"      // 版本
        parts[5] = "13"           // Android
        parts[7] = "2106118C"     // 机型
        parts[8] = "1656"         // versionCode
        parts[9] = "1002140"      // source
        parts[12] = timestamp     // 时间戳
        return parts.joined(separator: "|")
    }

    /// 造 SDKSign 明文：第 1 段时间戳、第 7 段 Hash(URL)、第 8 段签名证书串 MD5。
    private func sdkSignPlain(timestamp: String = "1700000000000") -> String {
        var parts = (0...9).map { "seg\($0)" }
        parts[1] = timestamp
        parts[7] = QidianDriver.md5("x=1")
        parts[8] = QidianDriver.signaturesHash
        return parts.joined(separator: "|")
    }

    private func credentials() -> [String: String] {
        let qd = QidianDriver.encrypt(qdInfoPlain(), key: QidianDriver.qdInfoPass, iv: QidianDriver.qdInfoIV) ?? ""
        let sdk = QidianDriver.encrypt(sdkSignPlain(), key: QidianDriver.sdkSignPass, iv: QidianDriver.sdkSignIV) ?? ""
        // SDKSign 每 60 字符插一个空格，模拟真实抓包的样子。
        let spaced = stride(from: 0, to: sdk.count, by: 60).map { offset -> String in
            let start = sdk.index(sdk.startIndex, offsetBy: offset)
            let end = sdk.index(start, offsetBy: min(60, sdk.distance(from: start, to: sdk.endIndex)))
            return String(sdk[start..<end])
        }.joined(separator: " ")
        return ["QDInfo": qd, "SDKSign": spaced, "ywkey": "fake-ywkey", "ywguid": "fake-ywguid"]
    }

    // MARK: - 3DES

    func testDes3RoundTrip() {
        let plain = "a|b|c|时间戳|中文"
        let encoded = QidianDriver.encrypt(plain, key: QidianDriver.qdInfoPass, iv: QidianDriver.qdInfoIV)
        XCTAssertNotNil(encoded)
        XCTAssertEqual(QidianDriver.decrypt(encoded ?? "", key: QidianDriver.qdInfoPass, iv: QidianDriver.qdInfoIV), plain)
    }

    func testDes3RejectsWrongKeyLength() {
        // key 长度不对时直接返回 nil，不去调 CommonCrypto 要（否则会崩）。
        XCTAssertNil(QidianDriver.encrypt("x", key: "short", iv: QidianDriver.qdInfoIV))
        XCTAssertNil(QidianDriver.decrypt("AAAA", key: QidianDriver.qdInfoPass, iv: "iv"))
    }

    func testDecryptIgnoresWhitespace() {
        // SDKSign 带空格，解码前要全部去掉。
        let encoded = QidianDriver.encrypt("hello", key: QidianDriver.sdkSignPass, iv: QidianDriver.sdkSignIV) ?? ""
        let spaced = encoded.map(String.init).enumerated().map { index, ch in
            index % 10 == 9 ? ch + " " : ch
        }.joined()
        XCTAssertEqual(QidianDriver.decrypt(spaced, key: QidianDriver.sdkSignPass, iv: QidianDriver.sdkSignIV), "hello")
    }

    // MARK: - 凭据解析

    func testParseCurlForm() {
        let raw = """
        curl 'https://h5.if.qidian.com/argus/api/v2/checkin/checkin' \\
          -H 'Cookie: QDInfo=abc%2Bdef; ywkey=KEY; ywguid=GUID' \\
          -H 'SDKSign: sign-part-1 sign-part-2' \\
          -H 'User-Agent: xxx'
        """
        let cookies = QidianDriver.parseCredentials(raw)
        XCTAssertEqual(cookies["QDInfo"], "abc%2Bdef")
        XCTAssertEqual(cookies["ywkey"], "KEY")
        XCTAssertEqual(cookies["ywguid"], "GUID")
        XCTAssertEqual(cookies["SDKSign"], "sign-part-1 sign-part-2")
    }

    func testParseHeaderLines() {
        let raw = """
        Cookie: QDInfo=Q1; ywkey=K1; ywguid=G1
        SDKSign: S1
        Accept: application/json
        """
        let cookies = QidianDriver.parseCredentials(raw)
        XCTAssertEqual(cookies["QDInfo"], "Q1")
        XCTAssertEqual(cookies["SDKSign"], "S1")
    }

    func testParseSingleCookieLine() {
        let cookies = QidianDriver.parseCredentials("QDInfo=Q2; SDKSign=S2; ywkey=K2; ywguid=G2")
        XCTAssertEqual(cookies["QDInfo"], "Q2")
        XCTAssertEqual(cookies["SDKSign"], "S2")
        XCTAssertEqual(cookies["ywkey"], "K2")
    }

    func testParseIgnoresEmptynessAndGarbage() {
        XCTAssertTrue(QidianDriver.parseCredentials("").isEmpty)
        XCTAssertTrue(QidianDriver.parseCredentials("就是一段普通文字").isEmpty)
        XCTAssertTrue(QidianDriver.parseCredentials("Cookie:").isEmpty)
    }

    // MARK: - 登录信息校验

    func testLoginInfoAcceptsCompleteCredentials() {
        let info = QidianDriver.loginInfo(credentials())
        XCTAssertNotNil(info)
        XCTAssertEqual(info?.ywkey, "fake-ywkey")
    }

    func testLoginInfoRejectsMissingItems() {
        var cookies = credentials()
        cookies.removeValue(forKey: "SDKSign")
        XCTAssertNil(QidianDriver.loginInfo(cookies), "少了 SDKSign 必须判无效，不能等签到才报错")

        var broken = credentials()
        broken["QDInfo"] = "not-base64-at-all"
        XCTAssertNil(QidianDriver.loginInfo(broken), "QDInfo 解不开也要在添加时拦下")
    }

    // MARK: - 签名

    func testSignRewritesTimestampAndHashURL() throws {
        let info = try XCTUnwrap(QidianDriver.loginInfo(credentials()))
        let context = try XCTUnwrap(QidianDriver.SignContext(info))
        let (qd, sdk) = try XCTUnwrap(context.sign("https://h5.if.qidian.com/argus/api/v2/checkin/detail"))
        let qdPlain = try XCTUnwrap(QidianDriver.decrypt(qd, key: QidianDriver.qdInfoPass, iv: QidianDriver.qdInfoIV))
        let sdkPlain = try XCTUnwrap(QidianDriver.decrypt(sdk, key: QidianDriver.sdkSignPass, iv: QidianDriver.sdkSignIV))

        let qdParts = qdPlain.components(separatedBy: "|")
        let sdkParts = sdkPlain.components(separatedBy: "|")
        XCTAssertEqual(qdParts.count, 13)
        XCTAssertEqual(sdkParts.count, 10)
        // 时间戳换成了当前毫秒，不再是夹具里的旧值。
        XCTAssertNotEqual(qdParts[QidianDriver.qdInfoTimestamp], "1700000000000")
        XCTAssertEqual(qdParts[QidianDriver.qdInfoTimestamp], sdkParts[QidianDriver.sdkSignTimestamp])
        // 没 query 的 URL，Hash(URL) 就是空串的 MD5。
        XCTAssertEqual(sdkParts[QidianDriver.sdkSignHashURL], QidianDriver.md5(""))
        // 签名证书串那一段原样保留。
        XCTAssertEqual(sdkParts[8], QidianDriver.signaturesHash)
        // 加密结果每 60 字符插了空格。
        for chunk in sdk.components(separatedBy: " ") {
            XCTAssertLessThanOrEqual(chunk.count, 60)
        }
    }

    func testUserAgentComesFromQDInfo() throws {
        let info = try XCTUnwrap(QidianDriver.loginInfo(credentials()))
        let context = try XCTUnwrap(QidianDriver.SignContext(info))
        let ua = context.userAgent
        XCTAssertTrue(ua.contains("QDReaderAndroid/7.9.486/1656/1002140"))
        XCTAssertTrue(ua.contains("Android 13; 2106118C"))
        XCTAssertTrue(ua.contains("QDJSSDK/1.0"))
    }

    // MARK: - 查询串归一化

    func testNormParamsLowercasesEncodesAndSorts() {
        XCTAssertEqual(QidianDriver.normParams("https://a.b/c"), "")
        XCTAssertEqual(QidianDriver.normParams("https://a.b/c?"), "")
        XCTAssertEqual(
            QidianDriver.normParams("https://a.b/c?B=2&a=1"),
            "a=1&b=2"
        )
        // value 会被百分号编码，再参与排序。
        XCTAssertEqual(
            QidianDriver.normParams("https://a.b/c?q=中 文&z=0"),
            "q=%E4%B8%AD%20%E6%96%87&z=0"
        )
    }

    func testMD5KnownVector() {
        XCTAssertEqual(QidianDriver.md5(""), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(QidianDriver.md5("abc"), "900150983cd24fb0d6963f7d28e17f72")
    }

    // MARK: - 报文解析

    private func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    func testResultAndMessageTolerateCaseAndStringNumbers() {
        XCTAssertEqual(QidianDriver.result(json(#"{"Result":0}"#)), 0)
        XCTAssertEqual(QidianDriver.result(json(#"{"result":"7"}"#)), 7)
        XCTAssertNil(QidianDriver.result(json(#"{"Result":null}"#)))
        XCTAssertEqual(QidianDriver.message(json(#"{"Message":" 请先登录 "}"#)), "请先登录")
        XCTAssertTrue(QidianDriver.isSessionMessage(json(#"{"Message":"登录已过期"}"#)))
        XCTAssertFalse(QidianDriver.isSessionMessage(json(#"{"Message":"签到成功"}"#)))
    }

    func testDetailParsesWeekAndBalance() {
        let data = QidianDriver.data(json("""
        {"Result":0,"Data":{"TodayCheckInStatus":1,
          "CheckInInfoOfCurrentWeek":[{"CheckInStatus":1},{"CheckInStatus":0},{"CheckInStatus":2}],
          "Balance":1234,"ChapterFragmentBalance":56}}
        """))
        XCTAssertEqual(QidianDriver.intValue(data?["TodayCheckInStatus"]), 1)
        XCTAssertEqual(QidianDriver.longValue(data?["Balance"]), 1234)
        XCTAssertEqual(QidianDriver.longValue(data?["ChapterFragmentBalance"]), 56)
        let week = (data?["CheckInInfoOfCurrentWeek"] as? [[String: Any]]) ?? []
        let signed = week.reduce(0) { partial, item in
            partial + ((QidianDriver.intValue(item["CheckInStatus"]) ?? 0) != 0 ? 1 : 0)
        }
        XCTAssertEqual(signed, 2)
    }

    // MARK: - 失败分类

    func testFailureKindMapping() {
        XCTAssertEqual(QidianDriver.failureKind(QidianDriver.QidianError.session), .sessionExpired)
        XCTAssertEqual(QidianDriver.failureKind(QidianDriver.QidianError.limited), .rateLimited)
        XCTAssertEqual(QidianDriver.failureKind(QidianDriver.QidianError.server), .serverChanged)
        XCTAssertEqual(QidianDriver.failureKind(QidianDriver.QidianError.message("x")), .unknown)
    }

    func testNoCredentialsMeansExpired() async {
        let account = PlatformAccount(
            platform: .qidian,
            accountId: "10001",
            displayName: "起点读书账号",
            cookies: [:],
            addedAt: Date(),
            enabled: true
        )
        let result = await QidianDriver().runDaily(account, options: ["checkin"])
        XCTAssertFalse(result.success)
        XCTAssertEqual(result.errorKind, .sessionExpired)
    }

    // MARK: - 平台能力开关

    func testPlatformCapabilitySwitches() {
        let kind = PlatformKind.qidian
        XCTAssertEqual(kind.label, "起点读书")
        XCTAssertTrue(kind.available)
        XCTAssertEqual(kind.taskSlots, ["checkin"])
        XCTAssertEqual(kind.taskTitles["checkin"], "每日签到")
        XCTAssertEqual(kind.loginMethods, [.paste])
        XCTAssertFalse(kind.symbol.isEmpty)
        // 豆沙包拍板：点币单位没写清，0.25.0 不展示余额（driver 恒返回 balance = nil）。
        XCTAssertEqual(kind.balanceUnit, "点币")
        XCTAssertTrue(kind.defaultOffSlots.isEmpty)
    }

    func testRegistryReturnsQidianDriver() {
        XCTAssertTrue(PlatformRegistry.driver(for: .qidian) is QidianDriver)
        XCTAssertEqual(QidianDriver.platform, .qidian)
    }
}
