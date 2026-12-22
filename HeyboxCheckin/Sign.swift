import Foundation
import CommonCrypto

/// 小黑盒 APP 请求签名。
/// 移植自 heybox-checkin 的 HeyboxSign.kt（MIT），对应官方 1.3.402 / build 1155 / shader 14。
/// 全部为纯计算：自定义 SHA-512（改过常量表）、自定义 HMAC（ipad 0x52 / opad 0x6c）、
/// 双多项式反射 CRC32。已用 24 组黄金向量校验。
enum Sign {

    static let appVersion = "1.3.402"
    static let appBuild = "1155"
    static let shaderVersion = "14"

    private static let hkeyKey: [UInt8] = Array("LFEJGJJOKCEHODNMNFIKKONFBKIHJFKB".utf8)
    private static let polyHkey: UInt32 = 0x88a4_b5a0
    private static let polyRnd: UInt32 = 0xad35_0290

    private static let alphabet = Array("AB45STUVWZEFGJ6CH01D237IXYPQRKLMN89")
    private static let dailyAlphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    // MARK: - SHA-512 常量表（官方做了替换，不能直接用系统实现）

    private static let k: [UInt64] = [
        0x428a_2f98_d728_ae22, 0x7137_4491_23ef_65cd, 0xb5c0_fbcf_ec4d_3b2f, 0xe9b5_dba5_8189_dbbc,
        0x3956_c25b_f348_b538, 0x59f1_11f1_b605_d019, 0x923f_82a4_af19_4f9b, 0xab1c_5ed5_da6d_8118,
        0xd807_aa98_a303_0242, 0x1283_5b01_4570_6fbe, 0x2431_85be_4ee4_b28c, 0x550c_7dc3_d5ff_b4e2,
        0x72be_5d74_f27b_896f, 0x80de_b1fe_3b16_96b1, 0x9bdc_06a7_25c7_1235, 0xc19b_f174_cf69_2694,
        0xe49b_69c1_9ef1_4ad2, 0xefbe_4786_384f_25e3, 0x0fc1_9dc6_8b8c_d5b5, 0x240c_a1cc_77ac_9c65,
        0x2de9_2c6f_592b_0275, 0x4a74_84aa_6ea6_e483, 0x5cb0_a9dc_bd41_fbd4, 0x76f9_88da_8311_53b5,
        0x983e_5152_ee66_dfab, 0xa831_c66d_2db4_3210, 0xb003_27c8_98fb_213f, 0xbf59_7fc7_beef_0ee4,
        0xc6e0_0bf3_3da8_8fc2, 0xd5a7_9147_930a_a725, 0x06ca_6351_e003_826f, 0x1429_2967_0a0e_6e70,
        0x27b7_0a85_46d2_2ffc, 0x2e1b_2138_5c26_c926, 0x4d2c_6dfc_5ac4_2aed, 0x5338_0d13_9d95_b3df,
        0x650a_7354_8baf_63de, 0x766a_0abb_3c77_b2a8, 0x81c2_c92e_47ed_aee6, 0x9272_2c85_1482_353b,
        0xa2bf_e8a1_4cf1_0364, 0xa81a_664b_bc42_3001, 0xc24b_8b70_d0f8_9791, 0xc76c_51a3_0654_be30,
        0xd192_e819_d6ef_5218, 0xd699_0624_5565_a910, 0xf40e_3585_5771_202a, 0x106a_a070_32bb_d1b8,
        0x19a4_c116_b8d2_d0c8, 0x1e37_6c08_5141_ab53, 0x2748_774c_df8e_eb99, 0x34b0_bcb5_e19b_48a8,
        0x391c_0cb3_c5c9_5a63, 0x4ed8_aa4a_e341_8acb, 0x5b9c_ca4f_7763_e373, 0x682e_6ff3_d6b2_b8a3,
        0x748f_82ee_5def_b2fc, 0x78a5_636f_4317_2f60, 0x84c8_7814_a1f0_ab72, 0x8cc7_0208_1a64_39ec,
        0x7ba0_ea2d_9816_0007, 0x7eab_f2d0_c21f_964a, 0x8dbe_8d03_8b40_9545, 0x90bb_1721_582e_8285,
        0x99a2_ad45_936d_4e61, 0x9f86_e289_fe03_e73a, 0xa84c_4472_faa9_a82f, 0xb3df_34fc_e89e_0532,
        0xb99b_b8d7_b173_534f, 0xbc76_cbab_1aea_1f9c, 0xc226_a69a_780f_3cc3, 0xd304_f19a_a233_957d,
        0xde1b_e20a_2121_29dd, 0xe39b_b437_5514_1950, 0xee84_927c_ea48_ddd2, 0xf3ed_d277_3c52_3b67,
        0xfbfd_fe53_a8d3_2f2a, 0x0bee_2c7a_b77e_9e25, 0x0e90_181c_f1b0_9e56, 0x25f5_7204_c725_bed8,
    ]

    private static let iv: [UInt64] = [
        0x6a09_e667_f3bc_c908, 0xbb67_ae85_84ca_a73b, 0x3c6e_f372_fe94_f82b, 0xa54f_f53a_5f1d_36f1,
        0x510e_527f_ade6_82d1, 0x9b05_688c_2b3e_6c1f, 0x1f83_d9ab_fb41_bd6b, 0x5be0_cd19_137e_2179,
    ]

    // MARK: - 对外结果

    struct NativeSignature {
        let time: String
        let nonce: String
        let hkey: String
        let rnd: String
    }

    // MARK: - 主签名

    static func nativeSignature(
        path: String,
        timeSeconds: Int64,
        debugInfo: String,
        osVersion: String,
        version: String = appVersion,
        shaderVersion: String = shaderVersion
    ) -> NativeSignature {
        let time = String(timeSeconds)

        let stdDigest = hmacSHA512(key: hkeyKey, data: Array((path + time + debugInfo).utf8))
        let customDigest = customHmacSHA512(
            keyInput: eE2(path + time),
            data: eE3(debugInfo + osVersion + version)
        )
        let customHex = customDigest.hexLower()

        return NativeSignature(
            time: time,
            nonce: makeNativeNonce(timeSeconds: timeSeconds),
            hkey: javaHex(crc32Reflected(stdDigest, polyHkey)),
            rnd: shaderVersion + ":" + javaHex(crc32Reflected(Array(customHex.utf8), polyRnd))
        )
    }

    static func makeNativeNonce(timeSeconds: Int64) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: TimeInterval(timeSeconds))
        let c = cal.dateComponents([.year, .month, .day], from: date)
        let day = (c.year ?? 1970) * 10000 + (c.month ?? 1) * 100 + (c.day ?? 1)

        var table: [Character] = []
        table.reserveCapacity(32)
        for i in 0..<32 {
            let idx = ((day + 705 + i * 7) % 62 + 62) % 62
            table.append(dailyAlphabet[idx])
        }
        return String((0..<32).map { _ in table[Int.random(in: 0..<table.count)] })
    }

    static func normalizePath(_ path: String) -> String {
        "/" + path.split(separator: "/").joined(separator: "/") + "/"
    }

    // MARK: - Web 签名（任务列表等 web 接口用）

    struct WebSignature {
        let time: String
        let nonce: String
        let hkey: String
    }

    static func webSignature(
        path: String,
        timeSeconds: Int64 = Int64(Date().timeIntervalSince1970),
        nonce: String? = nil
    ) -> WebSignature {
        let n = nonce ?? randomHexUpper(16)

        let timePart = mapChars(String(timeSeconds + 1), Array(alphabet.dropLast(2)))
        let pathPart = mapChars(normalizePath(path), alphabet)
        let noncePart = mapChars(n, alphabet)

        let maxLen = max(timePart.count, pathPart.count, noncePart.count)
        var mixed: [Character] = []
        mixed.reserveCapacity(maxLen * 3)
        for i in 0..<maxLen {
            if i < timePart.count { mixed.append(timePart[i]) }
            if i < pathPart.count { mixed.append(pathPart[i]) }
            if i < noncePart.count { mixed.append(noncePart[i]) }
        }

        let digest = md5Hex(String(mixed.prefix(20)))
        let input = Array(digest.suffix(6)).map { Int($0.unicodeScalars.first!.value) }

        var total = input[4] + input[5]
        for row in 0..<4 {
            var acc = 0
            for col in 0..<4 {
                acc ^= webTransform(index: ((col - row) + 4) % 4, input[col])
            }
            total += acc
        }

        let hkey = String(mapChars(String(digest.prefix(5)), Array(alphabet.dropLast(4))))
            + String(format: "%02d", ((total % 100) + 100) % 100)

        return WebSignature(time: String(timeSeconds), nonce: n, hkey: hkey)
    }

    private static func webTransform(index: Int, _ n: Int) -> Int {
        switch index {
        case 0: return sigmaS(n)
        case 1: return sigmaC(n)
        case 2: return sigmaK(n)
        default: return triple(n)
        }
    }

    private static func mapChars(_ text: String, _ chars: [Character]) -> [Character] {
        var out: [Character] = []
        out.reserveCapacity(text.count)
        for ch in text {
            let code = Int(ch.unicodeScalars.first!.value)
            out.append(chars[code % chars.count])
        }
        return out
    }

    private static func doubleByte(_ n: Int) -> Int {
        (n & 128) != 0 ? (((n << 1) ^ 27) & 255) : ((n << 1) & 255)
    }

    private static func triple(_ n: Int) -> Int { doubleByte(n) ^ n }
    private static func sigmaK(_ n: Int) -> Int { triple(doubleByte(n)) }
    private static func sigmaC(_ n: Int) -> Int { sigmaK(triple(doubleByte(n))) }
    private static func sigmaS(_ n: Int) -> Int { sigmaC(n) ^ sigmaK(n) ^ triple(n) }

    private static func randomHexUpper(_ byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for i in 0..<byteCount { bytes[i] = UInt8.random(in: 0...255) }
        return bytes.map { String(format: "%02X", $0) }.joined()
    }

    private static func md5Hex(_ s: String) -> String {
        let bytes = Array(s.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        CC_MD5(bytes, CC_LONG(bytes.count), &digest)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 自定义 SHA-512

    static func customSHA512(_ input: [UInt8]) -> [UInt8] {
        let paddedSize = ((input.count + 1 + 16 + 127) / 128) * 128
        var padded = [UInt8](repeating: 0, count: paddedSize)
        padded.replaceSubrange(0..<input.count, with: input)
        padded[input.count] = 0x80
        let bits = UInt64(input.count) * 8
        writeBE(&padded, paddedSize - 16, 0)
        writeBE(&padded, paddedSize - 8, bits)

        var state = iv
        var w = [UInt64](repeating: 0, count: 80)

        var offset = 0
        while offset < paddedSize {
            for i in 0..<16 {
                w[i] = readBE(padded, offset + i * 8)
            }
            for i in 16..<80 {
                w[i] = smallSigma1(w[i - 2]) &+ w[i - 7] &+ smallSigma0(w[i - 15]) &+ w[i - 16]
            }

            var a = state[0], b = state[1], c = state[2], d = state[3]
            var e = state[4], f = state[5], g = state[6], h = state[7]

            for i in 0..<80 {
                let t1 = h &+ bigSigma1(e) &+ ch(e, f, g) &+ k[i] &+ w[i]
                let t2 = bigSigma0(a) &+ maj(a, b, c)
                let newE = d &+ t1
                h = g; g = f; f = e; e = newE
                d = c; c = b; b = a; a = t1 &+ t2
            }

            state[0] = state[0] &+ a; state[1] = state[1] &+ b
            state[2] = state[2] &+ c; state[3] = state[3] &+ d
            state[4] = state[4] &+ e; state[5] = state[5] &+ f
            state[6] = state[6] &+ g; state[7] = state[7] &+ h
            offset += 128
        }

        var out = [UInt8](repeating: 0, count: 64)
        for i in 0..<8 { writeBE(&out, i * 8, state[i]) }
        return out
    }

    /// 自定义 HMAC：ipad = 0x52，opad = 0x6c（不是标准 SHA-512 的 0x36 / 0x5c）。
    static func customHmacSHA512(keyInput: [UInt8], data: [UInt8]) -> [UInt8] {
        var key = keyInput
        if key.count > 128 { key = customSHA512(key) }
        var ipad = [UInt8](repeating: 0x52, count: 128)
        var opad = [UInt8](repeating: 0x6c, count: 128)
        for i in 0..<key.count {
            ipad[i] ^= key[i]
            opad[i] ^= key[i]
        }
        return customSHA512(opad + customSHA512(ipad + data))
    }

    /// 标准 HMAC-SHA512（走系统实现）。
    static func hmacSHA512(key: [UInt8], data: [UInt8]) -> [UInt8] {
        var k = key
        if k.count > 128 { k = sha512(k) }
        var ipad = [UInt8](repeating: 0x36, count: 128)
        var opad = [UInt8](repeating: 0x5c, count: 128)
        for i in 0..<k.count {
            ipad[i] ^= k[i]
            opad[i] ^= k[i]
        }
        return sha512(opad + sha512(ipad + data))
    }

    /// 标准 SHA-512，用 CommonCrypto。
    static func sha512(_ bytes: [UInt8]) -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: 64)
        bytes.withUnsafeBytes { raw in
            var ctx = CC_SHA512_CTX()
            CC_SHA512_Init(&ctx)
            CC_SHA512_Update(&ctx, raw.baseAddress, CC_LONG(bytes.count))
            CC_SHA512_Final(&digest, &ctx)
        }
        return digest
    }

    // MARK: - 变换

    static func eE2(_ s: String) -> [UInt8] {
        let raw = Array(s.utf8)
        let nul = raw.firstIndex(of: 0)
        let end = min(127, nul ?? raw.count)
        var out = Array(raw[0..<end])
        for i in 0..<out.count {
            let c = Int(out[i])
            let x = (c & 0x7f) ^ 0x37
            if x == 0 || (i + 1) % 3 == 0 {
                out[i] = UInt8(((c & 7) << 4) ^ 0x37)
            } else {
                out[i] = UInt8(x)
            }
        }
        return out
    }

    static func eE3(_ s: String) -> [UInt8] {
        var out = eE2(s)
        for i in 0..<out.count {
            let c = Int(out[i])
            let x = (c & 0x7f) ^ 0x46
            if x == 0 || (i + 1) % 5 == 0 {
                out[i] = UInt8(((c & 31) << 2) ^ 0x46)
            } else {
                out[i] = UInt8(x)
            }
        }
        return out
    }

    /// 反射 CRC32，可指定多项式。
    static func crc32Reflected(_ bytes: [UInt8], _ poly: UInt32) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            crc ^= UInt32(b)
            for _ in 0..<8 {
                if crc & 1 != 0 {
                    crc = (crc >> 1) ^ poly
                } else {
                    crc >>= 1
                }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    /// 等价 Kotlin 的 Integer.toHexString(...).uppercase()：无前导零，32 位补码。
    static func javaHex(_ v: UInt32) -> String {
        String(v, radix: 16, uppercase: true)
    }

    // MARK: - 位运算

    private static func ror(_ x: UInt64, _ bits: Int) -> UInt64 {
        (x >> UInt64(bits)) | (x << UInt64(64 - bits))
    }
    private static func bigSigma0(_ x: UInt64) -> UInt64 { ror(x, 21) ^ ror(x, 31) ^ ror(x, 39) }
    private static func bigSigma1(_ x: UInt64) -> UInt64 { ror(x, 14) ^ ror(x, 18) ^ ror(x, 41) }
    private static func smallSigma0(_ x: UInt64) -> UInt64 { ror(x, 1) ^ ror(x, 8) ^ (x >> 7) }
    private static func smallSigma1(_ x: UInt64) -> UInt64 { ror(x, 38) ^ ror(x, 55) ^ (x >> 6) }
    private static func ch(_ x: UInt64, _ y: UInt64, _ z: UInt64) -> UInt64 { (x & (y ^ z)) ^ y }
    private static func maj(_ x: UInt64, _ y: UInt64, _ z: UInt64) -> UInt64 { (x & (y | z)) | (y & z) }

    private static func readBE(_ b: [UInt8], _ offset: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v = (v << 8) | UInt64(b[offset + i]) }
        return v
    }

    private static func writeBE(_ b: inout [UInt8], _ offset: Int, _ value: UInt64) {
        for i in 0..<8 {
            b[offset + i] = UInt8((value >> UInt64(56 - 8 * i)) & 0xff)
        }
    }
}

// MARK: - 辅助

extension Array where Element == UInt8 {
    func hexLower() -> String {
        map { String(format: "%02x", $0) }.joined()
    }
}

/// 用内置黄金向量自检签名实现是否正确。
/// 返回 (通过数, 总数, 失败详情)。App 里点「算法自检」就会显示结果。
enum SelfCheck {

    struct Vector: Decodable {
        let id: String
        let path: String
        let time: Int64
        let debugInfo: String
        let osVersion: String
        let version: String
        let shader: String
        let hkey: String
        let rnd: String
    }

    static func run() -> (passed: Int, total: Int, failures: [String]) {
        guard let url = Bundle.main.url(forResource: "vectors", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let vectors = try? JSONDecoder().decode([Vector].self, from: data) else {
            return (0, 0, ["找不到测试向量文件 vectors.json"])
        }

        var passed = 0
        var failures: [String] = []
        for v in vectors {
            let sig = Sign.nativeSignature(
                path: v.path,
                timeSeconds: v.time,
                debugInfo: v.debugInfo,
                osVersion: v.osVersion,
                version: v.version,
                shaderVersion: v.shader
            )
            if sig.hkey == v.hkey && sig.rnd == v.rnd {
                passed += 1
            } else {
                failures.append("\(v.id): hkey \(sig.hkey)≠\(v.hkey) / rnd \(sig.rnd)≠\(v.rnd)")
            }
        }
        return (passed, vectors.count, failures)
    }
}
