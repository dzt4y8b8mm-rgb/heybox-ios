import Foundation

/// B 站网页设备档案上报（`gaia-gateway/ExClimbWuzhi`）的 payload 与设备信息。
///
/// 为什么需要它：扫码登录拿到的是 passport 的凭据，`buvid3` 是后来从 `finger/spi` 取的，
/// B 站服务端**没有这台设备**的档案；分享这类写接口会直接回 `-403`（账号异常）。
/// 上报一次档案就长期复用，只在 `buvid3` 变了（重新登录 / 换了指纹）之后重做。
///
/// 字段名照上游 `core/platform/bilibili/BilibiliGaia.kt`（其注释说明取自
/// bilibili-API-collect 的公开抓包，未使用 BiliBiliToolPro 的 GPL 模板）。
/// 具体值按本机身份生成，形状真实即可。
enum BilibiliGaia {

    struct Device {
        var screenWidth: Int = 393
        var screenHeight: Int = 873
        var language: String = "zh-CN"
        var timeZone: String = "Asia/Shanghai"

        static func current() -> Device {
            let language = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
            let zone = TimeZone.current.identifier
            return Device(
                screenWidth: 393,
                screenHeight: 873,
                language: language.isEmpty ? "zh-CN" : language,
                timeZone: zone.isEmpty ? "Asia/Shanghai" : zone
            )
        }
    }

    static let reportURL = "https://api.bilibili.com/x/internal/gaia-gateway/ExClimbWuzhi"

    /// 组装 payload（一层套一层的混淆 JSON）。
    static func payload(userAgent: String, deviceUUID: String, device: Device = .current()) -> String {
        let width = device.screenWidth
        let height = device.screenHeight

        let inner: [String: Any] = [
            "2673": 0,
            "5766": 24,
            "6527": 0,
            "7003": 1,
            "807e": 1,
            "b8ce": userAgent,
            "641c": 0,
            "07a4": device.language,
            "1c57": 32,
            "0bd0": 6,
            "748e": [width, height],
            "d61f": [width, max(height - 48, 1)],
            "fc9d": -480,
            "6aa9": device.timeZone,
            "75b8": 1,
            "3b21": 1,
            "8a1c": 0,
            "d52f": "not available",
            "adca": "Linux armv8l",
            "80c9": [Any](),
            "13ab": canvas(),
            "bfe9": canvas(),
            "a3c1": ["WebGL", "experimental-webgl", "WebGL2"],
            "6bc5": "Adreno (TM) 730",
            "ed31": 0,
            "72bd": 0,
            "097b": 0,
            "52cd": [10, 0, 0],
            "a658": ["Roboto", "Noto Sans CJK SC", "sans-serif"],
            "d02f": String(format: "%.17f", locale: Locale(identifier: "en_US_POSIX"),
                            Double.random(in: 0..<1)),
        ]

        let ab: [String: Any] = [
            "b_ut": 7,
            "home_version": "V8",
            "in_new_ab": true,
            "ab_version": ["for_ai_home_version": "1", "rcmd_timeout_config": "1"],
            "ab_split_num": ["for_ai_home_version": 1],
            "uniq_page_id": UUID().uuidString,
            "is_modern": true,
        ]
        let abText = (try? JSONSerialization.data(withJSONObject: ab))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        let top: [String: Any] = [
            "3064": 1,
            "5062": String(Int64(Date().timeIntervalSince1970 * 1000)),
            "03bf": "https%3A%2F%2Fwww.bilibili.com%2F",
            "39c8": "333.1007.fp.risk",
            "34f1": "",
            "d402": "",
            "654a": "",
            "6e7c": "\(width)x\(height)",
            "3c43": inner,
            "54ef": abText,
            "8b94": "",
            "df35": deviceUUID,
            "07a4": device.language,
            "5f45": NSNull(),
            "db46": 0,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: top),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private static func canvas() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        return Data(bytes).base64EncodedString()
    }
}
