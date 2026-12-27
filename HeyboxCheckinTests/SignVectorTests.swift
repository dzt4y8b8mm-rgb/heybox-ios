import Foundation
import XCTest
@testable import HeyboxCheckin

/// 签名黄金向量：24 组由上游 Kotlin 实现算出的固定值。
/// 这里任何一条挂了，说明签名实现被改坏了，所有小黑盒请求都会失败。
/// 用 `#filePath` 定位仓库里的 vectors.json，不依赖 App bundle 资源。
final class SignVectorTests: XCTestCase {

    private struct Vector: Decodable {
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

    private func loadVectors() throws -> [Vector] {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // HeyboxCheckinTests
            .deletingLastPathComponent()   // 仓库根
            .appendingPathComponent("HeyboxCheckin/Resources/vectors.json")
        let data = try Data(contentsOf: file)
        return try JSONDecoder().decode([Vector].self, from: data)
    }

    func testVectorsFileIsPresent() throws {
        let vectors = try loadVectors()
        XCTAssertEqual(vectors.count, 24, "黄金向量数量变了，先确认是不是误删")
    }

    func testAllGoldenVectors() throws {
        for v in try loadVectors() {
            let sig = Sign.nativeSignature(
                path: v.path,
                timeSeconds: v.time,
                debugInfo: v.debugInfo,
                osVersion: v.osVersion,
                version: v.version,
                shaderVersion: v.shader
            )
            XCTAssertEqual(sig.hkey, v.hkey, "\(v.id) 的 hkey 对不上")
            XCTAssertEqual(sig.rnd, v.rnd, "\(v.id) 的 rnd 对不上")
        }
    }
}
