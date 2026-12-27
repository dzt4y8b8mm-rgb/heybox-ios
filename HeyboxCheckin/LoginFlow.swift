import Foundation
import UIKit

/// 短信验证码登录。与上游一致：这台机发码 → 手机收码 → 回来填。
/// 不处理人机验证，真被要求了就把服务端那句提示直接抛出来。
@MainActor
final class LoginFlow: ObservableObject {

    enum Stage: Equatable {
        case idle
        case preparing
        case codeSent(String)
        case verifying
        case done(String)
    }

    @Published private(set) var stage: Stage = .idle

    private var pending: HeyboxConfig?
    private var pendingPhone: String?

    var hasPendingCode: Bool { pending != nil }

    /// 发验证码。第一次会先采设备指纹（十几秒），之后走缓存。
    func requestCode(rawPhone: String) async throws -> String {
        let phone = try HeyboxCrypto.normalizePhone(rawPhone)

        stage = .preparing

        let token: String
        if let cached = SessionStore.cachedToken() {
            token = cached
        } else {
            token = try await DeviceTokenProvider.shared.fetch()
            SessionStore.saveToken(token)
        }

        let systemVersion = UIDevice.current.systemVersion
        let config = HeyboxConfig.pending(token: token, osVersion: systemVersion)
        let client = HeyboxClient(config: config)
        let raw = try await client.native(
            endpoint: "/account/get_login_code/",
            body: ["phone_num": try HeyboxCrypto.encryptPhone(phone)]
        )
        // 小黑盒会在「短信根本没发出去」的情况下回 status=show_captcha。
        // 这里必须把响应拆开看，否则界面会显示「验证码已发送」，用户只能干等。
        _ = try HeyboxClient.unwrap(endpoint: "/account/get_login_code/", raw: raw)

        // 设备指纹是设备身份的一部分，登录成功后要沿用同一个 deviceId。
        pending = config
        pendingPhone = phone
        let message = "验证码已发送至尾号 \(String(phone.suffix(4)))"
        stage = .codeSent(message)
        return message
    }

    /// 填验证码完成登录，成功后写入钥匙串。
    func verify(code: String) async throws -> HeyboxConfig {
        guard let config = pending, let phone = pendingPhone else {
            throw HeyboxError.input("请先获取验证码")
        }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: "^\\d+$", options: .regularExpression) != nil else {
            throw HeyboxError.input("验证码格式不正确")
        }

        stage = .verifying
        let client = HeyboxClient(config: config)
        let raw = try await client.native(
            endpoint: "/account/login_code/",
            extra: [("code", trimmed), ("is_new_device", "1")],
            body: ["phone_num": try HeyboxCrypto.encryptPhone(phone)]
        )
        let result = try HeyboxClient.unwrap(endpoint: "/account/login_code/", raw: raw)

        let profile = result["profile"] as? [String: Any]
        let accountDetail = result["account_detail"] as? [String: Any]
        let account = stringValue(profile?["heybox_id"])
        let userid = stringValue(accountDetail?["userid"])
        let pkey = result["pkey"] as? String ?? ""

        guard !account.isEmpty,
              account.allSatisfy({ $0.isNumber }),
              account == userid,
              !pkey.isEmpty else {
            throw HeyboxError.response("登录响应里的账号或凭据无效")
        }

        var authenticated = config
        authenticated.session.heyboxId = account
        authenticated.session.pkey = pkey

        // shader 版本以服务端下发为准，拿不到就用本地兜底值。
        let refreshed = HeyboxClient(config: authenticated)
        if let shader = await refreshed.shaderFix(), !shader.isEmpty {
            authenticated.shaderVersion = shader
        }

        guard SessionStore.save(authenticated) else {
            throw HeyboxError.response("钥匙串写入失败，账号没保存上。原来的登录信息没被动过，可以直接再登录一次。")
        }
        pending = nil
        pendingPhone = nil

        let message = "已登录：小黑盒 ID \(account)"
        stage = .done(message)
        return authenticated
    }

    func cancel() {
        pending = nil
        pendingPhone = nil
        stage = .idle
    }

    private func stringValue(_ any: Any?) -> String {
        switch any {
        case let v as String: return v.trimmingCharacters(in: .whitespacesAndNewlines)
        case let v as Int: return String(v)
        case let v as Int64: return String(v)
        case let v as NSNumber: return v.stringValue
        default: return ""
        }
    }
}
