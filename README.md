# 盒签 · HeyboxCheckin iOS

[![build-ipa](https://github.com/dzt4y8b8mm-rgb/heybox-ios/actions/workflows/build-ipa.yml/badge.svg)](https://github.com/dzt4y8b8mm-rgb/heybox-ios/actions/workflows/build-ipa.yml)

小黑盒、哔哩哔哩、米游社、库街区、百度贴吧、微博、杉果、什么值得买、森空岛、网易云音乐、天翼云盘、夸克网盘、vivo 社区的每日签到，做成一个原生 iOS App。

纯本地运行：没有服务器、没有云端账号、没有埋点。登录凭据只存在你自己的钥匙串里。

> ### 🤖 豆包 AI 生成
> **本项目的代码由豆包（Doubao）AI 生成**，由 [dzt4y8b8mm-rgb](https://github.com/dzt4y8b8mm-rgb) 提需求、逐版验证（真机安装、签到实测）并发布。
> 生成过程中的人工介入：需求描述、真机反馈、崩溃与超时定位。算法与协议不是原创，见[上游项目与致谢](#上游项目与致谢)。

> **本项目是 [huututu939/heybox-checkin](https://github.com/huututu939/heybox-checkin)（Android 原版）的 iOS 移植**，协议、签名算法、签到流程均移植自上游，详见[上游项目与致谢](#上游项目与致谢)。

---

## 目录

- [功能](#功能)
- [安装](#安装)
- [实现方法](#实现方法)
- [构建](#构建)
- [登录方式](#登录方式逐项对上游不自己发明)
- [已知限制](#已知限制)
- [维护约定](#维护约定)
- [遇到问题怎么反馈](#遇到问题怎么反馈)
- [更新日志](CHANGELOG.md)
- [上游项目与致谢](#上游项目与致谢)
- [上游同步账本](UPSTREAM.md)
- [免责声明](#免责声明)
- [许可](#许可)

---

## 功能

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

### 整体结构

SwiftUI 单 App + 一个 Widget 扩展，没有第三方依赖，工程用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 的 `project.yml` 描述。

| 文件 | 作用 |
| --- | --- |
| `Sign.swift` | 小黑盒请求签名（native / web 两套） |
| `HeyboxCrypto.swift` | 登录用 RSA（PKCS#1）加密手机号 |
| `HeyboxClient.swift` | 请求构造、统一响应解包、错误映射 |
| `DeviceToken.swift` | WKWebView 跑数美设备指纹 SDK，取 `x_xhh_tokenid` |
| `Checkin.swift` | 签到状态查询、签到提交、分享任务 |
| `BilibiliDriver.swift` | B 站扫码 / 网页登录、任务执行、结果对账 |
| `BilibiliGaia.swift` | B 站设备档案上报（`ExClimbWuzhi`）的 payload，分享前补档案用 |
| `BiliShareGuard.swift` | B 站分享风控的本地记账（暂停 7 天）与「手动 / 自动」执行标记 |
| `KuroDriver.swift` | 库街区：月度签到（鸣潮 / 战双）、角色绑定检测、登录态探测 |
| `KuroWebLogin.swift` | 库街区网页登录：桌面 UA + 读 `localStorage.auth_token`，脚本与上游一致 |
| `TiebaDriver.swift` | 百度贴吧：`tbs` 探活、关注列表分页、逐吧签到（MD5 签名）、关注贴吧卡片 |
| `WeiboDriver.swift` | 微博：超话关注列表分页、逐超话签到、`X-Xsrf-Token` 头 |
| `SonkwoDriver.swift` | 杉果：`Bearer` 令牌、到期前主动刷新、`clockIn` 打卡 |
| `SmzdmDriver.swift` | 什么值得买：App 表单 MD5 签名、`DES-ECB` 生成 `sk`、服务器时间对齐 |
| `SklandDriver.swift` | 森空岛：扫码换 OAuth token → cred、`HMAC-SHA256 + MD5` 签名头、两个游戏按角色签到、角色绑定检测 |
| `NeteaseDriver.swift` | 网易云音乐：成长值签到、云贝签到、`MUSIC_U` 轮换回写 |
| `Cloud189Driver.swift` | 天翼云盘：官方扫码换 token、`sessionKey` 轮换、`userSign` 签到与容量 |
| `QuarkDriver.swift` | 夸克网盘：CAS 扫码换票据、UOP 通道查账号与续票、`growth/info` / `growth/sign` 签到领空间、容量读取 |
| `QuarkCrypto.swift` | 夸克网盘的凭据信封：AES-128-CBC + `0x3714` 头、UOP 通道签名、本地现算 `kps` / `sign` / `vcode` |
| `VivoDriver.swift` | vivo 社区：`auth/auth` 登录态三态、`signIn/querySignInfo` 签到、积分与连签天数解析 |
| `AddAccountFlow.swift` | 添加账号两级流程：平台 → 登录方式 → 独立登录页（短信 / 扫码 / 网页） |
| `MiHoYoDriver.swift` | 米游社扫码 / stoken 换 ltoken / 社区打卡 / 四游戏签到 / 角色绑定检测 / DS 签名 |
| `WebLoginSheet.swift` | 通用网页登录：WKWebView + 每秒读 cookie，凑齐凭据自动回写；另带「粘贴 Cookie」兜底 |
| `PlatformKit.swift` | 平台抽象、账号存储、HTTP 层（超时 / 日志 / 脱敏） |
| `Pacing.swift` | 等待节奏：快捷指令走快档，App 内走原速 |
| `QuickCheckin.swift` | 快捷指令入口：并发 + 单账号 20 秒兜底 |
| `UpdateChecker.swift` | 查 GitHub Releases，比对版本号，取出 `.ipa` 直链 |
| `DownloadCenter.swift` / `DownloadsView.swift` | 应用内下载 IPA 到 `Documents/Downloads`，进度、删除、调系统分享面板 |
| `ReminderScheduler.swift` | 未来 30 天本地通知的预约与撤销 |
| `MissedActivityController.swift` | 实时活动的 start / update / end |
| `HeyboxWidget/` | 锁屏卡片与灵动岛界面 |
| `LogStore.swift` | 运行日志、脱敏、按天清理 |
| `HeyboxCheckinTests/` | 单元测试：签名黄金向量、日志脱敏、记录合并、完成度分母、版本比较、错误文案 |

### 1. 小黑盒的请求签名

官方客户端的签名不是标准算法，直接抄不了系统库：

- **自定义 SHA-512**：常量表被替换过，不能用 `CommonCrypto` / `CryptoKit`。
- **自定义 HMAC**：ipad `0x52` / opad `0x6c`。
- **eE2 / eE3 字节变换**：混淆摘要。
- **双多项式反射 CRC32**：`0x88a4b5a0` / `0xad350290`。
- **`_rnd` 算在摘要十六进制字符串的 ASCII 字节上**，不是算在摘要本身——这一条最容易写错。

验证方式：仓库里带上游的 24 组黄金向量（`HeyboxCheckin/Resources/vectors.json`），App 内「设置 → 诊断 → 算法自检」会逐条跑，`24/24` 才说明实现和官方一致。

### 2. 哔哩哔哩：扫码 + 对账

- 扫码走 `passport.bilibili.com/x/passport-login/web/qrcode/*`，`buvid` 从 `/x/frontend/finger/spi` 拿，ticket 用 `XgwSnGZ1p` 解。
- 任务完成判定不只看「上报成功」，还要**回读经验流水**（`x/member/web/exp/log`），`reason` 里出现「观看」「分享」才算真到账。
- 早期版本只在执行**前**读一次进度，B 站经验是异步入账的，刚做完的项会被记成「已执行但未完成」，表现为「按一次只完成一个任务」。现在 `runDaily` 末尾会按轮询计划**回读对账**，把结果覆盖成已完成。
- **分享前先补设备档案**：扫码登录拿到的 `buvid3` 在服务端没有档案，分享会直接 `-403`。现在按上游做法向 `x/internal/gaia-gateway/ExClimbWuzhi` 上报一次设备档案（payload 字段照上游 `BilibiliGaia.kt`），只带 `buvid3` / `buvid4` / `buvid_fp` / `b_nut` / `_uuid` 五个指纹 Cookie，成功后按 `buvid3` 记账，重登或换指纹才重报。
- **分享被风控就不再硬撞**：`-403` **不等于**「今天已分享」。HTTP 403/412、`code -403/-412`、「账号异常」都先判 blocked，再用经验流水复核：确实没分享就暂停 7 天（自动执行跳过分享，用户手动执行仍可试一次）；`71000`（重复分享）才算已分享。

### 3. 米游社：登录只有网页通行证，扫码只补 stoken

登录入口按上游只留网页通行证；扫码是「补 stoken」这个例外才出现的入口。两套凭据谁都替不了谁：

- **扫码（米游社 App）**：走 `passport-api.mihoyo.com` 的 `createQRLogin` / `queryQRLoginStatus`。App 扫码经常只回 `stoken`（`token_type=1`），这已经够跑**社区打卡**（`bbs-api.miyoushe.com/apihub/app/api/signIn`，DS 签名）。拿到 stoken 后再调 `getLTokenBySToken` 尝试换 `ltoken`，换到就顺带能签游戏。
- **网页登录（`user.mihoyo.com`）**：直接给 `ltoken_v2` / `cookie_token_v2`，**游戏签到必需**。滑块和短信验证都在官方页面里过，App 只在旁边每秒读一次 `WKWebsiteDataStore` 的 cookie，凑齐就写进 Keychain。

游戏签到三步：`getUserGameRolesByCookie` 取角色 → `event/luna/{path}/info` 看 `is_sign` → `event/luna/{path}/sign` 提交。

- **角色绑定检测**：账号页的「角色绑定」卡片会把原神 / 崩铁 / 绝区零 / 崩坏3 分开列出来，写清绑了哪个号（昵称·区服），和签到用同一个 `getUserGameRolesByCookie`，显示未绑定就一定会跳过。没补 stoken 的账号单独提示去补，不误报成「未绑定」。绝区零的 `act_id` / `region` / `uid` 要放 JSON body，其余三个放 query。请求带 `DS` 签名（`md5(salt=..&t=..&r=..&b=..&q=..)`）。

### 4. 库街区：网页登录 + 月度签到

- **登录**：只做网页登录（上游的主通道）。桌面 UA 打开 `www.kurobbs.com/mc/home/9`（手机 UA 会跳下载页），页内极验由用户自己滑；App 注入与上游一致的脚本，从 `localStorage` 读 `auth_token` / `auth` / `dc` / `distinct_id`，只允许停在 `kurobbs.com`、`kurogame.com`、`kurogame.net`。
- **签到**：`gamer/role/list` 取角色 → `encourage/signIn/initSignInV2` 看今天签没签 → `encourage/signIn/v2` 按 `reqMonth`（取活动开始月份 `MM`）提交。码 `220` / `230` 是登录过期，`1511` 是今日已签，`1505` 是活动结束。
- **签完复核**：提交成功后再查一次 `initSignInV2`，`isSigIn` 没变成 `true` 就判失败并弹窗——服务端返回 200 不代表真入账，这条是踩过坑才加的。
- **角色绑定检测**：账号页有「角色绑定」卡片，逐个游戏查 `role/list`，直接写清「已绑定 xxx·服务器」或「未绑定，签到会跳过」。跳过的那项不进分母。
- **手机号登录已移除**：H5 发码接口常被人机验证拦，留着只会给一条走不通的路。底层接口代码保留，界面不再提供入口。

### 5. 百度贴吧：网页登录 + 逐吧签到

- **登录**：网页登录取 `BDUSS`（`tieba.baidu.com`，会话不落盘），或直接用「粘贴 Cookie」贴 `BDUSS=...; STOKEN=...`。`BDUSS` 等价于密码，**账号 id 用它的 SHA-256 前 16 位**，列表里不出现明文。
- **探活**：`c.tieba.baidu.com/dc/common/tbs`，`is_login` 为真才算登录，顺带拿到签到必需的 `tbs`。之所以不用 `mo/q/newmoindex`：那个接口对会话键要求更多，网页里明明登上了也会判未登录。
- **关注列表**：`c/f/forum/like` 分页拉，每页 200 个，靠 `has_more` 决定继续翻；`non-gconforum` 与 `gconforum` 两组都要读（只读一组会漏掉绝大多数吧），`is_forbidden=1` 的吧直接不签。
- **签到**：`c/c/forum/sign` 逐吧提交，参数按 key 升序拼成 `k=v` 串、末尾加 `tiebaclient!!!` 做 MD5 大写。`error_code` 只有三种要认：`0` 成功、`160002` 今日已签、`340006` 吧被屏蔽。
- **节奏与上限**：两个吧之间固定停 1.2 秒（和上游一致，连着打会被限流）；单次最多签关注列表里的前 100 个吧，剩下的写进摘要提醒。部分吧失败不算整次失败，签上了就算今天完成。
- **关注贴吧卡片**：账号页把关注列表摆出来（第一个吧 + 总数），签到时用的就是这份列表，口径一致。

### 6. 微博：网页登录 + 逐超话签到

- **登录**：网页登录取 `SUB`（等价于密码，账号 id 用它的 SHA-256 前 16 位，列表里不出现明文）。会话校验走 `ajax/setting/getPrivacy`，`ok == -100` 才判过期；昵称必须真读到（`ajax/profile/info`）才算登录态可用。
- **超话列表**：`/ajax/profile/topicContent?tabid=231093_-_chaohua&page=N`，读 `data.list[].oid`，`data.max_page` 决定翻页，最多 20 页；页与页之间停 800 ms。
- **签到**：`POST /ajax_proxy/chaohua/page/checkin`，表单 `scene_id=pc_checkin`、`page_id`、`timezone=Asia/Shanghai`、`lang=zh-cn`、`ua=<桌面 UA>`，Referer 指向 `https://weibo.com/p/<pageId>/super_index`，请求带 `X-Xsrf-Token`。超话之间停 1.2 秒。
- **返回码**：`100000` 成功 / `382004` 今日已签 / `382010` 也算成功 / `100003` 登录过期；`432` 是限流。
- **完成度**：一轮签完所有超话算 1 项（1/1），不随关注数量改分母。

### 7. 杉果：网页登录 + 任务中心打卡

- **登录**：网页登录取 `access_token`（Bearer）、`refresh_token`、`id`，请求带 `Accept: application/vnd.sonkwo.v2+json`、`X-STAGING-REGION: cn`。
- **判重**：先读 `activity/clockIn/clockInfo` 的 `lastClockInAt`（毫秒、秒、日期字符串三种形状都认），是今天就跳过，不再提交。
- **签到**：`POST activity/clockIn/doClockIn`，`data.score` 就是这一趟拿到的果豆；服务端回 `messages.operation` 含 `greater_than` 即「今日已签」，不算失败。
- **续期**：Cookie 里 `access_token_expires_in` 是绝对毫秒，5 分钟内到期就先刷；之后遇到 401 再刷一次。刷新请求体字段是**驼峰** `refreshToken`——发下划线版服务端会当成没令牌，回「未登录」。网络异常、5xx、429 一律按「暂时问不到」重试，不标成过期。

### 8. 什么值得买：网页登录 + App 接口签到

- **登录**：网页登录取 `sess`；账号 id 优先 `smzdm_id`，其次网页 `user` cookie 里的那串数字。
- **签到**：`POST user-api.smzdm.com/checkin`，表单 `basic_v/f/time/v/weixin/token/sk/captcha/touchstone_event`，`sign` 是字段按字母序、去空值、值去空格后拼 `&key=<固定盐>` 的 MD5 大写。
- **`sk` 与设备串**：`sk = Base64(DES-ECB-PKCS7(userId + deviceId))`；`deviceId` 由 `SHA-256("smzdm_script_device_v1:" + userId)` 映射到 62 字符集取 32 位，`device_rid` 用它的 MD5，Cookie 里 `device_type` 保持「空值但存在」。
- **时间对齐**：签名里的 `time` 优先取 `app-api.smzdm.com/get_server_time` 的 `Date` 头（缓存 5 分钟），取不到才用本机时间，两者都对齐到秒——本机时钟偏差超过 5 分钟会被判签名过期。
- **返回**：`cpoints` 是签到后积分余额、`cpadd`/`add_point` 是当日增量、`daily_num` 是连签天数；成功文案「什么值得买 签到成功 · 积分 +N · 连签 N 天」。

### 9. 森空岛：扫码换证 + HMAC 签名

- **登录**：`general/v1/gen_scan/login` 出码 → 轮询 `general/v1/scan_status` 拿 `scanCode` → `user/auth/v1/token_by_scan_code` 换 OAuth token → `user/oauth2/v2/grant` 换 grant code → `web/v1/user/auth/generate_cred_by_code` 换 `cred` 与签名 token。
- **签名**：`sign = md5(hex(hmac_sha256(signToken, path + body + timestamp + headersJson)))`，时间戳比真实时间早 2 秒；请求带 `cred`、`platform: 1`、`vName: 1.21.0`、`dId`（本机固定 UUID，存在 UserDefaults 里）。
- **角色**：`api/v1/game/player/binding`，明日方舟读 `bindingList`，终末地读 `characters[].roles`。
- **签到**：方舟 `api/v1/game/attendance`——先 GET 查今天签没签（只看当天时间戳的记录），再 POST 提交，body 用 `{"gameId": "...", "uid": "..."}` 这种带空格的格式，签名才对得上；终末地 `web/v1/game/endfield/attendance`，头里额外带 `sk-game-role: 3_<roleId>_<serverId>`。`10001` 是今日已签。
- **cred 两小时过期**：过期时用长期 OAuth token 自动换一张，不用重扫；两个游戏各算一项，游戏内多角色合并计数。

角色绑定检测和签到共用 `api/v1/game/player/binding`：方舟读 `bindingList`，终末地读 `characters[].roles`。两个游戏都会列在「角色绑定」卡片里，没绑的那个直接标「不适用」并从当天分母里剔掉——不会出现「终末地 0/1 一直签不完」。

### 10. 网易云音乐：网页登录 + 两笔签到

- **登录**：网页登录取 `MUSIC_U`（服务端会轮换它，每次响应都把新的回写）。上游的扫码通道最近常被风控拦（8821），本 App 只留网页登录这一条稳的路。
- **成长值**：`GET api/point/dailyTask?type=1`（安卓端 `type=0` 已停用）。必须看到 `point` 才算签上——服务端关掉入口时也给 `code=200`，只拿 `msg` 说「功能暂不支持」，不能当成功；`-2` 是今日已签，`301` 是登录过期。
- **云贝**：`POST api/pointmall/user/sign`，`data.yunbeiNum` 是当天云贝。
- **黑胶乐签没做**：那套 `weapi/vip-center-bff/*` 接口要 weapi 加密（两层 AES-128-CBC + RSA 模幂），本版只做上面两笔。

### 11. 天翼云盘：官方扫码 + 每日签到

- **登录**：先开登录页抓 `lt` / `paramId` / `reqId`，`getUUID.do` 拿 `uuid` / `encryuuid`，轮询 `qrcodeLoginState.do`；`status=0` 时用响应里的 `redirectUrl` 调 `getSessionForPC.action` 换 `accessToken` / `refreshToken`。回调地址是一次性的，确认太慢只能重扫。
- **每天先换 `sessionKey`**：用 accessToken 调 `getSessionForPC.action`；被拒（`UserInvalidOpenToken`、`InvalidSessionKey` 这类明确码）再拿 refreshToken 调 `oauth2/refreshToken.do`。网络异常、5xx、429 按「暂时问不到」重试，不标成过期。
- **签到**：`GET cloud.189.cn/api/portal/mkt/userSign.action`（旧路径 `/mkt/userSign.action` 会 302，直接走新路径）。`isSign` 说的是**调之前**签没签过——`false` 表示这一下签上了，`netdiskBonus` 是奖励 MB；顺带读 `getUserSizeInfo.action` 拿总容量。
- **账号 id**：登录名多半是手机号，存 `SHA-256(小写登录名)` 前 16 位，界面上只露头尾。

### 12. 夸克网盘：扫码登录，签到时本地现算签名

夸克的签到接口（`drive-m.quark.cn/1/clouddrive/capacity/growth/sign`）必须带 `kps` / `sign` / `vcode` 三件套。2026 年 11 月起，网页登录态那套 Cookie 已经签不了了（`growth/info` 返回 HTTP 200 但 `data` 为空）。但**这组参数不需要抓包**：密钥和算法是公开协议，可以本地现算。

所以这一版照上游（`huututu939/heybox-checkin` 的 `quark/QuarkAuth.kt`、`QuarkCrypto.kt`）改成了正规登录：

- **登录**：`GET uop.quark.cn/cas/ajax/getTokenForQrcodeLogin?client_id=533` 拿二维码 token（同一响应的 Set-Cookie 要留着，轮询得带上），二维码内容是 `su.quark.cn/8_iWD15?token=…&tid=…&platform=win`；每 2 秒 `getServiceTicketByQrcodeToken`，`status` 50004001 / 50004002 / 2000000 分别是等待 / 过期 / 成功，成功后拿到 `service_ticket`。
- **账号信息**：`POST access-open.quark.cn/wsg_access`，body 是加密后的 query（`method=cas.getUserBasicInfoByServiceTicket`）。签名 `uopSign` = `3714` + `HMAC-SHA1(secret, 字典序 "k=v" 拼接 + 盐)`；响应体以 `Nx` 开头，去掉再拆信封。
- **现算三元组**：`kps = encrypt("token=票据&uid=…&nickname=…")`，`vcode` 是当前毫秒时间戳，`sign = encrypt(MD5(vcode 前 5 位 + 票据 + uid + 昵称 + vcode 末位).uppercase())`。信封 = 两字节 `0x3714` + AES-128-CBC（key = iv = 密钥 MD5 前 16 位）再 base64。每次签到前现算，不缓存。
- **签到**：`growth/info` 里 `cap_sign.sign_daily == 1` 就是今天已签，直接报「今日已签到 · 连续签到 N 天」；否则 `POST growth/sign`，body `{"sign_cyclic":true}`，`sign_daily_reward` 是这次领到的空间（字节），`44210` 表示今天已经签过（夸克用 HTTP 400 回它），也按成功处理。
- **票据续期**：`31001`（凭据解不开）/ `31006`（uid 网盘不认）算过期，先用老票走一次 UOP 通道换新票，换到就接着签，换不到才提示重新扫码。
- **卡片口径同天翼**：夸克也没有「余额」，卡片左上是「今日签到 +N MB」，右上「今日已完成 x/1」下面小字给「总容量 X TB」。
- **登录态探测**：`inspect` 直接用同一次 `growth/info` 判断今天签没签，今日页的分母不会因为夸克「只在服务端有记录」而对不上。

### 13. vivo 社区：网页登录，一次 POST 就签到

vivo 社区是上游 2.10.0 新接的平台。它的签到接口是全网少见的「什么都不用签」：带 Cookie 发一个 JSON 就完事。

- **登录**：vivo 通行证授权页 `passport.vivo.com.cn/v3/web/login/authorize?client_id=10&response_type=code&redirect_uri=https%3A%2F%2Fbbs.vivo.com.cn%2Fnewbbs%2F`。`redirect_uri` 不能省——登录完要靠这一跳把社区自己的会话 Cookie 落到 `bbs.vivo.com.cn` 上，不带就会停在「账号中心」，社区凭据永远读不到。
- **凭据**：HttpOnly 的 `refresh_token` 是真正的会话凭据，登录后才下发的 `BBS-CSRF-TOKEN` 也算；页面上看得见的 `sessionId` / `cookieId` 单独用仍然是「未登录」。
- **账号 id**：不在 Cookie 里。cookie 齐了之后调 `POST /api/community/auth/auth`，从 `data.user.openId`（没有就用 `uid`）取，昵称取 `bbsName`。所以网页登录页会等这一次解析成功才写账号，解析不到就提示「正在读账号信息」继续等。
- **签到**：`POST /api/community/signIn/querySignInfo`，body `{"signInId":1}`。成功时 `signInResult.nowSignInFlag=1`、`prizes.point.points` 是当天积分、`signInIndex` 是本轮第几天；同一天再调一次仍回 `code 0`，但 `nowSignInFlag=0`、`prizes` 为 null——按这个判「今日已签到」。
- **登录失效**：`code` 40000 / 40004 或文案命中「未登录 / 请先登录 / 重新登录」；HTTP 401 / 403 也算。429 单独说「请求太频繁」。断网、5xx 不算掉登录。
- **登录页排版**：手机 UA 下 vivo 会把「请阅读并同意以下条款」排到屏幕外，登录按钮点不到。所以这个平台用桌面 UA 打开，页面给的是完整的一屏布局。

### 14. 一键执行为什么不会超时

iOS 给快捷指令（AppIntent）的执行时间有上限，上游 Android 版跑在常驻服务里可以慢慢等，一个账号几十秒，串行跑必然被系统掐断——表现就是报 `timeout`。

现在的做法：

- **账号之间并发**（`withTaskGroup`）——这是快捷指令路径，App 内一键执行仍是串行——总耗时取决于最慢的那个；
- **单账号 20 秒兜底**，超时先算未完成，不拖死整条指令；
- **两档节奏**（`CheckinPace`）：快捷指令模式等待压到最短，App 内保持上游原速，尽量降低风控风险；
- **拆动作**：「签到指定账号」一个动作只跑勾中的账号，账号特别多时把它串几个，等于把一条长指令拆成几条短指令，每条各自享受自己的执行时间上限。

### 15. 到点提醒为什么不靠快捷指令

iOS 不允许 App 在后台准点醒来，但**允许提前预约未来的本地通知**，到点由系统自己弹，App 不用在运行。

所以不是「到点才检查」，而是 App 每次打开就重排未来 30 天的提醒（`UNCalendarNotificationTrigger`，一天一条，identifier 带日期）：

- 今天全签完 → 不排今天那条，其余天保留；
- 今天没签完 → 排上，到点响；
- 一整天没打开 App → 之前排好的照样按时弹。

参数没变就用「签名」跳过重排，避免每次回前台都刷 30 条。

### 16. 实时活动与灵动岛

- 主 App 用 `ActivityKit` 起 / 更新 / 结束活动，界面由 Widget 扩展渲染，通过 `Shared/MissedActivityAttributes.swift` 共享数据结构。
- 锁屏卡片：图标 + 进度条 + 未完成清单 + 更新时间。
- **灵动岛的展开尺寸由系统固定**，第三方只能填内容，改不了宽高——能撑到「外卖那种卡片大小」的是锁屏实时活动，不是灵动岛。

### 17. 日志

- 每个 HTTP 请求一条：`方法 脱敏路径 → 状态码 耗时ms 响应体前 240 字`。
- 脱敏是字符串扫描，不是正则：`pkey`、`SESSDATA`、`bili_jct`、`access_key`、`cookie` 这类键的值一律换成 `***`，键名和结构保留，方便对账又不泄漏。
- 账号 ID 只留前 2 后 2。
- 按保留天数每天清一次超期行（先写临时文件再替换，避免写坏），默认 7 天。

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

## 登录方式（逐项对上游，不自己发明）

每个平台能怎么登录，完全按上游 `ui/PlatformLoginScreen.kt` 的分派来实现，不额外加：

| 平台 | 上游实现 | 本 App | 说明 |
| --- | --- | --- | --- |
| 小黑盒 | 手机号验证码（`onBack`，不给网页入口） | 手机号验证码 | 上游注释：给个网页只会让用户多输一遍 |
| 哔哩哔哩 | 扫码 / 手机号（`BilibiliLoginScreen`，手机号走网页） | 扫码 / 网页登录 | 网页登录停在 `passport.bilibili.com/login`，读 SESSDATA + DedeUserID |
| 米游社 | 只有网页通行证（`MihoyoLoginScreen` → `WebLoginPane`） | 网页登录 | 扫码**只**用于补 stoken，不放在登录列表里 |
| 库街区 | 网页登录（主）/ 手机号（备） | 只保留网页登录 | 网页登录用桌面 UA 打开 `www.kurobbs.com/mc/home/9`，页内极验由用户自己滑，App 从 `localStorage.auth_token` 读回登录态。手机号那条本 App 已移除（H5 发码接口常被人机验证拦，留着只会误导） |
| 百度贴吧 | 网页登录（`BDUSS`）+ 粘贴 Cookie | 网页登录 / 粘贴 Cookie | 网页登录直接停百度登录页（`wappass.baidu.com/passport/?login&tpl=tb`，贴吧模板），读 `BDUSS` 后立即哈希成账号 id；两条路都走同一个写入函数 |
| 微博 | 网页登录 | 网页登录 | 停 `weibo.com`，读 `SUB`；`X-Xsrf-Token` 从 cookie 里带 |
| 杉果 | 网页登录 | 网页登录 | 读 `access_token` / `refresh_token` / `id`，快到期自动续 |
| 什么值得买 | 网页登录 | 网页登录 | 读 `sess`，账号 id 取 `smzdm_id`；`device_type` 空值也要保留 |
| 森空岛 | 扫码 | 扫码 | 扫完换 OAuth token → `cred`，两小时过期自动换，不用重扫 |
| 网易云音乐 | 扫码（常被风控 8821 拦）/ 手机号备用 | 网页登录 | 只留网页登录这条稳的路，扫码不放进列表 |
| 天翼云盘 | 扫码 | 扫码 | 登录页票据 + `getUUID` + 轮询，扫完换 token |
| 夸克网盘 | 扫码 | 扫码 | 照上游：CAS 二维码换 `service_ticket`，签到时本地现算 `kps` / `sign` / `vcode`；票据过期先用 UOP 通道续，续不到才要重扫 |
| vivo社区 | 网页登录（`vivo` 通行证授权页） | 网页登录 | 照上游：停 `passport.vivo.com.cn/v3/web/login/authorize?client_id=10&response_type=code&redirect_uri=…/newbbs/`，带 `redirect_uri` 才会跳回社区、社区会话才落得下来；读 `refresh_token`（HttpOnly）或 `BBS-CSRF-TOKEN`，uid 与昵称再用 `auth/auth` 查一次；登录页在手机 UA 下排版溢出，用桌面 UA 打开 |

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
