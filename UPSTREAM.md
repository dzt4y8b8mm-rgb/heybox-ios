# 上游同步账本

这个文件记录**每个平台已经对照到上游哪个提交、结论是什么**。目的很简单：下一次同步上游时能从这里接着查，不用把 200 条提交重新过一遍，也不会重复排查同一个洞。

上游仓库：[`huututu939/heybox-checkin`](https://github.com/huututu939/heybox-checkin)（MIT，Android 原版）。

## 怎么用

1. 拉上游提交：`GET /repos/huututu939/heybox-checkin/commits?per_page=100&page=1|2`。
2. 只筛与「平台逻辑」有关的提交（`feat(...)` / `fix(...)` / 提到具体平台名的），跳过纯文档、发版说明、构建配置。
3. 逐个拉 patch，对照 iOS 侧的实现判断。
4. 结论只有三种，**必须写清是哪一种**：
   - **已移植**：iOS 侧已有等价实现（写清在哪个文件）。
   - **不适用**：iOS 没有对应机制或没有这个功能（写清为什么）。
   - **待办**：确实缺，进下面的「待办」清单。
5. 「已核对到」写 `sha 前 7 位 + 提交日期`，不写「最新」这种会过期的说法。
6. 一轮核对完，在文末「变更记录」加一行。

## 当前基线

| 项 | 值 |
| --- | --- |
| 上游仓库 | `huututu939/heybox-checkin`（MIT） |
| 本轮核对到的上游提交 | `4f5cfa9`（2026-12-29，OPPO商城接入 `81e1e548` 之后一笔自动备份修复） |
| 核对范围 | 最近 200 条提交（第 1–2 页）+`5d90c2136b` 三个新平台源码 + `81e1e548` OPPO商城源码 + `4f5cfa9` 自动备份修复 |
| 核对日期 | 2026-12-29（对应本仓库 0.27.0 的 OPPO商城接入） |

> 说明：更早的提交（七平台首发 `f75098f` 之前的小黑盒单平台历史）没有逐条回看，因为那一阶段的实现已经通过 24 组黄金向量与真机验证锁住；需要时按 `f75098f` 往前翻即可。

## 逐平台

| 平台 | 上游关键位置 | 已核对到 | 结论 |
| --- | --- | --- | --- |
| 小黑盒 | `core/` + `data/`（请求签名、登录、任务） | `09265ec`（2026-12-24）发码必须看 `status` | **已移植** 0.24.2：`LoginFlow.sendCode` 现在解包，`show_captcha` 不再假报「已发送」 |
| 小黑盒 | 同上 | `bd10ac6`（2026-12-03）客户端版本 1.3.402 / build 1155、shader 走服务端下发 | **已移植**：`Sign.swift` 版本常量、`LoginFlow` 登录后读 `/account/getui/fix` |
| 小黑盒 | 同上 | `9d0b0ea`（2026-12-18）减少重复请求（收尾不重拉任务列表、推荐列表共用、限流收手） | **已移植**：`Checkin.swift` 收尾只查签到状态、`GameCache` 共用列表、撞「频繁」即收手 |
| 小黑盒 | `device/OfficialDeviceIdentity.kt` | `2cf8f89`（2026-12-04）复用官方 App 的 deviceId / 数美令牌 | **不适用**：官方 App 通过 Android `ContentProvider` 暴露这两列，iOS 沙盒不能跨 App 读；本 App 走数美网页 SDK 自取令牌（`DeviceToken.swift`） |
| 哔哩哔哩 | `core/platform/bilibili/` | `46a9f7c`（2026-12-25）分享被风控暂停 7 天 + 上报设备档案 + `71000` 视为已分享 | **已移植** 0.24.2：`BilibiliGaia.swift`、`BiliShareGuard.swift`、`BilibiliDriver.shareVideo` 三态判定 |
| 哔哩哔哩 | 同上 | `08cee7a`（2026-12-17）删掉硬币任务 | **不适用**：iOS 任务槽只有观看 / 漫画 / 大会员 / 分享，没有 coin |
| 哔哩哔哩 | 同上 | `ce3af09`（2026-12-15）经验「未入账」不再当没做 | **不适用**：iOS 没有这个字段，对账用的是经验流水 `reason` |
| 哔哩哔哩 | 同上 | `b6bc581`（12-17）、`f8afbef`（12-16）ticket 被拒 / 设备指纹不全 | **已对齐**：`finger/spi` 取 `buvid3/4` + `buvid_fp` + `bili_ticket`（HMAC 签名） |
| 百度贴吧 | `core/platform/tieba/` | 无独立修复提交；基线 `f75098f`（2026-12-10） | **已移植**，本轮无新差异 |
| 库街区 | `core/platform/kuro/` | 无独立修复提交；基线 `f75098f`（2026-12-10） | **已移植**，本轮无新差异 |
| 米游社 | `core/platform/mihoyo/` | `eeb1c49`（2026-12-26）新增星布谷地、游戏清单改枚举驱动 | **已移植** 0.24.0（`hyg`，`act_id=e202611241658231`，6 个槽） |
| 森空岛 | `core/platform/skland/` | `7aef01c`（2026-12-17）oauth 保存不住 | **已对齐**：扫码登录即存 `oauth_token` |
| 森空岛 | 同上 | `338ce5e`（2026-12-13）换证时网络失败不算掉登录 | **已移植** 0.24.3：`CredResult{ok, rejected, unreachable}`，只有 4xx 算过期 |
| 微博 | `core/platform/weibo/` | `a90bf6b`（2026-12-14）新增平台 | **已移植** |
| 杉果 | `core/platform/sonkwo/` | `4face90`（2026-12-11）新增平台 | **已移植** |
| 杉果 | 同上 | `283b0eb`（2026-12-13）按 Web 客户端方式刷新令牌（一次性轮换） | **已移植** 0.24.1：轮换出的新 `refresh_token` 立刻写回 |
| 杉果 | 同上 | `338ce5e`（2026-12-13）网络失败 ≠ 掉登录 | **已对齐**：`RefreshResult{ok, rejected, unreachable}` |
| 什么值得买 | `core/platform/smzdm/` | `e6a4220`（2026-12-23）新增平台 + release audit 修复 | **已移植**；同提交 audit 已逐条核对（结论见下一行 `e6a4220`） |
| 网易云音乐 | `core/platform/netease/` | `68c0c0f`（12-18）、`39529e0`（12-19）、`93d07ea`（12-22） | **已移植** 0.26.0：黑胶乐签（`vipSign`，`NeteaseWeApi.swift` + `NeteaseDriver.signVipDaily`，槽 `vip` 默认关，照上游 `WeApi.kt` 1:1 搬）。**0.26.1 本地产品口径**：只给黑胶 VIP 做——上游是非会员也能签乐签、只是领不了成长值，本 App 资格检测（`data.userLevel` 同一判据）判非黑胶 → `vip` 槽不适用、`runDaily` 记 skip |
| 天翼云盘 | `core/platform/cloud189/` | `5eba7b1`（2026-12-21）新增平台 | **已移植**；0.24.1 补了探测写回 |
| 夸克网盘 | `core/platform/quark/` | `e89d890`（2026-12-24）扫码登录 + 本地现算 `kps/sign/vcode` | **已移植** 0.23.0（`QuarkCrypto.swift` + `QuarkDriver.swift`） |
| vivo 社区 | `core/platform/vivo/` | `d817c86`（2026-12-26）新增平台 | **已移植** 0.24.0 |
| 再漫画 | `core/platform/zaimanhua/ZaimanhuaClient.kt` | `0b54f6d`（2026-12-27）新增平台；`1045d7f`（2026-12-27）登录页改手机版 | **已移植**：`ZaimanhuaDriver.swift`。登录停 `m.zaimanhua.com/pages/user/user-login`（不用缩放、不用桌面 UA）；凭据认 `lginfo` / `addinfo` / `token` 三种 Cookie，都是同一枚 Bearer JWT；签到 `task/sign_in`（App 域 form `_v=15`，404/405 转 Web 域）、任务列表 `task/list`、id=8 且 `status==2` 才 `task/get_reward`；任务列表读不到不算签到失败，摘要写「积分领取待重试」；errno 99 / 401 / 403 / 失效文案判过期，断网与 5xx 不判失效。**未真机验证**（上游自己也标注未验证） |

## 跨平台机制

| 上游提交 | 内容 | 结论 |
| --- | --- | --- |
| `4f5cfa9`（2026-12-29） | 自动备份写不进公共目录（Android MediaStore 归属标记问题：`HistoryBackup.kt`、`BackupMediaStoreTest.kt`） | **不适用**：iOS 侧没有「自动备份历史到公共目录」这个功能（全仓搜 backup / 备份无对应实现），是安卓专属问题，不移植（2026-12-29 豆沙包在 Issue 里要求确认并记账，已确认） |
| `8c4a911`（2026-12-24） | 探测/自检换出来的新凭据一律写回（`SessionHealth.rememberRefreshed`） | **已移植** 0.24.1：四个平台（杉果 / 天翼 / 森空岛 / 夸克）的 `probeOutcome` + 三处调用点写回 |
| `338ce5e`（2026-12-13） | 可靠性 / 隐私 / UI 清扫：网络失败不标掉登录、日志脱敏、备份、看门狗、更新 | **平台部分已移植**（森空岛、杉果三态）；备份、看门狗、应用内更新、图表等 Android 专有部分**不适用** |
| `401b086`（2026-12-12） | 卡住的签到不再阻塞其它账号（`RunBudget` / `Watchdog` / `RunLock`） | **不适用**：那是 Android 前台服务 + WorkManager 机制；iOS 只有请求级超时（单请求 12s / 整请求 30s），单账号没有整轮预算，已写进 README 已知限制 |
| `9d0b0ea`（2026-12-18） | 请求去重；限流不算「连续漏签」 | **已移植**（请求部分见小黑盒行）；iOS 首页展示的是「连续完成天数」，没有漏签计数，该项不适用 |
| `f9caed7`（2026-12-24） | 保活指引、基线性能档、**平台契约测试** | **部分移植**：测试 target 已有（0.24.3）；再漫画这批照着上游 `ZaimanhuaContractTest.kt` 的 token / 信封 / 任务列表解析用例落了 16 条，其余平台仍未补 |
| `5f4931b`（2026-12-15） | 每个平台的奖励明细与趋势图 | **部分移植**：奖励明细有；趋势图没有，iOS 用账号页「最近七天」格子代替 |
| `e6a4220`（2026-12-23） | SMZDM 平台 + release audit findings | **已核对，4 项里 2 项已跟上、2 项不适用**：① 日志脱敏键表补 `sess`/`smzdm_id`/`user_smzdm_id`、账号 ID 类字段 → 已跟上（0.24.4 换成「精确键表 + 片段匹配」，见下）；② `PlatformHttp` 允许 Cookie 保留空值（SMZDM 的 `device_type`）→ 已跟上（`SmzdmDriver` 手动拼 `device_type=`）；③ WebView 多域取凭据、**主域优先**（登录域上的同名临时 Cookie 会让接口判未登录）→ **0.24.4 跟上**（`WebLoginSheet.readCookies` 按 `domains` 顺序取、靠前优先）；④ proguard keep 规则 → Android 专有，不适用 |

| 百度网盘 | `core/platform/baidupan/BaiduPanClient.kt` | `5d90c2136b`（2026-12-28）接入平台，652 行 | **已移植** 0.25.0：三通道（成长值 / 答题 / 积分）、业务码 421001 / 421003 / 9502、UA 与 Referer 口径、getinfo 昵称、20 条契约用例；上游自述未真机验证。**0.26.1 修资格判据**：非超会 `signinlist` 也回 0（上游「非会员成长值签到无权限跳过」夹具 `growth_status_unsigned`），改用会员身份接口（`gettemplatevariable` 的 `is_svip` / `is_evip`、`membership/user?method=query` 的 `vip_type` —— 上游 `member_info.json` 的 `vip_type: 2`）判超会；答题按 `dailyQuestion` 自己的回应判 |
| 起点读书 | `core/platform/qidian/QidianClient.kt` + `QidianCredentials.kt` | `5d90c2136b`（2026-12-28）接入平台，549 行 | **已移植** 0.25.0：`QDInfo` / `SDKSign` 双 3DES 重签、`normParams` 归一化、UA 拼装、`checkin/detail` + `checkin` 两段、风险回执口径、粘贴三种形态解析、25 条契约用例；余额按排期不展示 |
| WorkBuddy | `core/platform/workbuddy/WorkBuddyClient.kt` | `5d90c2136b`（2026-12-28）接入平台，988 行 | **已移植（只做签到）** 0.25.0：插件授权三步（state / token / account）、令牌临期续期、`billing/meter` 状态与领取五档回执、设备指纹派生、余额两条路径、单测；`WorkBuddyGrowthClient.kt`（成长中心六个动态槽）**未移植**，见待办 |
| OPPO商城 | `core/platform/oppo/OppoClient.kt` | `81e1e548`（2026-12-29）接入平台 | **已移植** 0.27.0：`OppoDriver.swift` + `OppoContractTests.swift`。网页登录（欢太账号，桌面 UA + 1200px 桌面视口）、`isLogin` 三态探测、`advert/300003` 找「积分商城」→ 活动页 `window.__DSL__` 的 SignIn 组件 activityId、`cumulativeSignIn/signIn` 签到（「今日已签到」不算新签到）+ `getSignInDetail` / `drawCumulativeAward` 领累计奖、`infoDetail` 积分余额、渠道 Cookie 补 `source_type=504` / `s_channel=h5_m`。无签名无设备指纹，无会员 / 绑定门槛，不接资格检测；上游自述未用真实账号验证，本 App **未真机验证**；上游无新增外部参考项目 |
## 待办

| # | 事项 | 依据 | 影响 | 建议时机 |
| --- | --- | --- | --- | --- |
| 2 | 上游平台契约测试移植成 iOS 单测 | `f9caed7` | 无测试兜底，改 A 坏 B 靠人眼 | 已有再漫画 16 条、百度网盘 22 条；其余平台待补 |
| 4 | 单账号整轮预算（卡住就掐） | `401b086` | 一个账号磨很久会占住整轮 | 需要自己设计（iOS 无等价机制），先记着 |
| 5 | WorkBuddy 成长中心（六个动态槽） | `WorkBuddyGrowthClient.kt`（853 行） | 少一部分任务，签到本身不受影响 | 用户提出再做（排期已定：不进首批） |

## 变更记录

| 日期 | 改动 |
| --- | --- |
| 2026-12-29 | 上游 `81e1e548` 接入 OPPO商城；本仓库 0.27.0 移植（`OppoDriver` + 通用 `WebLoginSheet` 的凭据判定 / 桌面视口能力）。另核对 `4f5cfa9`（自动备份写不进公共目录）：iOS 无自动备份功能，不适用、不移植。基线推进到 `4f5cfa9`。 |
| 2026-12-29 | 0.26.1：资格检测补网易云（黑胶 VIP）；百度网盘资格判据从「signinlist ok」改为会员身份接口（上游夹具 `growth_status_unsigned` 证明非超会也回 0）；资格卡只在没资格时显示。非上游变更。 |
| 2026-12-28 | 0.26.0 补网易云「黑胶乐签」（`vipSign`）：`WeApi.kt` → `NeteaseWeApi.swift`（两层 AES-128-CBC + RSA 纯模幂）、`signVipDaily` 四步 + 一键领成长值；待办 #1 结清。 |
| 2026-12-28 | 上游 `5d90c2136b` 接入三个新平台；本仓库 0.25.0 全量移植：百度网盘（`BaiduPanDriver`）、起点读书（`QidianDriver`）、WorkBuddy（`WorkBuddyDriver`，只做签到）。基线推进到 `5d90c2136b`。 |
| 2026-12-27 | 上游 2.11.0（`118caf2`）：移植再漫画（`0b54f6d` + `1045d7f`），基线推进到 `118caf2`。 |
| 2026-12-27 | 逐条核对 `e6a4220` 的 release audit（脱敏键表 / 空值 Cookie / 多域凭据主域优先）；`WebLoginSheet` 多域读取改为主域优先，脱敏规则改为「精确键表 + 片段匹配」 |
| 2026-12-27 | 建账。把 0.24.2 逐平台审计的结论全量落进来，核对到上游 `b120f9d`（200 条提交）。 |
