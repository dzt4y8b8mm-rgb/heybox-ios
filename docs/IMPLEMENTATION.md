# 实现细节

README 只留概览，这一篇放协议、签名和逐平台实现。界面取舍见 [DESIGN.md](../DESIGN.md)，上游「已移植 / 不适用 / 待办」的账本见 [UPSTREAM.md](../UPSTREAM.md)。

## 整体结构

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
| `BiliShareGuard.swift` | B 站分享风控的本地记账（暂停 7 天，兼容旧键）与「手动 / 自动」执行标记 |
| `TaskPauseStore.swift` | 槽级风控 / 人机验证暂停（按账号 + slot 存到期时间、原因、做法提示），含账号级 `RiskGuard` 合并口径与分母剔除工具 |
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
| `ZaimanhuaDriver.swift` | 再漫画：`lginfo` / `addinfo` / `token` 三种 Cookie 解 JWT、`task/sign_in` 签到、`task/list` + `task/get_reward` 领签到积分 |
| `OppoDriver.swift` | OPPO商城：`isLogin` 登录态三态、`advert/300003` → 活动页 `window.__DSL__` 解析签到组件 activityId、`cumulativeSignIn/signIn` 签到 + `getSignInDetail` / `drawCumulativeAward` 领累计奖、`infoDetail` 积分余额 |
| `AddAccountFlow.swift` | 添加账号两级流程：平台 → 登录方式 → 独立登录页（短信 / 扫码 / 网页） |
| `MiHoYoDriver.swift` | 米游社扫码 / stoken 换 ltoken / 原神酒馆打卡领米游币 / 四游戏签到 / 角色绑定检测 / DS 签名 |
| `WebLoginSheet.swift` | 通用网页登录：WKWebView + 每秒读 cookie，凑齐凭据自动回写；另带「粘贴 Cookie」兜底 |
| `PlatformKit.swift` | 平台抽象、账号存储、HTTP 层（超时 / 日志 / 脱敏） |
| `SlotEligibility.swift` | 槽资格检测的三态模型（有资格 / 不适用+原因 / 未知）、一次检测的报告与卡片行、`PlatformKind.hasEligibilityCheck` |
| `Pacing.swift` | 等待节奏：快捷指令走快档，App 内走原速 |
| `QuickCheckin.swift` | 快捷指令入口：并发 + 单账号 20 秒兜底 |
| `UpdateChecker.swift` | 查 GitHub Releases，比对版本号，取出 `.ipa` 直链 |
| `DownloadCenter.swift` / `DownloadsView.swift` | 应用内下载 IPA 到 `Documents/Downloads`（不开放文件共享），进度、删除、调系统分享面板 |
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

### 10. 网易云音乐：网页登录 + 三笔签到（含黑胶乐签）

- **登录**：网页登录取 `MUSIC_U`（服务端会轮换它，每次响应都把新的回写）。上游的扫码通道最近常被风控拦（8821），本 App 只留网页登录这一条稳的路。
- **成长值**：`GET api/point/dailyTask?type=1`（安卓端 `type=0` 已停用）。必须看到 `point` 才算签上——服务端关掉入口时也给 `code=200`，只拿 `msg` 说「功能暂不支持」，不能当成功；`-2` 是今日已签，`301` 是登录过期。
- **云贝**：`POST api/pointmall/user/sign`，`data.yunbeiNum` 是当天云贝。
- **黑胶乐签（0.26.0 补）**：槽 `vip`「黑胶乐签」，**默认关**（照上游 `vipSign` 默认 false），详情页开关打开才跑。请求全走 weapi：`NeteaseWeApi.swift` 照上游 `WeApi.kt` 1:1 搬——`secret` 16 位随机串、固定 key `0CoJUm6Qyw8W8jud` 先 AES-128-CBC 一遍、再用 `secret` 第二遍得 `params`；`secret` 倒序后 RSA 纯模幂（`SecKeyCreateEncryptedData(.rsaEncryptionRaw)`，公钥 SPKI 剥掉 `03 81 8D 00` 头）得 `encSecKey`。
  - 四步流程（`NeteaseDriver.signVipDaily`）：① `vipnewcenter/app/level/growhpoint/basic` 读会员状态（`data.userLevel`，**不在 data 下面**；`latestVipStatus == 1 && (vipType > 0 || latestVipType > 0)` 才算黑胶 VIP，见 `isVipUserLevel`；0.26.1 起不是黑胶 VIP 在 `runDaily` 就记 skip、走不到这里）；② `vipnewcenter/app/minidesk/music/sign/pc` 查今天签没签（`data.signInfoList` 里 `today` 标了看它、没标按「N日」文字认，认不出返回 nil 不能当已签）；③ `vip-center-bff/task/sign` 签到（`data == true` 才算签上），签完 `vipnewcenter/app/level/user/checkin/history/detail` 拉当日详情（带毫秒 `signDayTime`、`type:"1"`）；④ 再去 `…/sign/pc` 回查确认。会员且非满级才 `vipnewcenter/app/level/task/reward/getall` 一键领成长值（领前领后各查一次 `growthPoint` 相减，可能比乐签本身多，因为会一起领掉别的已完成任务）。
  - 失败语义照上游：查会员状态失败 / 签到接口非 200 → 失败；`data != true` 且回查没签上 → 没签成；签了但回查没确认 → `executed`（不算成功）；缺 `__csrf` → 失败。摘要：`黑胶 +N` / `黑胶签到失败` / `黑胶今日已签` / `黑胶乐签已签`。
  - **资格检测（0.26.1 补）**：`NeteaseDriver.eligibility` → `vipMembership(cookies)`：拿 `__csrf` 走 weapi POST `vipnewcenter/app/level/growhpoint/basic`，`code == 200` 且 `data` 是字典 → `isVipUserLevel(data.userLevel)`；缺 `__csrf` / 请求失败 / 非 200 / 没回 data → `nil`（空报告，unknown，不判不适用）；`data` 在但没有 `userLevel`（上游说有些账号 / 接口版本不回）→ 按非黑胶。判据只此一份，`eligibility` 和 `runDaily` 共用：不是黑胶 VIP → `vip` 槽 `.notEligible("需要黑胶 VIP")`，`runDaily` 记 `skip`、摘要「黑胶乐签不适用」（0.26.1 产品口径：只给黑胶 VIP 做；上游是非会员也能签乐签、只是领不了成长值）。
  - 单测 `NeteaseVipTests`：两层 AES 与 RSA 的参考向量（Python cryptography 按同一口径独立算）、请求体拼接与转义、卡片 `today` / `dayText` 两种读法、槽位默认关、`isVipUserLevel`（上游黑胶 / 非黑胶夹具）、`eligibilityReport(vip:)` 三态。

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
- **账号 id**：不在 Cookie 里。cookie 齐了之后调 `POST /api/community/auth/auth`，从 `data.user.openId`（没有就用 `uid`）取，昵称取 `bbsName`。所以网页登录页会等这一次解析成功才写账号。
- **凭据落在父域上（2026-12-28 修）**：vivo 的会话 cookie 可能写在父域 `.vivo.com.cn` 上，而读 cookie 的匹配原来是单向的 `cookie.domain.contains(domain)`——`".vivo.com.cn".contains("bbs.vivo.com.cn")` 为 false，于是 `refresh_token` 一条都读不到，只剩 bbs 自己下发的 `BBS-CSRF-TOKEN`；「任一 key 即可」又让它以为凭据齐了，接着 `auth/auth` 判断未登录（40000），账号 id 永远解析不出来，界面就一直停在「正在读账号信息」。现在匹配规则抽成 `WebCookieDomain`，同域、父域、子域三个方向都认，**全平台统一**生效；`vivo.com.cn` 也加进了查询域。仿冒域（`vvivo.com.cn`）不命中。
- **判定全程留日志**：读 cookie / 命中哪些 key / 服务端校验结果 / 解析失败原因，每 3 秒最多记一条，**只记 cookie 名、不记值**。以前这三个失败分支都是静默 `return`，真机上「没有日志」根本分不清卡在哪一步。
- **停滞后手动完成（15 秒）**：凭据读到、服务端 15 秒还解析不出来，提示条从转圈换成警示 + 「用当前凭据直接完成」。点的这一刻先打一次 `auth/auth` 做**软检查**：通了直接写；不通把原因（未登录 / 请求太频繁 / 服务异常）弹窗说清，并留一个「仍要写入」的出口——解析失败也可能是限流，硬拦会把路堵死。账号 id 取服务端结果，服务端没给就用落地 URL 上的 `openid`（`.../newbbs?openid=<uid>`）。**不做自动写入**：没验证过的凭据不偷偷存进账号列表。
- **凭据草稿（关页面不白跑）**：登录页的会话是 `WKWebsiteDataStore.nonPersistent()`，一关就清空。所以关闭时把**已经读到**的凭据按平台写进钥匙串（`weblogin.draft.<platform>`），下次进同一个登录页给「用上次的凭据继续（N 个）」；写入账号成功后立刻删掉。草稿不进日志，缺必需 key 的空草稿直接丢弃。
- **签到**：`POST /api/community/signIn/querySignInfo`，body `{"signInId":1}`。成功时 `signInResult.nowSignInFlag=1`、`prizes.point.points` 是当天积分、`signInIndex` 是本轮第几天；同一天再调一次仍回 `code 0`，但 `nowSignInFlag=0`、`prizes` 为 null——按这个判「今日已签到」。
- **登录失效**：`code` 40000 / 40004 或文案命中「未登录 / 请先登录 / 重新登录」；HTTP 401 / 403 也算。429 单独说「请求太频繁」。断网、5xx 不算掉登录。
- **登录页排版**：手机 UA 下 vivo 会把「请阅读并同意以下条款」排到屏幕外，登录按钮点不到。所以这个平台用桌面 UA 打开，页面给的是完整的一屏布局。

### 13.5 再漫画：Cookie 里的 JWT + 三步领积分

再漫画是上游 2.11.0（`0b54f6d`，登录页 `1045d7f`）新接的平台，本 App 照它的协议层逐项实现。

- **登录**：手机版登录页 `m.zaimanhua.com/pages/user/user-login`。上游最初用的是 PC 登录页（固定 1200px 宽，得整页缩放才点得动输入框），`1045d7f` 换成手机版后拖动与输入都正常了——本 App 也停在这一页，不加概览模式、不加缩放。
- **凭据在 Cookie 里叫三个名字**：`lginfo`（URL 编码后再 Base64 的 JSON）、`addinfo`（竖线分隔，第 7 段是 token）、或者手机版登录页直接写下的裸 `token`。三者任一出现就算有登录态；token 本身是 Bearer JWT。解析时最多三轮「URL 解码 → Base64 解码」，标准表与 URL 安全表都试，缺 padding 先补齐。账号 id 不在 Cookie 里时，再拿 JWT 调一次 `account-api.zaimanhua.com/v1/userInfo/get` 取 uid 与昵称；接口不通就退回 Cookie 里自带的 uid——刚在网页里登完时 Cookie 比接口更可靠。
- **签到**：`POST /lpi/v1/task/sign_in`，form `_v=15`，头里带 `Authorization: Bearer …`、`Platform: h5`、`Origin` / `Referer`。App 域（`m.`）回 404 / 405 时转 Web 域（`i.`）。`errno` 0 成功、1 已签到、99 未登录；文案命中「已签到 / 请勿重复」也当已签。
- **领积分**：签到成功后再拉 `GET /lpi/v1/task/list?_v=15`，找 id = 8 的签到任务，`status == 2`（可领取）才 `GET /task/get_reward?task_id=8&taskId=8&id=8&_v=15`（三个参数名一起带上，服务端认哪个都行）。积分取 `currency.credits`。
- **失败边界**：任务列表或领奖读不到**不算签到失败**（签到已经成功了），摘要里写「积分领取待重试」，下次执行会再查。这是上游 `runDaily` 里的取舍，本 App 照抄。
- **今日完成态**：签到接口同一天再调只回 `errno 1`，所以完成态只能靠探测；任务列表里 `status` 哪一档算「已签」上游也没实测，本 App 不猜，`inspect` 只判登录态——打开 App 后跑一次才显示「已完成」，和 vivo 一样。
- **注意**：上游明确写了「按公开实现整理协议，尚未用真实账号验证」。本 App 同样**未真机验证**，首次执行以运行日志里的 `errno` / `errmsg` 为准。

### 13.55 百度网盘：三条通道、一个 BDUSS

百度网盘是上游 2026-12-28（`5d90c2136b`）随起点读书、WorkBuddy 一起接入的三个平台之一。它和贴吧共用同一套百度通行证，所以登录部分几乎不用写，难点全在「三个签到其实是三件事」。

- **登录**：`wappass.baidu.com/passport/?login&u=https%3A%2F%2Fpan.baidu.com%2F`，凭据只有 `BDUSS`；cookie 域查 `pan.baidu.com` / `wappass.baidu.com` / `baidu.com`。登录页必须带 `u` 参数跳回网盘，停在通行证首页也能登，但跳不回网盘就确认不了这次登录对网盘到底生效没有。
- **账号 id**：`BDUSS` 哈希前 16 位，和贴吧同一口径（凭据本身是密码，不落进账号列表）。所以同一个百度号会分别在贴吧和网盘各有一个条目——平台不同，签到记录也分开算。
- **三个通道**（都挂在 `pan.baidu.com`，都是普通 GET，无签名、无设备指纹）：
  - 成长值：`/rest/2.0/membership/level?method=signinlist|signin`，超大杯会员每天 14 点；`today_signed` 判今天签没签，`signed_cnt` 是连签天数。
  - 每日答题：`/act/v2/membergrowv2/getdailyquestion|answerquestion`。**答案直接在题面里**（`data.answer`），所以是取题 → 原样提交 `ask_id` + `answer`，不用推理；`answer_status == 1` 表示已答。
  - 积分签到：`/coins/pc/signinlist|signin`，必须用 PC 客户端 UA（`baidunetdisk/8.8.8 … Electron/22.3.27`）和 `operation/activitys/goldcoin` 作为 Referer，否则服务端不认这次签到。余额取 `points_balance`。
- **业务码口径**：`421001` 今天已签（不是失败）、`421003` / `signin not allow` 是「这个账号没有这项任务」——普通账号没有成长值通道，判 `skip` 而不是失败，也不占完成度分母；`9502` 已答题；`-6` / `invalid bduss` / 文案命中「账户已过期」才是掉登录。
- **skip 在界面上的说法（0.25.1）**：详情页任务行不画绿勾，改写「未开放」，百度网盘标题下带一行「需要超级会员」（上游 `BaiduPanTaskRows` 的原话）；`TaskStateMark` 的 `.skipped` 分支也去掉了。之前 skip 画成绿勾，跟「今日已完成 2/2」的分母打架：三行全绿却只算 2 项。分母口径没变（skip 不进分母）。
- **HTTP 状态在这里要自己翻译**：`PlatformHTTP` 不因非 2xx 抛错，所以 `json()` 里按状态码分级——401 掉登录、403/412 风控（**不判重登**，风控时登录态其实好的）、429 限流、5xx 当接口改版、200 但不是 JSON 也当接口改版。这一条踩过的坑：把 403 判成过期，用户会在完全正常的登录态下被反复要求重登。
- **今日完成度不用猜**：三条通道都有只读状态接口，`inspect` 先探登录态，再读 `today_signed` / `answer_status` / `signed_today` 得出今天哪几槽已签。和 vivo、再漫画那种「只能靠跑一次确认」不同，这里的完成度对得上服务端。
- **失败边界**：三槽里只要有一槽 `finish` 就算这次成功，另一槽失败只写「待重试」并进摘要；三槽都失败才整体报失败；三槽都断网按 `.network` 归类，不会冒充登录过期。
- **昵称**：`/api/user/getinfo?need_selfinfo=1` 的 `records[0].nick_name`，读不到不影响签到，账号名就先叫「百度网盘账号」。
- **注意**：上游写明「2026-12-28 实现时尚未用真实账号验证」，本 App 同样**未真机验证**。任务中心的「签到日历 / 补签」需要百度 sofire 设备指纹（native 现算），本 App 不做。

### 13.56 起点读书：没有网页可登，只能粘抓包

起点是上游 2026-12-28 同批接入的第二个平台。它和别的平台最大的不同是：**H5 端没有能让用户点进去的签到处**，签到接口只认一套由客户端生成的签名头，所以只能让用户从自己手机的抓包里复制四样东西进来。

- **为什么必须粘**：接口要 `SDKSign`（头部）+ `Cookie: ywkey=…; ywguid=…; QDInfo=…`。`QDInfo` 是 3DES-CBC 加密串，`SDKSign` 里第 7 段是 `MD5(归一化后的 query)`。这两样可以用抓包里那次的参数重新算，但「哪台设备、哪个版本」这些字段只能来自真实客户端——自己编一套服务端不认。
- **粘贴解析**：一段文本三种形态都能收：整条 cURL（带 `-H` / `-b`）、整段请求头（`Key: Value` 逐行）、或单行 Cookie 串。解析出 `QDInfo` / `SDKSign` / `ywkey` / `ywguid` 四项后，先调 `getlogininfo` 验一次真伪，过了才写账号。
- **签名怎么重算**：3DES-CBC，`QDInfo` 用 key `0821CAAD409B84020821CAAD` / IV `00000000`，`SDKSign` 用 key `8YV#U2Butm,VutR2B_W[*}6t` / IV `01234567`（CommonCrypto，`kCCAlgorithm3DES` + PKCS7）。只需要替换 `QDInfo` 第 12 段与 `SDKSign` 第 1 段的时间戳、`SDKSign` 第 7 段为 `MD5(归一化 query)`，再分别 Base64（`SDKSign` 每 60 字符插一个空格）。query 归一化：只取 query、key 转小写、value URL 编码、按 key 排序。
- **UA 也是拼出来的**：`QDInfo` 第 1 / 5 / 7 / 8 / 9 段拼成客户端 UA（默认 `7.9.486` / `13` / `2106118C` / `1656` / `1002140`），不写死一个假 UA——服务端会比对。
- **接口**：`https://h5.if.qidian.com/argus/api`，先 `/v2/checkin/detail` 读 `TodayCheckInStatus` 与本周 `CheckInInfoOfCurrentWeek[].CheckInStatus`，未签再 `POST /v2/checkin/checkin`，签完回读详情。回执里 `RiskConf.BanId` / `CaptchaType` / `Gt` 有值判风控；文案含「频繁 / 稍后」判限流。
- **余额不显示**：详情里有 `Balance` / `ChapterFragmentBalance`，但按排期本版不展示余额（`balanceUnit` 是「点币」，driver 恒返回 `nil`），摘要只写点币与连签天数。
- **`ywkey` 会过期**：过期就在账号详情页重新粘一次。粘贴页写明了「抓不到也没关系」，不逼用户抓包。
- **注意**：上游同样自述尚未用真实账号验证，本 App **未真机验证**，首跑以日志里的 `Result` / `Message` 为准。

### 13.57 WorkBuddy：OAuth 插件授权 + 计费中心签到

WorkBuddy 是这批的第三个平台，登录方式和其它所有平台都不一样：它不是「在网页里登完读 Cookie」，而是**插件授权**。

- **三步登录**：`POST /v2/plugin/auth/state?platform=workbuddy` 申请一个一次性 `state`（服务端记着这次授权）→ 把返回的 `authUrl` 交给 WebView 让用户点「授权」→ App 每 2 秒轮询 `GET /v2/plugin/auth/token?state=`，未授权时服务端回空继续等，授权后拿到 `accessToken` / `refreshToken` / `domain` / `expiresIn` → 再用 `GET /v2/plugin/login/account?state=`（Bearer + `X-Domain`）拿 `uid` / `nickname` / `enterpriseId`。账号接口失败时退回 JWT payload 的 `sub` / `nickname` / `iss`，`iss` 含 `workbuddy.cn` 推 `www.workbuddy.cn`、含 `codebuddy.cn` 推 `www.codebuddy.cn`。
- **为什么不能先打开固定登录页**：`state` 是本次授权的一次性票据，没有它授权结果对不上号。所以页面是「先申请再打开」，申请失败就明说，不让用户对着空白页等。
- **凭据**：`accessToken` / `refreshToken` / `uid` / `enterpriseId` / `domain` / `nickname` 六项进钥匙串，账号 id 用 `uid`。`ywkey` 这类 URL 参数一个也没有——它不发 Cookie。
- **续期**：令牌临期 5 分钟内自动续，`POST https://copilot.tencent.com/v2/plugin/auth/token/refresh`，头带 `X-Refresh-Token`、`X-Auth-Refresh-Source: plugin`、`X-Domain`、`X-Request-ID`、`Authorization`、`X-User-Id`、`X-Enterprise-Id` / `X-Tenant-Id`。401/403、`code 12153`、`error=invalid_grant` 三选一判掉登录；续到的新令牌立刻写回账号。
- **签到**：`POST {billing}/v2/billing/meter/checkin-activity-status`（404/405 回退 `/checkin-status`）读 `active` / `today_checked_in` / `streak_days` / `today_credit`，未签再 `POST {billing}/v2/billing/meter/daily-checkin`。`billing` 基址按 `domain` 选：`workbuddy.cn` → `https://www.workbuddy.cn`，否则 `https://www.codebuddy.cn`。
- **回执分档**：`Claimed`（正常）、`Already`（文案锚定开头匹配「今日已签到(?!失败) / 已经签到 / 已领取 / already」）、`InFlight`（`code 10001` +「请求处理中」→ 等 3 秒回读状态）、`Uncertain`（回读状态；仍未确认就记「稍后自动确认」并按 `verify` 报待核对，不当成功）、`RetryLater`（`code 10001` +「稍后重试」→ `serverChanged`）、`Enterprise`（企业号或无活动 → `skip`）。
- **设备头**：`X-Machine-ID` / `X-Session-ID` 不是取真机标识，而是 `SHA256("wb2a:machine|session:<uid>")` 取十六进制前 36 位——同一账号每次都是同一台「虚拟设备」，换号不串。
- **余额**：先读 `get-user-resource-summary` 的 `TotalCredits`，失败退回 `/v2/billing/meter/get-user-resource` 的 `Accounts[].CapacityRemain*` 求和（有周期额度时按 `min(剩余, 周期剩余)` 累加）。
- **只做一槽**：上游还有个「成长中心」（`WorkBuddyGrowthClient.kt`，六个动态槽），按排期**不进这一版**；国际版 `workbuddy.ai` 账号不支持，加了当场明说。
- **注意**：上游自述尚未用真实账号验证，本 App **未真机验证**；首跑以日志里的 `code` / `msg` 为准，跑不通按日志改协议。

### 13.58 槽资格检测（0.26.0）：会员 / 绑定先只读判一遍

有的槽不是人人都能做：没开大会员领不了 B 站大会员权益，没开黑胶 VIP 不做网易云黑胶乐签（0.26.1 起），没开超级会员做不了百度网盘成长值签到，没绑角色的游戏签不了，企业 WorkBuddy 账号没有个人签到。以前要么等执行一次才知道（执行时记 `skip`、不进分母），要么只在详情页的「角色绑定」卡片里看得到，今天页没跑过还是按全槽算（米游社默认 5 槽显示 `0/5`）。0.26.0 起统一成「先只读检测资格，再决定分母和要不要跑」。

- **三态**（`SlotEligibility`）：`eligible` 有资格（照常进分母、照常跑）／`notEligible(reason:)` 不适用（不进分母、自动跳过、开关置灰关闭）／`unknown` 还没检测或这次没查到（**不判不适用**，照旧进分母、照旧跑）。一次检测的结果是 `EligibilityReport`（`slots` 槽 → 三态、`rows` 资格卡片行、`needsStoken`、`notEligibleSlots`）。
- **谁有资格检测**：`PlatformKind.hasEligibilityCheck` 与 `PlatformCheckinService.eligibility` 的 switch 一一对应，共 9 个：米游社 / 库街区 / 贴吧 / 森空岛 / 微博（绑定类，微博 0.27.1 补）+ B 站 / 百度网盘 / WorkBuddy / 网易云音乐（会员 / 活动类，网易云 0.26.1 补）。其余平台无门槛，不检测。
- **逐平台判据**
  - 米游社：`MiHoYoDriver.roleBindings` 逐游戏查角色，`bound == false` → `.notEligible("未绑定角色")`。**查失败（缺 ltoken / 登录过期）打 `BindingReport.failed = true` → `.unknown`**，不能当「没绑」（0.26.0 之前这里会误判成不适用）。
  - 库街区：`KuroDriver.roleBindings` 的 `game.slot`（wuthering / pgr）→ 与米游社同口径；整个接口抛错就返回空报告（全 unknown）。
  - 森空岛：`SklandDriver.roleBindings` 的 `game.rawValue`（arknights / endfield）。
  - 贴吧：`TiebaDriver.bindings` 的关注贴吧 → 落到 **`sign` 槽**（以前卡片行的 id 写死 `"forums"`，和槽位对不上，`notApplicableSlots` 里永远剔不掉；这次统一成槽 id）。没关注贴吧 → `.notEligible("没有关注贴吧")`；执行时读到空关注列表也记 `skip`（不再算失败），全失败记 `executed` 不记 `finish`（0.27.1）。
  - 微博（0.27.1）：`WeiboDriver.topics` 关注超话列表 → 落到 `topics` 槽；空列表先用 `verifyLogin` 确认登录态（游客态 / 掉登录不能当成没关注），确认登录有效才 `.notEligible("没有关注超话")`；查不到 / 登录过期 → 空报告（unknown）。`runDaily` 空列表同样记 `skip` 不记 `finish`。
  - B 站：`BilibiliDriver.nav` 解析 `vip.status` 与 `vip.type`（0 无 / 1 月度 / 2 年度及以上，`vip.label.text` 含「年度」兜底）。`isLogin` 下：没开大会员 → `vip` 槽 `.notEligible("需要大会员")`；开了但不是年度（`!isAnnualVip`）→ `.notEligible("需要年度大会员")`（0.28.2，B 站大会员权益只有年度及以上可领）；年度及以上 → `.eligible`。读不到 nav 或未登录 → 空报告（unknown）。
  - 百度网盘（**0.26.1 重写判据**）：0.26.0 的「`signinlist` / 题目接口回 `error_code == 0` 就当已开通超会」是错的——非超会 `signinlist` 也回 0（上游「非会员成长值签到无权限跳过」夹具 `growth_status_unsigned` + `growth_sign_not_allowed`），真机就出现「没开超会却显示已开通、三项全开、0/3」。现在：**成长值签到**用会员身份接口判（`BaiduPanDriver.superVip`）——先网页端模板变量 `GET /api/gettemplatevariable?channel=chunlei&web=1&app_id=250528&clienttype=0&fields=["username","loginstate","is_vip","is_svip","is_evip"]`（URL 编码；`templateSuperVip` 读 `result.is_svip || result.is_evip`，f4pan / urldb 同款用法），拿不到（无字段 / 请求失败 / `errno == -6`）再看 `rest/2.0/membership/user?method=query`（`memberSuperVip`：`vip_type` 0 普通 / 1 普通会员 / 2 超级会员 / 3 至尊会员 → `>= 2` 才算；Web 端 `current_product.detail_cluster == "svip"`；`product_infos` 里有效期内（`end_time` > now）的 svip；业务码 `10001 / not vip` → false）；两路都没结论才退回 `growthStatus` 业务码（10001 / not vip → 不适用，`ok` 不算结论），仍看不出留 unknown。**每日答题**不是超会门槛（0.25.1 真机同一非超会账号答题照常完成、2/2），按 `dailyQuestion` 自己的回应判：`ok` → eligible；`10001 / not vip` → `.notEligible("当前账号不能答题")`（0.27.1 改掉「需要超级会员」这行过期文案）；`-6` / 其它 → unknown。`points` 槽无门槛，不写结论。
  - WorkBuddy：`fetchStatusQuietly` → `.enterprise` → `.notEligible("企业账号不支持个人签到")`、`.noActivity` → `.notEligible("当前没有签到活动")`、`.active` → `eligible`；`nil`（断网 / 登录过期）→ 空报告。
  - 网易云音乐（0.26.1）：`NeteaseDriver.eligibility` → `vipMembership`（weapi `vipnewcenter/app/level/growhpoint/basic` 的 `data.userLevel`，`isVipUserLevel` 同 `signVipDaily`）→ 不是黑胶 VIP → `vip` 槽 `.notEligible("需要黑胶 VIP")`；查不到 → 空报告。
- **缓存**：`DailyCache.platformEligibility(id)` 按天整份存 `EligibilityReport`（key `daily-pf-elig-<day>-<id>`，跨天自动作废），`AppState.platformEligibility` 冷启动加载。**空报告（一个槽都没查到）不覆盖当天已有结论**——一次断网不该把「不适用」冲回分母（`EligibilityReport.hasVerdicts`）。
- **哪里减**：`TodayView.platformProgress`、`PlatformRecordView.todayStat`、`PlatformWeekStrip`（只今天那格）、`MissedReminder.check`、`QuickCheckin.runPlatform`、`PlatformCheckinService.runAll` 的 `wanted` 都减去 `notEligibleSlots`；0.27.1 补上 `RecordView.platformSubtitle`（今天那段）与 `ReminderScheduler.completedTodayLocally`（同时剔今天记录里标了 `skip` 的槽）；进今天页刷新（`refreshPlatforms`）和进详情页（`checkEligibility`）都把结果写回 `AppState` + `DailyCache`。**`PlatformCheckinService.run`（手动执行）不剔**——可能刚开会员 / 刚绑角色，以服务端这次结果为准。
- **界面**：详情页任务行，不适用槽写「不适用」+ 原因小字（`eligibility.slots[slot]?.reason`，没检测到时按平台兜底「需要超级会员」（仅百度网盘成长值签到）/「需要大会员」/「需要黑胶 VIP」/「没有关注超话」/「今天没有题目」（百度网盘每日答题，0.27.1））；`editable` 时开关 **`Toggle("", isOn: .constant(false)).disabled(true).tint(Color(.systemGray3))`**，直接关闭置灰不可操作，**不改写 `PlatformTaskPrefs` 里存的开关值**（资格恢复就照原样回来）。所有平台共用 `taskRow` 这一处，不会改了左没改右。**0.26.1**：`taskRow` 的 `notApplicable` = 资格检测说 `notEligible`（一律「不适用」，哪怕今天记录里还有上一版跑出来的 `finish`） ∪ 今天记录里服务端标的 `skip`（后来手动执行成 `finish` 就恢复显示）。**资格卡片只在没资格时出现**（`showsEligibilityCard` = `eligibility.rows` 里 `bound == false` 的行非空，或 `needsStoken`），有资格整张卡不显示（签没签 / 绑了谁任务行自己会说，不复述）；卡里只列没资格的行 + 「重新检测」，「还没检测过 + 检测一下」的空态已去掉（进页自动检测）。标题按平台（角色绑定 / 关注贴吧 / 任务资格），「重新检测」顺便对判成 `eligible` 的槽 `clearSkip`（刚开会员当天恢复）。
- **和 0.25.1 的衔接**：0.25.1 的「未开放」文案统一回「不适用」（上游 `BaiduPanTaskRows` 的 skipped 就是 不适用 口径）；0.25.1 改掉的 `TaskStateMark` 不画绿勾保持不变。记录里已经写了 `skip` 的槽（执行过才知道的那种）仍进 `notApplicableSlots`，进页面不做检测也照样标不适用。
- **测试**：`EligibilityTests` 锁三态语义、`notEligibleSlots` 不含 unknown、`hasVerdicts`、`EligibilityReport` Codable 往返、9 个平台的 `hasEligibilityCheck`（0.27.1 加微博）、百度网盘 `notVip` 业务码、`templateSuperVip` / `memberSuperVip`（含「signinlist ok 不算超会」的各形态）；`NeteaseVipTests` 锁 `isVipUserLevel` 与 `eligibilityReport(vip:)`。

### 13.59 打开 App 更新提示（0.26.0）：每天最多一次，三选项

- **数据**：`UpdateChecker.Prompt`（`version` / `pageURL` / `ipaURL`，Codable）。`check()` 查到新版把 Prompt 存进 `update-newer`（`cachedNewer` 读，getter 用 `isNewer(version, currentVersion)` 兜底，装上新版后自动作废）；查到最新就清掉这条。跳过版本记在 `update-skipped-version`（`skippedVersion` / `skip(version:)`，存的是归一化后的版本号）。
- **该不该弹**：0.28.1 起 `promptIfNeeded()` 直接 `await check()`（不看 24 小时缓存，每次冷启动都查）→ 只在 `.newer` 时 → `shouldPrompt(version:skipped:)`（归一化后相同才不弹，更新的版本照样提示）。失败静默，不弹；`checkIfStale()` 留给设置页自动刷新。
- **谁触发**：`RootView.bootstrap()`（冷启动 / 引导走完）调 `checkUpdateOnLaunch()`，`didCheckUpdateOnLaunch` 保证每次进程只查一次；`scenePhase == .active` 不再调（从后台回来不算冷启动，不检测、不弹窗）。
- **根级弹窗**：挂在 `mainTabs` 上的 `.alert("发现新版本 x", isPresented:presenting:)`（与断网的 `.offlineAlert` 不是同一个视图节点，不抢）。三个按钮——**下载到本地**：`DownloadCenter.shared.download` 下进 `Documents/Downloads`，完成弹 `ShareSheet`（`updateShare`）交给 SideStore；正在下别的包用 `errorAlert` 说明；Release 没有 IPA 资产直接 `UIApplication.shared.open(pageURL)`。**跳过此版本**：`UpdateChecker.skip(version:)`，这一版以后不弹。**稍后**（`.cancel`）：什么都不记，缓存过期后明天再弹。
- **设置页衔接**：`runUpdateCheck(manual: false)` 仍走 `checkIfStale()`，返回 nil（24 小时内查过）时用 `cachedNewer` 把「有新版本」亮出来，不再打网络；手动点「检查更新」不受跳过影响，照样弹。
- **测试**：`VersionTests` 加 `shouldPrompt`（没跳 / 空串 / 同一版 / 带 v 前缀 / 更新版本 / 旧版本）与 `skippedVersion` 归一化存取。

### 13.60 OPPO商城：福利专区找活动、解析页面 DSL 再签到（0.27.0）

OPPO商城是上游 `81e1e548`（2026-12-29「接入 OPPO商城」）新接的第 18 个平台。协议没有签名、没有设备指纹，难点全在「活动 id 每月轮换，不能写死」。

- **登录**：只走网页登录。停欢太账号登录页 `https://id.oppo.com/v3/auth/login?callback=https%3A%2F%2Fhd.opposhop.cn%2Fbp%2Fb371ce270f7509f0`，`callback` 指回积分商城活动页——登录完靠这一跳把会话 Cookie 落到 `hd.opposhop.cn` / `msec.opposhop.cn`。读 `hd.opposhop.cn`、`id.oppo.com`、`msec.opposhop.cn` 三个域的 Cookie。**登录凭据不看 Cookie 名**（会话 Cookie 名上游没公开核实过）：`WebLoginSheet.credentialCheck` 只看主域 `hd.opposhop.cn` 上有没有下发 Cookie（`credentialDomains`）；`id.oppo.com` 未登录时也会发匿名 Cookie，不能算数。登录页是响应式的，手机 UA / 手机视口只出手机版，照上游用桌面 UA + `desktopViewportWidth = 1200`：页面加载完用脚本改写 viewport meta 再缩进屏幕，页面脚本跑之前注入 `navigator.userAgentData` 桌面假对象。
- **账号信息**：`GET {WEB}/api/cn/oapi/users/web/member/check?unpaid=0`，`code == 200` 且 `data` 有值才算解析成功；账号 id 依次取 `userId` / `userid` / `id` / `memberId` / `uid` / `openId`，都取不到用会员名兜底；昵称取 `name` / `nickName` / `nickname` / `userName`。
- **登录态探测**：`GET {WEB}/api/cn/oapi/marketing/task/isLogin`，`code == 200` 正常、`code == 403`（HTTP 401/403 同理）或失效文案判过期；断网、429、5xx 判「未知/失败」不判过期。`inspect` / `status` 只判登录态，不猜今天签没签（`getSignInDetail` 要先知道当月 activityId，上游也没拿它当状态接口）。
- **活动发现**：`GET {MSEC}/configs/web/advert/300003` 遍历配置树收集 `/bp/` 链接，优先链接含「积分商城」→ 标题含「积分商城 / 签到」→ 第一个；拉不到就用兜底活动页 `{WEB}/bp/b371ce270f7509f0`。活动页 HTML 用大括号配平取 `window.__DSL__` / `window.__APP__`（字符串里的括号与转义也认）。签到的 activityId 从 `cmps` 里含 `SignIn` 的组件名（普卡 / 银卡 / 金钻，最多 3 个）→ `byId[名称].attr.activityInfo.activityId`；`__APP__` 里的 `business` 与 `scoreId.creditsAddActionId` 有就带进请求体。
- **签到**：`POST {WEB}/api/cn/oapi/marketing/cumulativeSignIn/signIn`，body `{activityId, business?, creditsAddActionId?}`，候选 activityId 按顺序试，第一个 `code == 200`（或文案说今日已签到）的算数。**「今日已签到」即使 `code == 200` 也不算新签到**：`points`（`data.awardValue`）不记，摘要写「今日已签到」。
- **累计奖**：`GET getSignInDetail?activityId=` 取 `data.signInDayNum` 与 `cumulativeAwards[].signDayNum`，**正好相等**才 `POST drawCumulativeAward {activityId, awardId}`（返回 `data.awardValue` 作为领取的奖品名）。
- **余额**：`GET {MSEC}/users/web/member/infoDetail` 的 `data.userCredit`。
- **渠道 Cookie**：缺/空就补 `source_type=504`、`s_channel=h5_m`（已有值不覆盖）。
- **摘要**：`OPPO商城 签到成功 · +5 积分 · 累计 12 天 · 积分余额 268`（已签写「今日已签到」，领奖追记「· 领取 包邮券」）；当天记录 `rewards`：`signed=1`、`points`（>0）、`days`（>0）。累计奖与余额读不到不影响签到结论。
- **失败分类**：HTTP 401/403、`code 403`、失效文案判 `sessionExpired`（OPPO 商城的 403 是 isLogin 回「未登录」，不是风控）；429 判 `rateLimited`；5xx 判 `serverChanged`；断网判 `network`；其余判 `unknown`。
- **只做一槽**：每日签到 + 累计奖随签到一起领。福利专区里的任务中心、抽奖、浏览商品不做。无会员 / 绑定门槛，不接资格检测（`hasEligibilityCheck` 为 false）。
- **注意**：上游自述「2026-12-28 按公开协议整理，尚未用真实账号验证」；本 App 0.28.0 上真机测试，2026-12-29 用户确认「完整可用，结案」。测试见 `OppoContractTests`（信封 JSON/XML、活动发现、DSL 括号配平、签到组件候选、累计奖命中、摘要、渠道 Cookie、失败分类、平台接线）。

### 13.61 0.27.1 审查批次：skip 语义拆分、失败口径与日志统一脱敏

豆沙包代码审查打回 7 条，一版修完：

- **微博接资格检测**：`hasEligibilityCheck` 8 → 9，`PlatformCheckinService.eligibility` 加 `.weibo`；没关注超话 → `topics` 槽 `.notEligible("没有关注超话")`、行标不适用、开关关闭置灰、不进分母、自动跳过。`WeiboDriver.runDaily` 空列表不再记 `finish`，改记 `skip` + `onStep(.skipped)`。
- **贴吧全失败不记 finish**：`TiebaDriver.runDaily` 全失败时 `tasks["sign"] = .executed`、`success=false`、`errorKind = .unknown` + 失败文案；部分成功仍记 `finish`（和以前一致）。读到空关注列表（手动执行）记 `skip`，和资格检测口径统一，不再报失败。
- **提醒 / 记录页分母同口径**：`ReminderScheduler.completedTodayLocally` 减去 `notEligibleSlots` 再用 `record.countedSlots` 剔掉今天记录里的 `skip`；`RecordView.platformSubtitle` 今天那行同样先减 `notEligibleSlots`（`progress(in:)` 内已剔 `skip`）。
- **米游社 / 库街区 / 森空岛全 skip 不记失败**：三家的 `runDaily` 在三槽全是 `skip`（没绑角色 / 缺 ltoken）时返回 `success=true` 且保留 `tasks`，让分母能剔掉；森空岛无角色分支 `onStep` 由 `.done` 改 `.skipped`。
- **B 站失败与 skip 语义**：`BilibiliDriver.overallSuccess(tasks:options:)`（纯逻辑，`ReviewFixTests` 覆盖）——选中的槽有 `finish` 或没有 `executed` 才算成功，全失败 `success=false`；`skip` 只留给真正的「不适用」（没开大会员的 `vip` 槽），风控暂停 / 风控拦截 / 未启用改记 `executed` 或 `waiting`，不再被算成「不适用」剔出分母。风控拦截同时补 `onStep(.failed)`。
- **日志统一脱敏**：`LogStore.append` 的每条消息先过 `sanitize`（`redact` + 换行压一行）再落内存 / 落盘；三处裸账号 ID 改 `LogStore.maskId`：`KuroWebLogin` 的 `userId`、`PlatformViews` 米游社补登录的 `before.accountId`、`WebLoginSheet` 的 `accountId`；顺带把天翼 `loginName` 改 `maskLoginName`、库街区日志里的 `roleId` 改 `maskId`。
- **百度答题过期文案**：`BaiduPanDriver.eligibility` 的答题不适用原因改为「当前账号不能答题」；`PlatformViews.notApplicableNote` 的百度兜底只给 `growth` 写「需要超级会员」，`answer` 写「今天没有题目」。
- **测试**：`EligibilityTests` 平台数 8 → 9；`LogRedactTests` 加 `sanitize` 用例；新增 `ReviewFixTests`（B 站全失败 / 部分成功 / 全 skip）。

### 13.62 0.28.0 展示改版：删今天页结果大卡、详情页手动处理小卡片、风控暂停开关置灰、四页大标题统一

- **今天页去掉全账号结果大卡**：`TodayView.performRunAll` 正常跑完不再把 `heyboxText + platformText` 拼进 `message` 贴卡片（每账号结果由账号行 / 详情页承载）；只有跑到一半断网中止的摘要仍留 `message`（异常结果，不是常规汇总），扫码补 stoken 的结果弹窗照旧。`message` 卡片结构只服务这两处异常消息。
- **详情页「每日任务」下方手动处理小卡片**：`PlatformRunResult.manualActions: [String: String]`（槽 → 一句话）＋ `ManualActionStore`（`platform-manual-actions-<accountId>`，按账号持久化、跨天保留）。`PlatformCheckinService.runAll` / `run`（手动与快捷指令共用）在 `PlatformRecordStore.merge` 后调 `ManualActionStore.merge`：`finish / skip / waiting` 清该槽旧提示，`executed` 保留，再写入新 `manualActions`；删除账号与清理 strays 时 `ManualActionStore.clearAll`。
  - `MiHoYoDriver`：`BbsOutcome.needManual(String)` 拆出社区打卡人机验证（`需要人机验证，去米游社 App 手动打卡一次`），`runDaily` 记 `manual["bbs"]`；有 `manual` 的失败分支保留 `tasks / manualActions`（成功分支也带 `manualActions`）。
  - `KuroDriver`：`catch KuroError` 里 `failureKind` 为 `.captcha` / `.riskBlocked` 时记 `manual[game.slot] = errorDescription`；全失败但有 `manual` 时同样保留 `tasks / manualActions`。
  - 账号级 `RiskGuard` 暂停（`reason` 为 `.captcha` / `.riskBlocked`）与 B 站分享 7 天暂停（`BiliShareGuard.isPaused` + `pausedDays`）不落库，由 `PlatformDetailView.manualActionItems` 每次从守卫状态动态生成；槽级 `manualNotes` 来自 `reload()` 里的 `ManualActionStore.all(account:)`，按 `platform.taskSlots` 顺序且只展示当前仍启用的槽。
  - 卡片样式：`hand.raised.fill` 橙色图标 + 槽标题（或「需要人机验证」/「风控暂停中」/「分享暂停中」）+ 一句话说明，`CardStyle.background`，间距走 `Space`。
- **B 站分享风控暂停 7 天开关置灰**：`PlatformDetailView.taskRow` 对 `platform == .bilibili && slot == "share" && BiliShareGuard.isPaused(account.id)` 的行右侧标「暂停中」；`editable` 时开关用 `Toggle("", isOn: .constant(enabled)).tint(Color(.systemGray3)).disabled(true)`，不改写 `PlatformTaskPrefs` 里存的开关值，暂停到期自动恢复原状态。
- **四页大标题统一**：`TodayView` / `RecordView` 去掉自定义 `Text("今天")` / `Text("记录")` 大标题与 `.toolbar(.hidden, for: .navigationBar)`，改挂 `.navigationTitle("今天")` / `.navigationTitle("记录")`（默认 large，与 `AccountView` / `SettingsView` 一致，上滑收缩成导航栏标题）；今天页顶部保留日期行小字。
- **测试**：新增 `ManualActionTests`（`ManualActionStore.merge` 的 finish/skip/waiting 清槽、executed 保留、空文案不覆盖、失败结果照存、`clearAll` 只清指定账号）。
- **未真机验证**：OPPO商城沿用 0.27.0 挂账；本版展示改动待用户真机验收。

### 13.63 0.28.1 真机打回：风控暂停全平台同口径、暂停卡写清任务名、更新提示改每次冷启动

- **B 站大会员权益能认出风控**：`BilibiliDriver.vipReceive` 由 `Bool` 改为 `VipOutcome`（`.ok` / `.blocked` / `.failed`），HTTP 403/412、code -403/-412、文案带「账号异常 / 风控」判 `.blocked`，不再吞成普通失败；`.blocked` 时 `tasks["vip"] = .paused` + `TaskPauseStore.pause(... until: +7 天, reason: "被 B 站风控拦截")`，自动执行跳过、开关置灰、分母剔除，手动执行仍可试一次。B 站分享也改记 `.paused`（旧键 `bili.share.blocked.<id>` 仍兼容），`overallSuccess` 把 `.paused` 视作非失败（和 `.skip` 一样）。
- **统一 `TaskPauseStore`（新文件）**：`task.pause.<accountId>` 存 `[slot: TaskPause(until, reason, guidance)]`；`pausedSlots(accountId:platform:)` = 槽级暂停 + `BiliShareGuard` 兼容项 + 账号级 `RiskGuard` 暂停时所有启用槽。`countedSlots` / `PlatformDailyRecord.countedSlots` 都剔除暂停槽（全暂停时保留原槽避免 0/0）；`PlatformCheckinService.runAll` / `QuickCheckin` 自动路径减暂停槽；`reconcile` 在完成 / 不适用时清暂停，删除账号清全量。
- **全平台接入**：库街区 `KuroError` 的 `.captcha` / `.riskBlocked`、米游社 `BbsOutcome.needManual`、百度网盘三槽 `PanError.risk`、起点读书 `sign.risk`、B 站 `vip` / `share` 都写 `TaskPauseStore` 并把槽记 `.paused`（不再用旧 `ManualActionStore` 新写）；其它驱动返回 `.riskBlocked` / `.captcha` 的仍由 `RiskGuard` 账号级暂停统一覆盖全部启用槽。`PlatformTaskState` 新增 `.paused`，`PlatformRecordStore.merge` 写入非完成槽的 `.paused`。
- **分母全入口统一剔除 paused**：`TodayView.platformProgress` / `prepareSteps`、`PlatformDetailView.enabledSlots`、`PlatformRecordView.todayStat`、`PlatformWeekStrip`（只今天那格）、`RecordView.platformSubtitle`、`ReminderScheduler.completedTodayLocally`、`MissedReminder.check`、`QuickCheckin.runPlatform`、`PlatformCheckinService.runAll` 的 `wanted`；记录内部 `PlatformDailyRecord.countedSlots` 兜底。
- **详情页暂停行与小卡片**：`PlatformDetailView` 用 `pausedSlotsNow`（槽级 + 记录 paused − 已完成）统一判定；命中行标「暂停中」、开关 `constant(enabled)` + 灰 + disabled。`manualActionItems` 按槽生成卡片，标题「任务名 · 原因」（如「分享 · 被 B 站风控拦截」「大会员权益 · 被 B 站风控拦截」「原神酒馆打卡领米游币 · 需要人机验证」），说明按 `guidance` 或默认「自动跳过 / 手动可试 / 恢复时间」；删掉旧「分享暂停中」笼统卡，旧 `ManualActionStore` 仍兼容显示但 `.paused` 会清掉旧条目。
- **米游社任务名**：`PlatformKind.mihoyo.taskTitles["bbs"]` 从「社区打卡」改为「原神酒馆打卡领米游币」；相关扫码 / 补登录 / 今日页 / 驱动摘要文案同步。
- **更新提示改每次冷启动**：`UpdateChecker.promptIfNeeded()` 每次直接 `check()`（不再用 24 小时缓存），仍按 `shouldPrompt(version:skipped:)` 排除「跳过此版本」；`RootView` 用 `didCheckUpdateOnLaunch` 保证每进程只查一次，`scenePhase == .active` 不再调用（回前台不检测不弹窗）；弹窗「稍后」改「下次重新打开 App 再提醒」。设置页自动刷新仍用 `checkIfStale` + `cachedNewer`。
- **测试**：新增 `TaskPauseTests`（暂停分母、全暂停不为 0/0、存取与过期、旧分享键兼容、RiskGuard 覆盖启用槽、reconcile 清完成保暂停、恢复文案、countableSlots 兜底）；`ProgressDenominatorTests`、`ReviewFixTests`、`ManualActionTests` 补 `.paused` 用例。
- **文档**：README 平台表 / 功能列表 / 已知限制（OPPO商城 2026-12-29 真机结案）、`DESIGN.md` 页面结构、`docs/IMPLEMENTATION.md` 13.59 / 13.60 / 新增 13.63、`CHANGELOG.md`；`project.yml` 0.28.1 (126)。

### 13.64 0.28.2 真机打回：B 站大会员权益按「年度大会员」做资格检测

- **问题**：B 站大会员权益只有年度及以上大会员可领；0.28.1 的资格检测只看 `vip.status == 1`，月度大会员会被当成可领，跑一次 `vip/privilege/receive` 失败后记成 `executed`（失败）。真机反馈：非年费应标不适用置灰、不进分母、不记失败。
- **nav 字段口径**：`data.vip.type`：0 无 / 1 月度 / 2 年度及以上（B 站 API 文档 / BAC）；`data.vip.label.text` 如「年度大会员」。`BilibiliDriver.Nav` 新增 `vipType`、`vipLabel`、`isAnnualVip`（`isVip && (vipType >= 2 || vipLabel.contains("年度"))`）；`nav(cookies:)` 拆出纯解析 `navInfo(from:)` 方便单测。`vip.status`/`vip.type` 都从 `NSNumber` 读。
- **资格检测**：`BilibiliDriver.eligibility` 改走纯逻辑 `vipEligibility(isLogin:isVip:vipType:vipLabel:)`：未登录 / 查不到 → 空报告（unknown，不算不适用）；没开大会员 → `.notEligible("需要大会员")`；开了但非年度 → `.notEligible("需要年度大会员")`；年度及以上 → `.eligible`。资格卡行 `bound=false` 只在没资格时出现，详情页任务行由通用 `notApplicable` 逻辑标「不适用」、开关关闭置灰点不动、不改写用户存的开关值。
- **执行兜底**：`runDaily` 大会员分支 `if !nav.isAnnualVip` → `tasks["vip"] = .skip`、`onStep(.skipped)`、清 `TaskPauseStore`、备注「大会员权益需要年度大会员」（未开大会员仍是「大会员权益未生效」）；手动执行也不打接口。`VipOutcome` 新增 `.notEligible(String)`：`vipOutcome` 把 code `6034010`（上游注释：没会员领权益会回「会员状态异常」）及文案含「年度大会员 / 仅年」归为 `.notEligible("需要年度大会员")`，`runDaily` 收到后记 `.skip`、`.skipped`、清暂停、备注「大会员权益不适用（需要年度大会员）」，不再记失败；风控（403/412、-403/-412、账号异常 / 风控）仍走 `.blocked` 暂停 7 天。
- **测试**：`EligibilityTests` 新增 `testBilibiliAnnualVipOnlyEligibility`（月度不适用 / 年度可领 / 未开大会员 / label 兜底 / 未登录空报告）与 `testBilibiliNavParsesVipTypeAndLabel`；`TaskPauseTests.testBilibiliVipOutcomeSeparatesRiskFromFailure` 补 `6034010` 与「仅年度大会员可领取」→ `.notEligible`。
- **今天页详情跳账号页（同版本）**：`AppState` 新增 `AccountRoute`（`.heybox(id)` / `.platform(id)`）与 `accountPath: [AccountRoute]`；`AccountView` 的 `NavigationStack(path: $state.accountPath)` 改为 value 路由 + `navigationDestination(for:)`，列表行同步用 `NavigationLink(value:)`。`AccountDetailView` / `PlatformDetailView` 在 `fromToday == true` 时底部显示「如需调整任务开关，点击跳转」按钮，点击设置 `state.accountPath = [对应路由]` 后 `state.tab = 2`，直接切到「账号」页并打开同一个账号详情（可编辑任务开关）；从「账号」页进入的详情页不显示该按钮。
- **文档**：README 平台表 / 资格检测功能 / 已知限制（B 站）、`DESIGN.md`、`docs/IMPLEMENTATION.md` 13.58 与新增 13.64、`CHANGELOG.md`；`project.yml` 0.28.2 (127)。

### 13.65 0.28.3：DeepSeek 代码审查修复批次 + 关闭文件共享

- **来源**：DeepSeek 对 0.28.2（`8aaa551`）做只读审查，在分支 `fix/code-review-2026-12-29` 提交 `42e8939`（47 文件），随后本端补 3 个编译修复提交 `b31a2e4` / `8787aa6` / `f13e763`，PR #2 CI 通过 266 tests 0 failures 后按产品经理拍板合并发布。
- **安全**：URL 类键整段打码并清洗 URL 查询值；日志迁到 `Library/Application Support/盒签/logs/app.log` 并在升级时清旧日志；移除 `NSAllowsArbitraryLoads`；网页登录 HTTPS 白名单；库街区脚本回调校验 `isMainFrame` 与来源域；钥匙串 `ThisDeviceOnly`；小黑盒独立无 Cookie 会话。
- **驱动 / 并发 / 性能**：详见 `CHANGELOG.md` 0.28.3 条目与 `git show 42e8939`；核心是 options 守卫、凭据轮换全路径回传、网络错误不误判登录过期 / 未绑定、真正 20 秒竞速、取消不写记录、`@TaskLocal` 执行上下文、per-account Inflight、body 热路径缓存。
- **关闭文件共享（发版前追加）**：`project.yml` 移除 `UIFileSharingEnabled` 与 `LSSupportsOpeningDocumentsInPlace`；DownloadsView 空状态、设置帮助页、DownloadCenter / LogStore 注释、README 同步改为只在应用内「已下载」与分享面板访问；应用内下载与分享面板能力保持不变。
- **版本**：`project.yml` 0.28.3 (128)。

### 13.6 失败分类（FailureKind）：一种失败一种下一步

在这一批之前，失败只有「一句文案 + 一个 `sessionExpired` 布尔」，于是同一件事在不同平台写法各异，最典型的是**断网被写成「登录已过期」**（0.24.1、0.24.2 各修过一次，还有几处没修）。现在所有失败都必须落到下面 9 类之一。

| 分类 | 什么意思 | 用户该做什么 | 自动重试 | 给重登 |
| --- | --- | --- | --- | --- |
| `network` | 断网、DNS、超时、连接被重置 | 检查网络后点「立即重试」 | ✅ | ❌ |
| `rateLimited` | 429 / 平台说「请求太频繁」 | 别连续点，等一会儿 | ✅ | ❌ |
| `riskBlocked` | 403/412 风控挑战、账号异常、被限制 | 先停一天，反复出现就做自检 | ❌ | ❌ |
| `sessionExpired` | 凭据失效 | 点「重新登录」 | ❌ | ✅ |
| `captcha` | 命中人机验证 | 去官方 App 手动过一次 | ❌ | ❌ |
| `notApplicable` | 平台说今天没这项任务 / 活动已结束 | 不用管 | ❌ | ❌ |
| `verify` | 请求发出去了但没核对到账（B 站观看/分享未结算、再漫画积分待重领） | 下次执行会再查一次，连续两天这样再贴日志 | ❌（走复查，不当场重试） | ❌ |
| `serverChanged` | 5xx、返回无法解析、字段变了 | 等自动重试，持续就贴日志 | ❌ | ❌ |
| `unknown` | 判断不了 | 重试一次，反复失败做自检 | ❌ | ❌ |

三条硬规则：

1. **`sessionExpired` 不是字段，是推导值**：`PlatformRunResult.sessionExpired` 现在等于 `errorKind == .sessionExpired`，没有第二处能把它置 true。「断网不提示重登」因此是类型层保证，不靠界面各自判。
2. **URL 层异常一律 `network`**：每个 driver 都有 `static func failureKind(_ error:)`，先判 `URLError` 再判平台自己的错误码，纯函数、可单测。`HeyboxCheckinTests/PlatformFailureMappingTests.swift` 里对 14 个平台逐个喂断网异常，要求结果必须是 `network` 且不给重登。
3. **`notApplicable` 与 `skipped` 不是一回事**：`notApplicable` 是平台说「今天没这项任务」（如库街区 `1505` 活动已结束），`skipped` 是同账号正在别处跑、这次根本没发请求。两者都不算失败，但原因不同，不许混用。

逐平台映射（改协议前先看这张表，别只改文案）：

| 平台 | 触发条件 | 分类 |
| --- | --- | --- |
| 小黑盒 | `sessionExpired` / `deviceTokenInvalid` / HTTP 401 | `sessionExpired` |
| | HTTP 403 | `riskBlocked` |
| | HTTP 429 | `rateLimited` |
| | HTTP 5xx、其它 4xx | `serverChanged` |
| | 接口 `status == show_captcha`、文案含「验证码」 | `captcha` |
| | 文案含「频繁 / 次数」 | `rateLimited` |
| | 网络异常 | `network` |
| | 解析失败 / 签名失败 | `serverChanged` / `unknown` |
| 哔哩哔哩 | 登录态 `isLogin == false`、缺 `bili_jct` | `sessionExpired` |
| | 分享 HTTP 403/412、`code -403/-412`、「账号异常」 | `riskBlocked` |
| | nav 请求失败 | `network`（URL 层）/ `unknown` |
| 百度贴吧 | 缺 `BDUSS`、`sessionExpired` | `sessionExpired` |
| | 校验登录态 / 读关注列表失败 | 按底层异常：`network` 或 `unknown` |
| 库街区 | `code 220/230` | `sessionExpired` |
| | `code 1505`（活动结束）、`1511`（已签） | `notApplicable` |
| | 文案含「验证码 / 人机验证 / 安全验证」 | `captcha` |
| | 文案含「频繁」/「风控」 | `rateLimited` / `riskBlocked` |
| 米游社 | `retcode ∈ authExpired` | `sessionExpired` |
| | 其它 retcode | `unknown` / `serverChanged` |
| 森空岛 | HTTP 401、`code 401`、「未登录」 | `sessionExpired` |
| | 返回无法解析 | `serverChanged` |
| | 没绑角色 / 没选游戏 | `notApplicable` |
| 微博 | `sessionExpired` | `sessionExpired` |
| | 读超话 / 校验登录态失败 | 按底层异常 |
| 杉果 | `sessionExpired` | `sessionExpired` |
| | `already`（今日已签） | `notApplicable` |
| | 刷新凭据失败 | `serverChanged` |
| 什么值得买 | 登录过期、HTTP 401/403、`isSession` 文案 | `sessionExpired`（403 判过期与上游 `SmzdmClient.kt:219` 一致） |
| | HTTP 429 | `rateLimited` |
| | 返回无法解析、其它 `error_code` | `serverChanged` |
| 网易云音乐 | `code 301 / -462`、文案含「登录」 | `sessionExpired` |
| | 其它 `code` | `serverChanged` |
| 天翼云盘 | `check ip error` / `ipMismatch` | `network`（换网络可解，**不是过期**） |
| | `rejected`（`InvalidSessionKey` 等） | `sessionExpired` |
| | `unreachable` | `network` |
| 夸克网盘 | `expired`、缺凭据 | `sessionExpired` |
| | 换票失败 | `sessionExpired` |
| | 其它 | `unknown` |
| vivo 社区 | HTTP 401/403、`code 40000/40004`、失效文案 | `sessionExpired`（403 判过期与上游 `VivoClient.kt:135` 一致） |
| | HTTP 429 | `rateLimited` |
| | 返回无法解析 | `serverChanged` |
| 再漫画 | `errno 99`、`session` 标志、失效文案 | `sessionExpired` |
| | 断网 / 5xx | `network` / `serverChanged`（不判过期） |
| | `errno 1` / 已签文案 | `notApplicable` |
| OPPO商城 | HTTP 401/403、`code 403`、失效文案 | `sessionExpired`（403 是 isLogin 回「未登录」，与上游 `OppoClient.kt` 一致，不是风控） |
| | HTTP 429 | `rateLimited` |
| | 5xx | `serverChanged` |
| | 断网 / 其它 | `network` / `unknown` |

**第二批还没做**：自动重试（仅 `network` / `rateLimited`，带上限退避）、`riskBlocked` 后暂停、`captcha` 的手动引导、`VERIFY` 独立成一类。第一批只把分类与「谁给重登」钉死。

### 13.7 按类怎么办：重试、暂停、断网（策略层）

分类只说「是什么」，这一节说「所以怎么做」。**策略全部在编排层，driver 里不写重试、不写暂停**，以后新增平台只补映射，不重写策略。

**1. 当场重试（`RetryPolicy`）**

- 白名单只有 `network` / `rateLimited`。`sessionExpired` / `riskBlocked` / `captcha` / `verify` / `serverChanged` 一律零重试。
- 最多重试 2 次；网络退避 2s、6s，限流退避 15s、60s，带 ±20% 抖动（多账号同时失败不要同拍重试）。
- 单账号累计退避上限 60 秒。因为这条上限，`rateLimited` 实际通常只重试 1 次（15s + 60s 会超过预算），这是刻意的：宁可报一次失败，不让一键执行挂死。
- 本轮**已经有完成项**（`tasks` 里有 `.finish`）时不整轮重跑——重跑会把已成功的请求再打一遍，还多一次风控机会。
- 快捷指令用 `RetryPolicy.disabled`：那边每个账号只有 20 秒预算（`QuickCheckin.perAccountSeconds`），退避撑不起。

**2. 当日暂停（`RiskGuard`）**

- 命中 `riskBlocked` 或 `captcha` 时按**账号**记暂停，停到当天 24:00，次日 0 点自动恢复。
- 自动路径（一键执行、快捷指令、后台刷新）命中暂停就不发请求，摘要写「X 暂停中，今天不再自动重试，明天 0 点自动恢复」，按 `skipped` 处理，不算失败。
- 用户手动点「执行」仍允许试一次（与 B 站分享口径一致）；成功一次就清掉暂停。
- 与 `BiliShareGuard` 分工不同：那个是 B 站「分享」这一项任务、照上游停 7 天；这里是整个账号、停到当天结束。两者互不覆盖，都命中时以任务级 7 天为准。

**3. 断网：四个入口都预检，同一段离线只提示一次（`NetworkGate` + `OfflinePrompt`）**

- **探测**：`NetworkProbe` 发一次 HEAD（`captive.apple.com`，超时 3 秒）。探测域名不用 GitHub——国内访问 GitHub 偶发不通，会把「网是好的」误判成断网。`preflightCached` 结果复用 5 秒，一键执行连着问两处也只打一次。
- **四个入口都预检**：① 打开 App 进主界面（免责声明与权限引导期间不探，避免弹窗互抢）；② 回前台（只有「在线 → 离线」转变才提示）；③ 单账号执行（`CheckinService.run` / `PlatformCheckinService.run` 各自开头，在占 in-flight、写记录之前）；④ 一键执行（`TodayView.runAll` 开头，不通就不进执行态）。
- **配额只管自动入口（`OfflinePrompt`，2026-12-28 真机后改口径）**：`NetworkGate.episode` 只在「在线 → 离线」那次转变时 +1。**自动入口**（进主界面、回前台）走 `claim()`，同一段离线只弹一次，不刷屏；**主动入口**（单账号执行、一键执行）走 `needsAlertForUserAction()`（恒 true），用户点一次就弹一次，**不占配额**。
  - 为什么要改：原来三个入口共用一个配额，启动那一下把名额用掉后，用户点「执行」时 `claim()` 返回 false，提示退化成页面最下面一行小字——他明明在找结果却只看到一行字。真机 0.24.10 就是这么暴露的。
  - 快捷指令**只探测不 claim**，后台任务不能把前台弹窗配额用掉。
  - 文案三句分工：`offlineLaunchText`（启动，说的是「现在什么都用不了」）、`offlineRunAllText`（一键，「没有开始执行、进度没动」）、`offlineSingleText`（单账号，「这个号没执行、没记成失败」）。
- **跑到一半断网留页面文字，不弹窗**：那属于执行结果（已经跑了一部分），摘要里写「已中止剩余 N 个」；弹窗只留给「这次压根没开始」。
- **同视图只挂一个说明弹窗**：断网与「已重新登录 / 跑完汇总」共用一个 presenter（`ViewNotice` + `noticeAlert`），不再各自挂 `.alert` 抢弹；`errorAlert`（真错误）仍独立，语义分开。
- **`offline` 是字段，不是文案**：`PlatformRunResult.offline` / `CheckinOutcome.offline` 由预检直接置位，调用方按字段判，不比字符串。
- **层 2 聚合**：串行执行时，若本轮**一个都没跑成**且**连续 2 个账号都是 `network` 类失败**，判定全局断网，中止剩余账号并合并成一条提示（句子以「网络未连接」开头）。中间只要成功一次、或出现非网络类失败，计数清零。
- **断网跳过一律**不写失败记录、不进未完成分母、不触发锁屏实时活动、不记风控暂停**。
- 快捷指令是并发跑，没有「连续」概念，改用「网络类失败 ≥ 2 个就合并成一条」；它没有界面，预检失败就返回一行文本结束，弹窗不适用于它。

**4. `verify` 不走 `errorKind`**

`verify` 是「请求成功、但没核对到账」，报失败会让槽状态和完成度两头都错。所以它由 `PlatformRunResult.verifyNotes` 带出，对应槽仍是未完成、照进分母，摘要里写「待核对：X，下次执行再查」。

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
| 再漫画 | 网页登录（手机版 `m.zaimanhua.com/pages/user/user-login`） | 网页登录 | 照上游 `1045d7f`：手机版登录页，账号密码 / 手机验证码都在这一页完成；读 `lginfo` / `addinfo` / `token` 里任一（都是同一枚 Bearer JWT），uid 与昵称再用 `userInfo/get` 查一次；不判「重复登录」，凭据齐了但解析不出 uid 就继续等 |
| vivo社区 | 网页登录（`vivo` 通行证授权页） | 网页登录 | 照上游：停 `passport.vivo.com.cn/v3/web/login/authorize?client_id=10&response_type=code&redirect_uri=…/newbbs/`，带 `redirect_uri` 才会跳回社区、社区会话才落得下来；读 `refresh_token`（HttpOnly）或 `BBS-CSRF-TOKEN`，uid 与昵称再用 `auth/auth` 查一次；登录页在手机 UA 下排版溢出，用桌面 UA 打开 |
| 百度网盘 | 网页登录（同一套百度通行证）+ 无扫码入口 | 网页登录 | 和贴吧共用 `BDUSS`：停百度登录页读回后立即存账号；三条通道（成长值签到 / 每日答题 / 积分签到）按业务码与会员身份接口判资格 |
| 起点读书 | 粘贴凭据（`QDInfo` / `SDKSign` / `ywkey` / `ywguid`，无网页可登） | 粘贴凭据 | 从抓包整段粘贴（cURL / 请求头 / 单行 Cookie 都行），App 自己拆出四项；每次签到用 3DES 现算 `QDInfo` 与 `SDKSign`，只换时间戳 |
| WorkBuddy | 插件授权（申请 `state` → 网页点授权 → 自动带回令牌） | 插件授权 | 照上游 `WorkBuddyLoginScreen`：先申请一次性 `state` 再打开授权页，轮询拿 `accessToken` / `refreshToken` / `domain`，再查 `uid` / `nickname`；不发 Cookie |
| OPPO商城 | 网页登录（`id.oppo.com` 欢太账号登录页） | 网页登录 | 照上游 `PlatformAuthenticator.kt`：停 `id.oppo.com/v3/auth/login?callback=…/bp/b371ce270f7509f0`，读 `hd.opposhop.cn` / `id.oppo.com` / `msec.opposhop.cn` 三域 Cookie；凭据判定只看主域 `hd.opposhop.cn`（`id.oppo.com` 未登录也发匿名 Cookie）；桌面 UA + 1200px 桌面视口（改写 viewport meta + `navigator.userAgentData`）；uid 与昵称由 `member/check` 解析 |
