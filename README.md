# 盒签 iOS

小黑盒每日签到，iOS 移植版。只保留「一键执行」，定时交给 iOS 快捷指令的个人自动化。

自用工具，不发布、不传播。

## 这是什么

上游 [heybox-checkin](https://github.com/huututu939/heybox-checkin) 是 Android 原生工程（Kotlin + Compose）。iOS 没法直接打包它的 APK，所以这里是把其中的**签名算法与协议层**重写成 Swift 的独立实现，只覆盖小黑盒一个平台。

## 已验证

签名算法用上游仓库自带的 24 组黄金向量（`Resources/vectors.json`）逐条比对，全部一致：

- 自定义 SHA-512（常量表被官方替换过，不能直接用系统实现）
- 自定义 HMAC（ipad `0x52` / opad `0x6c`）
- eE2 / eE3 字节变换
- 双多项式反射 CRC32（`0x88a4b5a0` / `0xad350290`）
- `_rnd` 算在摘要十六进制字符串的 ASCII 字节上，不是算在摘要本身

在 App 里点「算法自检」也会跑同一批向量，显示 `24/24` 即代表签名实现与官方一致。

## 结构

| 文件 | 作用 |
| --- | --- |
| `Sign.swift` | 官方 App 请求签名（native / web 两套） |
| `HeyboxClient.swift` | 请求构造、统一响应解包、错误映射 |
| `HeyboxCrypto.swift` | 登录用 RSA（PKCS#1）加密手机号 |
| `DeviceToken.swift` | WKWebView 跑数美设备指纹 SDK，取 `x_xhh_tokenid` |
| `LoginFlow.swift` | 短信验证码登录 |
| `Checkin.swift` | 签到状态查询与签到 |
| `SessionStore.swift` | 钥匙串存 pkey / 设备令牌 |
| `AppIntents.swift` | 给快捷指令调用的「小黑盒签到」动作 |

## 构建

GitHub Actions 的 `build-ipa` 工作流在 macOS runner 上出未签名 IPA，产物名 `HeyboxCheckin-unsigned.ipa`。

本地构建需要 macOS + Xcode + [xcodegen](https://github.com/yonaskolb/XcodeGen)：

```bash
xcodegen generate
xcodebuild -project HeyboxCheckin.xcodeproj -scheme HeyboxCheckin \
  -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO build
```

## 使用

1. 首次打开 App，输入手机号 → 获取验证码 → 填码登录（首次会先采设备指纹，约十几秒）。
2. 之后每天点「一键签到」，或直接用快捷指令。
3. 定时：快捷指令 → 自动化 → 个人自动化 → 每天固定时间 → 添加动作「小黑盒签到」→ 关闭「运行前询问」。

## 已知限制

- 设备指纹依赖数美网页 SDK 在 WKWebView 里的运行结果，iOS 的指纹特征与 Android 不同。SDK 拿不到令牌时会明确报错，不会静默失败。
- 没有实现人机验证：服务端要求 `show_captcha` 时只能提示去网页端登录。
- 只有小黑盒，没有上游其余平台。

## 许可

协议与算法移植自 [huututu939/heybox-checkin](https://github.com/huututu939/heybox-checkin)（MIT）。
