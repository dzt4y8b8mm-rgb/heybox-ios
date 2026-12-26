import SwiftUI

/// 夸克网盘的抓包教程页。
///
/// 这一页单独放，是因为「怎么抓到那条链接」是这个平台唯一真正的门槛：
/// 二维码、手机号、网页登录都没用，用户必须自己抓一次。写在这一页比塞进粘贴框上面清楚。
///
/// 内容按 iOS 手机抓包（Stream / Thor）为主，电脑代理为辅。不同抓包 App 的措辞会不一样，
/// 所以每步只写「要做成什么」，不写死按钮位置。
struct QuarkCaptureGuideView: View {

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    intro
                    phoneSection
                    computerSection
                    filterSection
                    pickSection
                    caveatSection
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("夸克签到 · 抓包教程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("知道了") { dismiss() }
                }
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("要抓的是什么")
                .font(.headline)
            Text("夸克 App 里点「签到」时，它会发一条请求到 drive-m.quark.cn，路径里带 capacity/growth。这条请求的完整链接（含 kps、sign、vcode 这几个参数）就是盒签每天签到要用的凭据。抓一次能用很久，不是每天抓。")
                .font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var phoneSection: some View {
        section(title: "办法一：手机上抓（推荐，不用电脑）", steps: [
            "App Store 搜 Stream 或 Thor，装好后打开它，点「开始抓包」。",
            "第一次会要求装描述文件：按提示去「设置」里安装，再到「设置 → 通用 → 关于本机 → 证书信任设置」把它的证书开关打开。",
            "回到 Stream 确认抓包已经在跑，然后切到夸克 App。",
            "在夸克 App 里进「网盘」，找到「每日领空间 / 签到」，点一下签到（签没签上都点一次，请求会发出去）。",
            "切回 Stream，在抓包列表里搜索 drive-m.quark.cn，找到路径里带 capacity/growth 的那条。",
            "点开它，复制完整链接（一般是「复制 URL / 拷贝链接」）。",
        ], footer: "不同抓包 App 的按钮叫法不一样，认准两件事就行：域名 drive-m.quark.cn、路径里有 capacity/growth。")
    }

    private var computerSection: some View {
        section(title: "办法二：电脑代理抓（手机抓不到时用）", steps: [
            "电脑装 Proxyman（Windows / macOS 都有）或 Charles，开启代理，记下端口（一般是 9090 / 8888）。",
            "手机和电脑连同一个 Wi-Fi，手机 Wi-Fi 设置里把 HTTP 代理指到电脑的 IP 和那个端口。",
            "手机浏览器打开代理工具的证书说明页，下载并安装证书，同样去「证书信任设置」里打开信任。",
            "然后照办法一的第 4–6 步：在夸克 App 点一次签到，回电脑的抓包列表里找 drive-m.quark.cn 的 growth 请求，右键复制 URL。",
        ], footer: "电脑上看到的列表更大，请求也好找；抓完记得把手机 Wi-Fi 代理关掉，不然会一直走电脑。")
    }

    /// 用户在 Stream 里通常一次看到几十上百条，这一节讲怎么一眼筛出那条。
    private var filterSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("列表里几十条，怎么挑出对的那一条")
                .font(.headline)
            bullet("先按域名筛：只留 drive-m.quark.cn。别的域名（img / cdn / api / report）一律不管。")
            bullet("再按路径筛：路径里要有 capacity/growth。")
            bullet("认请求名：growth/info（GET，查状态）或 growth/sign（POST，签到）。这两条都能用。")
            bullet("最后对参数：链接里必须同时出现 kps=、sign=、vcode=。少一个就不行。")
            Text("这些不用选：")
                .font(.footnote.weight(.semibold))
                .padding(.top, 2)
            bullet("路径里带 act/growth/reward 的——那是活动页，参数不一样。")
            bullet("report / track / log / beacon 这类上报请求——和签到无关。")
            bullet("域名是 drive-pc.quark.cn 的——桌面端的请求，不带这三件套。")
            Text("实在分不清也没关系：把这段里所有请求整段复制粘进来，盒签会自己挑出能用的那几条，多于一条时列出来让你选。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardStyle.background)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("·")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.footnote)
        }
    }

    private var pickSection: some View {
        section(title: "粘回来以后会发生什么", steps: [
            "盒签会先拿这串参数调一次「查签到状态」的接口，能读到你的成长信息就说明参数有效，账号直接加上。",
            "读不到会弹窗说「参数失效」，让你重新抓一次——不会留下一条签不动的空账号。",
        ], footer: nil)
    }

    private var caveatSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("抓不到怎么办")
                .font(.headline)
            Text("如果抓包工具里压根看不到 drive-m.quark.cn 的明文请求（只有加密流量、或者一直转圈），说明夸克开了证书固定，这条路走不通——那就别在这个平台上耗时间，直接跳过，其它十二个平台照常用。")
                .font(.footnote)
            Text("这条链接里带着你的账号凭据，别发到群里或截图发人。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section(title: String, steps: [String], footer: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, text in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(index + 1).")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(text)
                        .font(.footnote)
                }
            }
            if let footer {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardStyle.background)
    }
}
