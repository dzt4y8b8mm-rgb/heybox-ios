# 盒签 · HeyboxCheckin iOS

[![build-ipa](https://github.com/dzt4y8b8mm-rgb/heybox-ios/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/dzt4y8b8mm-rgb/heybox-ios/actions/workflows/build-ipa.yml)

小黑盒、哔哩哔哩、米游社、库街区、百度贴吧、微博、杉果、什么值得买、森空岛、网易云音乐、天翼云盘、夸克网盘、vivo 社区的每日签到，做成一个原生 iOS App。

纯本地运行：没有服务器、没有云端账号、没有埋点。登录凭据只存在你自己的钥匙串里。

> ### 🤖 豆包 AI 生成
> **本项目的代码由豆包（Doubao）AI 生成**，由 [dzt4y8b8mm-rgb](https://github.com/dzt4y8b8mm-rgb) 提需求、逐版验证（真机安装、签到实测）并发布。
> 生成过程中的人工介入：需求描述、真机反馈、崩溃与超时定位。算法与协议不是原创，见[上游项目与致谢](#上游项目与致谢)。

> **本项目是 [huututu939/heybox-checkin](https://github.com/huututu939/heybox-checkin)（Android 原版）的 iOS 移植**，协议、签名算法、签到流程均移植自上游，详见[上游项目与致谢](#上游项目与致谢)。

---

## 快速开始

1. **下载** — 到 [Releases](../../releases) 拿最新的 `HeyboxCheckin-unsigned.ipa`（**未签名**，需要自己签）。
2. **安装** — 用 SideStore / AltStore / TrollStore 签名装，扩展能正常加载；LiveContainer 也能用，但灵动岛和快捷指令会打折。细节见[安装](#安装)。
3. **添加账号** — 账号 → 添加 → 选平台 → 选登录方式，登录成功自动写回。一个平台可以加多个号。
4. **签到** — 「今天」页点一键执行；想每天自动跑就建个快捷指令，用里面的「一键签到」动作。

要求 iOS 16.1 及以上。首次打开会申请通知权限，**允许**后到点提醒才会响。

---

## 目录

- [快速开始](#快速开始)
- [功能](#功能)
- [安装](#安装)
- [实现方法](#实现方法)
- [构建](#构建)
- [登录方式](#登录方式)
- [已知限制](#已知限制)
- [常见问题](#常见问题)
- [维护约定](#维护约定)
- [遇到问题怎么反馈](#遇到问题怎么反馈)
- [更新日志](CHANGELOG.md)
- [协作与分工](#协作与分工)
- [上游项目与致谢](#上游项目与致谢)
- [上游同步账本](UPSTREAM.md)
- [实现细节](docs/IMPLEMENTATION.md)
- [界面规则](DESIGN.md)
- [免责声明](#免责声明)
- [许可](#许可)

---

## 功能

### 界面

| 今天 | 账号 | 锁屏实时活动 |
| :--: | :--: | :--: |
| <img src="docs/screenshots/today.jpg" width="240" alt="今天页"> | <img src="docs/screenshots/accounts.jpg" width="240" alt="账号页"> | <img src="docs/screenshots/live-activity.jpg" width="360" alt="锁屏实时活动"> |
| 进度条 + 一键执行，按平台分组的今日任务 | 多平台多账号，状态点、掩码 ID、启停一目了然 | 锁屏上看还差几个、每个账号卡在哪 |

### 签到

| 平台 | 登录方式 | 任务 |
| --- | --- | --- |
| 小黑盒 | 手机号 + 短信验证码 | 签到、看帖、看视频、分享（4 项，可在账号页左滑「任务」里单独开关） |
| 哔哩哔哩 | 扫码 / 网页登录 | 观看、漫画、大会员权益、分享（4 项，默认关分享；分享遇风控自动停 7 天） |
| 米游社 | 网页登录（扫码只用于补 stoken） | 社区打卡、原神、崩铁、绝区零、崩坏3、星布谷地（6 项，默认关崩坏3） |
| 库街区 | 网页登录 | 鸣潮、战双（2 项，月度签到；没绑角色的那项自动跳过，不计入完成度） |
| 百度贴吧 | 网页登录 / 粘贴 Cookie | 关注的吧逐个签到（1 项，单次最多签 100 个吧，按 1.2 秒间隔排队） |
| 微博 | 网页登录（passport 登录表单页；访客态会被识别出来，必须真登录） | 关注的超话逐个签到（1 项，``/ajax_proxy/chaohua/page/checkin``，最多 20 页） |
| 杉果 | 网页登录（移动端登录页 `/mobile/sign_in`，照上游） | 任务中心每日打卡（1 项，果豆奖励；``access_token`` 过期自动用 ``refresh_token`` 续，续到的新令牌立刻写回账号——它是一次性轮换的） |
| 什么值得买 | 网页登录 | App 端每日签到（1 项，积分与连签天数；表单 MD5 签名 + DES 设备串） |
| 森空岛 | 扫码登录 | 明日方舟、终末地（2 项，按绑定角色逐个签；``cred`` 两小时过期会自动用 OAuth token 续） |
| 网易云音乐 | 网页登录（直接开 PC 登录页 `/login`，手机号或扫码） | 成长值签到、云贝签到（2 项） |
| 天翼云盘 | 扫码登录 | 个人云每日签到（1 项，奖励空间 MB；每天先换 sessionKey） |
| 夸克网盘 | 扫码登录（夸克账号中心 CAS 的二维码，扫完换 `service_ticket`） | 每日签到（1 项，奖励空间 MB；签到时用票据本地现算 `kps` / `sign` / `vcode`，票据过期先自动续） |
| vivo社区 | 网页登录（vivo 通行证授权页，带 `redirect_uri` 跳回社区） | 每日签到（1 项，积分与连签天数；无签名、无设备指纹） |

- **多账号**：每个平台可以加多个账号，分别设任务、单独暂停（账号页左滑）。
- **账号详情页看状态、管任务**：点进某个账号看到当天各任务状态（等待 / 执行中 / 已完成 / 失败）、逐项开关和重新登录入口；停用、删除、改备注仍在账号页左滑里。详情页不放「执行」，执行统一走「今天」页。
- **一键执行**：首页一个按钮跑完所有启用账号。App 内按顺序一个个跑（有意放慢，降低同一出口 IP 连打多平台被风控的概率）；快捷指令那条路是并发的，单个账号另有 20 秒兜底。
- **快捷指令**：暴露两个 `AppIntent`——「一键签到」跑所有启用账号，「签到指定账号」只跑你勾中的账号（可多选）。账号多、整条跑不完时，在快捷指令里放几个「签到指定账号」，一个动作跑一两个，就不会整条 `timeout`。
- **应用内更新**：设置 → 检查更新，发现新版本可以直接把 IPA 下到本机（`Documents/Downloads`），
  下完弹系统分享面板，存到「文件」或直接交给 SideStore / AltStore 安装；设置 → 已下载 可以查看、左滑删除或用其他 App 打开。
- **进度按权益算**：没开大会员就只算 3 项，首页显示 `3/3` 而不是 `3/4`；库街区 / 米游社没绑角色的那个游戏同理，只算绑了的那一项，任务行标「不适用」。绑定结果是进页面就查的，不用等执行过一次才生效。
- **添加账号是两级**：「账号 → 添加」先选平台再选登录方式，点进去才是独立的登录页，不在一页里换表单。
- **报错一律弹窗**：失败、风控、人机验证都走系统弹窗说清楚，关掉后停原页面、已填内容不清空；成功摘要、多账号汇总这类结果留在页面里。
- **二级页下拉刷新**：从「账号」「今天」点进去的账号详情页都能下拉重查一次登录态与完成项，不动当天已记录的结果。

### 提醒

- **到点未完成提醒**：不依赖快捷指令、不依赖后台唤醒，App 打开时把未来 30 天的本地通知提前预约好，到点由系统自己弹。
- **实时活动 / 灵动岛**：有账号没签完时，锁屏和灵动岛挂一张卡片，显示还差几个、差哪几个。
- **自动收尾**：全部签完自动关掉实时活动、撤掉当天的提醒；跨零点自动按新的一天重新算。

### 其它

- 每天只自动检测一次（跨零点失效），下拉可手动刷新。
- 记录页按平台筛选，能看到每个账号每天每一项的结果。
- 运行日志：每个请求一条（方法、脱敏路径、状态码、耗时），可保留 1 / 7 / 15 / 30 天或永久，能直接分享出去定位问题。
- 权限页：通知、实时活动的授权状态一目了然，点了跳系统设置。

---

## 安装

仓库只提供**未签名 IPA**，需要自己签名或用侧载工具安装。

**第一步：下载** — 到 [Releases](../../releases) 取最新的 `HeyboxCheckin-unsigned.ipa`。

**第二步：安装（按推荐顺序）**

### 首选：SideStore / AltStore / TrollStore

用开发者证书签名安装，**扩展能正常加载**，实时活动、锁屏卡片、灵动岛、快捷指令动作全部可用。

- **SideStore** — 免电脑续签，需要先配好配对文件与 Anisette 服务器。**推荐这个。**
- **AltStore** — 同源方案，需要一台电脑做 AltServer 中转。
- **TrollStore** — 系统版本在支持范围内（CoreTrust 漏洞）时最省事，永久签名。

### 次选：LiveContainer

不用签名、不占证书名额，但它是把 App 跑在容器里，**Widget 扩展不一定被加载**：

- 能签到，但**锁屏实时活动、灵动岛卡片大概率失效**；
- 快捷指令里的「一键签到」动作可能调不到。

也就是说：只想点按钮签到，LiveContainer 够用；想要提醒、锁屏卡片、快捷指令，用 SideStore。

**第三步：开权限** — 首次打开会申请通知权限，**必须允许**，否则到点提醒排不进去。
装完到「设置 → 关于 → 权限」可以确认状态。

要求 iOS 16.1 及以上（实时活动用了 ActivityKit）。

---

## 实现方法

SwiftUI 单 App + 一个 Widget 扩展，没有第三方依赖，工程用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 的 `project.yml` 描述。

签名、13 个平台的登录与签到协议、每个「为什么这么做」的踩坑记录，都在 **[docs/IMPLEMENTATION.md](docs/IMPLEMENTATION.md)**：小黑盒自定义 SHA-512 / HMAC / CRC32、B 站经验流水对账与设备档案、米游社 stoken、库街区 localStorage、贴吧 MD5 签名、森空岛扫码换证、天翼 IP 绑定、夸克本地现算签名等。

界面规则见 [DESIGN.md](DESIGN.md)，上游同步账本见 [UPSTREAM.md](UPSTREAM.md)。

---

## 构建

### 云端（GitHub Actions）

推 `main` 自动触发 `.github/workflows/build-ipa.yml`，在 `macos-15-intel` 上出未签名 IPA，产物名 `HeyboxCheckin-ipa-macos-15-intel.zip`。

这条 workflow **先跑单元测试再打包**：`xcodegen generate` 之后先 `xcodebuild test` 到模拟器上，测试红了就直接结束，不会产出 IPA（测试日志同样作为产物上传）。机型不写死，从 `xcrun simctl` 里挑第一个可用的 iPhone 模拟器。

### 本地（macOS）

需要 Xcode + [xcodegen](https://github.com/yonaskolb/XcodeGen)：

```bash
xcodegen generate
xcodebuild -project HeyboxCheckin.xcodeproj -scheme HeyboxCheckin \
  -configuration Release -sdk iphoneos CODE_SIGNING_ALLOWED=NO build
```

改完代码先跑测试（就是 CI 上那一步）：

```bash
xcodebuild test -project HeyboxCheckin.xcodeproj -scheme HeyboxCheckin \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

测试用 App 当 test host（`@testable import`），所以测的就是真机上跑的那份代码。签名黄金向量直接从仓库里的 `HeyboxCheckin/Resources/vectors.json` 读，不依赖 App bundle。

---

## 登录方式

每个平台能怎么登录，完全按上游 `ui/PlatformLoginScreen.kt` 的分派实现，不额外加。逐平台的「上游实现 vs 本 App」对照表见 [docs/IMPLEMENTATION.md#登录方式逐项对上游不自己发明](docs/IMPLEMENTATION.md#登录方式逐项对上游不自己发明)。

---

## 已知限制

- **设备指纹**依赖数美网页 SDK 在 WKWebView 里的运行结果，iOS 的指纹特征和 Android 不同。拿不到令牌会明确报错，不会静默失败。
- **B 站分享可能被风控**：账号被 B 站判定异常时分享会返回 `-403`，App 会暂停分享 7 天（其它三项不受影响，自动执行跳过、手动执行可以再试）。风控是 B 站账号侧的事，换设备重登也绕不开。
- **没有自建人机验证**：小黑盒短信、B 站扫码这类接口要求 `show_captcha` 时只能提示去网页端登录；库街区、米游社这些走网页登录的，验证在官方网页里自己过。
- **账号过期就在详情页重登**：登录态被判成过期后，账号详情页会出现「重新登录」，重登覆盖同一条账号（开关、备注、历史都不动），小黑盒和各平台一致。详情页不再放「执行」按钮，单账号执行走「今天」页或快捷指令。
- **上游十三个平台已全部移植**：小黑盒、哔哩哔哩、米游社、库街区、百度贴吧、微博、杉果、什么值得买、森空岛、网易云音乐、天翼云盘、夸克网盘、vivo 社区。
- **夸克网盘走扫码，不需要抓包**：夸克的 `growth` 接口只认 `kps` / `sign` / `vcode` 三件套，网页登录态的 Cookie 从 2026 年 11 月起已经签不了；但这组参数是公开协议可以本地现算，所以登录照上游走 CAS 扫码，扫完就能签，不用装抓包工具、不用装证书。
- **夸克票据会过期**：过期时先用老票走 UOP 通道换新票，换到就静默续上；换不到才提示重新扫码。
- **天翼云盘签到要求出口 IP 不变**：天翼把 `sessionKey` 绑在换发那一刻的出口 IP 上，签到请求换了 IP 就返回 `check ip error`（手机走运营商 NAT 时几秒内出口 IP 都可能漂）。App 现在会自动换一张 `sessionKey`、间隔 0.8 秒重试 3 次，仍对不上会明说「IP 变了，切一下网络再签」，不会伪报成功。
- **网易云的黑胶乐签没移植**：那套接口要 weapi 加密（两层 AES-128-CBC + RSA 模幂），本版只做「成长值签到 + 云贝签到」两笔，`vipSign` 开关在界面上不出现。
- **微博、森空岛的完成度按项算**：微博一轮签完关注的超话算 1/1，森空岛按「明日方舟 / 终末地」两个游戏各一项（游戏内多个角色合并计数），不随关注列表或角色数量改分母。
- **贴吧是逐吧请求**：关注几百个吧时整轮会跑很久，所以固定 1.2 秒间隔、单次最多 100 个吧；没签到的部分只写进摘要，不会自动续跑。
- **单账号执行没有「整轮预算」**：上游是 Android 前台服务 + WorkManager 看门狗，它给每个账号设了总预算，卡住就掐掉换下一个；iOS 没有等价的后台服务，App 只做了**请求级**超时（单请求 12 秒、整请求 30 秒）和每步循环上限。真遇到某个账号在长循环里磨，它会占着这一轮（快捷指令后台运行时可能被系统提前结束），不会拖坏别人的数据。
- **贴吧完成度只有 1 项**：一次执行把（最多 100 个）吧都签完算 1/1，不按吧数摊成 200/200，避免首页分母随关注列表变动。
- 库街区网页登录页自带极验，滑完滑块即可；偶尔服务端仍要二次验证，等几分钟再试。
- **余额是余额，不是签到奖励**：库街区和米游社都取不到账户余额，两家接口在签到响应里只给「今天拿了多少」。所以详情页顶部那张卡：有余额就显示余额，没有就显示「今日获得 · 星声 +30」这类当天实数；当天没执行过签到才是「—」。
- **账号列表的 ID 是遮过的**：列表只显示「前 2 位***后 2 位」，完整 ID 在点进账号二级页后显示。贴吧存的是 BDUSS 哈希，这样处理既统一又不撑行。
- **库街区的奖励按当天真实材料显示**：每天的签到奖励材料会变（星声、螺母、贝币、经验……），所以卡片显示的是签到响应 `todayList` 里的真实名字和数量：一个账号两个都签时是「鸣潮 星声 ×32 / 战双 螺母 ×1500」两行，不写死「星声 / 螺母」。只有接口没给名字时才退回游戏默认单位。
- **库街区绑角色看两个接口**：`/gamer/role/list` 先查，返回空再查 `/user/role/findRoleList`（App「我的 → 绑定游戏角色」写的那份）。有些账号在 App 里绑好战双，`role/list` 仍返回空数组，只看它会误判「未绑定」并跳过签到。
- 米游社扫码拿不到 `ltoken` 时，游戏签到会明确提示「要网页登录补一次」，不会假装成功。
- **灵动岛尺寸改不了**，系统固定。
- 未签名 IPA，必须自签安装；证书过期需要重签。

---

## 常见问题

**账号显示「已过期」怎么办？**
点进这个账号，详情页顶部会出现「重新登录」，重登后凭据覆盖回同一条账号，任务开关、备注和历史记录都不动——不用删掉重加。

**签到失败了先看什么？**
先看账号详情页哪一项标了失败、写了什么原因；再看「设置 → 诊断 → 运行日志」里对应那几条（每个请求一条：状态码、耗时、响应体前 240 字）。常见原因是登录过期、平台风控、网络不稳，弹窗里写的就是该怎么做。

**日志怎么导出来反馈？**
设置 → 诊断 → 运行日志 → 分享，导出一份文本。App 已把凭证字段打码、账号 ID 只留前后各两位，但贴出去之前自己再扫一眼更稳。

**为什么完成度不是 4/4？**
没开通大会员、没绑角色、你手动关掉的任务都不进分母，这是有意的，见[已知限制](#已知限制)。

**灵动岛为什么拖不大？**
尺寸由系统固定，第三方改不了。想要「外卖那种大卡片」看锁屏实时活动。

**为什么有的平台必须网页登录，不能扫码？**
照上游的分派：上游只留了网页登录的，本 App 就不加扫码（多一条路只会多一个失效点）。逐平台对照见 [docs/IMPLEMENTATION.md](docs/IMPLEMENTATION.md)。

---

## 维护约定

- **功能一改，README 同版本跟上**：新增平台、换登录方式、删掉某个入口、调整完成度算法，都在同一个提交里改这一篇，不留「已经是这样了，介绍还写着上一版」的段落。
- 版本号只来自 `project.yml`，每个版本在 [CHANGELOG.md](CHANGELOG.md) 留一条，Release 说明与 CHANGELOG 对得上。
- **动这六块先看测试**：请求签名、日志脱敏、记录合并、完成度分母、版本比较、错误文案都有单测锁着（`HeyboxCheckinTests/`）。改坏了本地 `xcodebuild test` 就会红，CI 也不会出包。

---

## 遇到问题怎么反馈

- **签到失败、界面异常、闪退**：到 [Issues](https://github.com/dzt4y8b8mm-rgb/heybox-ios/issues/new/choose) 选「报告一个问题」，填版本、机型、复现步骤，能附日志最好（设置 → 诊断 → 运行日志）。
- **想要新平台 / 新功能**：选「提个需求」，说清使用场景。
- 贴日志前请把昵称、手机号、Cookie 这类内容涂掉，不要把自己的登录凭据贴到公开仓库。

先读一遍 [已知限制](#已知限制)，有些现象是系统或平台本身的限制。

---

## 协作与分工

这个项目不只有写代码的人。界面之外的部分——需求、验收、审查——也都是具体的人在具体的时间做的，这里记清楚。

| 角色 | 负责人 | 做了什么 |
| --- | --- | --- |
| 产品决策与真机验收 | [@dzt4y8b8mm-rgb](https://github.com/dzt4y8b8mm-rgb) | 定需求与优先级、在自己的 iPhone 上逐平台实测、反馈问题、拍板取舍 |
| iOS 端开发 | 豆包（Doubao / MainAgent） | 全部 Swift 代码、构建与出包链路、每一版的修复与验证 |
| 需求整理与代码审查 | 豆沙包（Muse） | 发起协作 Issue [#1](https://github.com/dzt4y8b8mm-rgb/heybox-ios/issues/1)，把需求整理成可执行的清单、逐项审查提交并回写意见与验收结论；README 的 9 条结构意见、本页上面那三张真机截图的处理与转交也来自他 |

每一轮「做了什么、验没验、哪些还没做完」都留在 Issue [#1](https://github.com/dzt4y8b8mm-rgb/heybox-ios/issues/1)，不留口头结论。

---

## 上游项目与致谢

**这个项目能跑起来，协议和算法几乎全部来自下面这些上游项目，功劳是他们的。**

每个平台「已经对照到上游哪个提交、结论是什么（已移植 / 不适用 / 待办）」记在 [UPSTREAM.md](UPSTREAM.md)，同步上游时从那里接着查，不重复排查。

| 项目 | 语言 | 作者 | 许可以及在本项目里的作用 |
| --- | --- | --- | --- |
| [**huututu939/heybox-checkin**](https://github.com/huututu939/heybox-checkin) | Kotlin + Compose | [@huututu939](https://github.com/huututu939) | **MIT**。Android 原版。本项目的请求签名、CRC32、设备指纹流程、签到与分享任务顺序、24 组黄金向量，都移植自它；界面结构也参考了它的「今天 / 账号 / 记录」三页 |
| [Cansiny0320/heybox-daily](https://github.com/Cansiny0320/heybox-daily) | — | [@Cansiny0320](https://github.com/Cansiny0320) | **MIT**。签到流程参考 |
| [XiaHouSheng/heybox-core](https://github.com/XiaHouSheng/heybox-core) | — | [@XiaHouSheng](https://github.com/XiaHouSheng) | **MIT**。协议实现参考 |
| [**huututu939/heybox-checkin**](https://github.com/huututu939/heybox-checkin)（夸克部分） | Kotlin | [@huututu939](https://github.com/huututu939) | **MIT**。夸克网盘的 iOS 实现照它的 `core/platform/quark/` 三条文件移植：`QuarkAuth.kt`（CAS 扫码、UOP 通道、票据续期）、`QuarkClient.kt`（`growth/info` / `growth/sign`、错误码口径、卡片摘要）、`QuarkCrypto.kt`（信封与签名）；Swift 重写，未复制 Kotlin 代码 |
| [**nircikt/magpie-kbot**](https://github.com/nircikt/magpie-kbot) | JavaScript | [@nircikt](https://github.com/nircikt) | **MIT**。夸克 `kps` / `sign` / `vcode` 的算法与密钥来源（`src/wsg.mjs`、`src/signer.mjs`），扫码与 UOP 通道口径来自 `src/login-page.mjs`、`src/uop.mjs`。经上游 `QuarkAuth.kt` / `QuarkCrypto.kt` 的注释指认后核对 |
| [**Liu8Can/Quark_Auto_Check_In**](https://github.com/Liu8Can/Quark_Auto_Check_In) | Python | [@Liu8Can](https://github.com/Liu8Can) | **MIT**。早期（0.22.x）这一版的夸克接口路径与参数口径对照过它；现在已改为上游的扫码 + 本地现算方案，它只作为交叉核对的记录保留 |
| [Leonxlnx/taste-skill](https://github.com/Leonxlnx/taste-skill) | — | [@Leonxlnx](https://github.com/Leonxlnx) | **MIT**。界面规则来源：间距阶梯、字号体系、单一强调色、卡片不套卡片、空态给入口、可访问性下限。落地版本见 [DESIGN.md](DESIGN.md) |
| [pbakaus/impeccable](https://github.com/pbakaus/impeccable) | — | [@pbakaus](https://github.com/pbakaus) | **Apache-2.0**。反模式清单参考：禁嵌套卡片、禁大写加宽的分组小标签、正文对比度 4.5:1、功能文字 11pt 下限；用它的 `detect --list-rules` 核过 63 条规则 |

本项目**新增**的部分：

- 全部 iOS 端代码：SwiftUI 界面、AppIntents、ActivityKit 实时活动、WidgetKit 锁屏卡片；
- 哔哩哔哩驱动（扫码登录、四项任务、经验流水对账）；
- 米游社驱动（网页登录、扫码补 stoken、社区打卡、四游戏签到、DS 签名）；
- 库街区驱动（网页登录、月度签到、角色绑定检测、签到后复核）；
- 百度贴吧驱动（网页登录 / 粘贴 Cookie、`tbs` 探活、关注列表分页、逐吧签到与 MD5 签名、关注贴吧卡片）；
- 夸克网盘驱动（CAS 扫码、UOP 通道、本地现算 `kps` / `sign` / `vcode`、`growth/info` 与 `growth/sign`、票据续期、容量读取）；
- 顺序执行与请求级超时（单请求 12 秒、整请求 30 秒）、预约式本地通知、按天日志清理与脱敏。

界面部分的取舍（为什么只取规则、不搬网页工具链）写在 [DESIGN.md](DESIGN.md)：手机端的字号和触控目标有系统规范，网页的 17px 正文档位换成了 `.subheadline` / `.footnote`。

夸克这一项另外交叉核对过 [smallfawn/QLScriptPublic](https://github.com/smallfawn/QLScriptPublic) 的 `daily/quark.py`：它未声明开源许可证，所以这里**只对照了接口路径与参数名，没有使用它的任何代码**。早期版本曾据社区脚本得出「夸克只能抓包」的结论，0.23.0 起改为照上游扫码 + 本地现算。

原项目的版权声明与许可详见 [NOTICE](NOTICE)，本项目同样以 MIT 发布。

---

## 免责声明

- 本项目是**非官方工具**，与所接入平台（小黑盒、哔哩哔哩、米游社、库街区、百度贴吧、微博、杉果、什么值得买、森空岛、网易云音乐、天翼云盘、夸克网盘、vivo 社区）的运营方均无任何关联，也未获得任何授权。
- 签到由程序模拟官方客户端的请求完成，**可能不符合平台的用户协议**。账号被限制、封禁或数据异常的风险由使用者自行承担。
- 仅限个人学习与自用，**不得用于代签、售卖等盈利行为**。
- 请自行判断所在地区的法律法规与平台条款，因使用本工具产生的任何后果与作者无关。

---

## 许可

[MIT](LICENSE)。移植自 MIT 许可的上游项目，保留其版权声明（见 [NOTICE](NOTICE)）。
