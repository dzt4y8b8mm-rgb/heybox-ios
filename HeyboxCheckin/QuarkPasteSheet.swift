import SwiftUI

/// 夸克网盘的「登录」：粘一次抓包链接。
///
/// 夸克的签到接口要 App 抓包 URL 里的 `kps` / `sign` / `vcode`，网页登录拿不到这组参数，
/// 所以这里不做网页、不扫码，只做一件事：把整条 URL 贴进来，当场调 `growth/info` 验一遍。
/// 验过就算加上了；验不过就说清楚原因，别让人以为加成功了、第二天签到才发现是死的。
struct QuarkPasteSheet: View {

    let onSuccess: ([String: String], String?) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var text = ""
    @State private var busy = false
    @State private var errorText: String?
    @State private var message: String?
    @State private var showGuide = false
    /// 粘进来的一段文本里识别出的候选链接（多于一条时让用户挑）。
    @State private var candidates: [(link: String, params: [String: String])] = []
    @State private var pickedLink: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("粘一次夸克签到链接")
                        .font(.headline)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("夸克从 2026 年 11 月起不再接受网页登录态签到（手机号、网页、扫码都一样），只剩 App 里的设备签名这一条路。所以这一步要抓一次包。")
                        Text("直接用手机抓（不用电脑）")
                            .font(.footnote.weight(.semibold))
                            .padding(.top, 2)
                        step(1, "App Store 搜 Stream（或 Thor）装上，打开它点「开始抓包」，按提示装好描述文件并信任证书。")
                        step(2, "切到夸克 App，进「网盘」→ 每日领空间 / 签到，点一下签到。")
                        step(3, "回到 Stream，搜 drive-m.quark.cn，点开 growth 那条请求，复制完整链接。")
                        step(4, "把链接整条粘到下面，它会当场告诉你能不能签。")
                        Text("嫌 Stream 麻烦也可以用电脑：电脑装 Proxyman / Charles，手机 Wi-Fi 代理指到电脑，手机上装并信任它的证书，后面第 2–4 步一样。")
                        Text("不会抓包也没关系：这个平台先跳过，其它十二个平台照常用。")
                            .foregroundStyle(.secondary)
                    }
                    .font(.footnote)

                    TextEditor(text: $text)
                        .font(.system(.footnote, design: .monospaced))
                        .frame(minHeight: 140)
                        .padding(8)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

                    if candidates.count > 1 {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("这段里找到 \(candidates.count) 条能用的，选一条")
                                .font(.footnote.weight(.semibold))
                            ForEach(candidates, id: \.link) { item in
                                Button {
                                    pickedLink = item.link
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: pickedLink == item.link ? "largecircle.fill.circle" : "circle")
                                            .foregroundStyle(pickedLink == item.link ? Color.accentColor : Color.secondary)
                                        Text(QuarkDriver.linkTag(item.link, params: item.params))
                                            .font(.footnote)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 0)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    SecondaryButton("不会抓包？看抓包教程") {
                        showGuide = true
                    }

                    PrimaryButton(busy ? "正在校验…" : "校验并添加") {
                        Task { await submit() }
                    }
                    .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let message {
                        Text(message)
                            .font(.footnote)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    Text("那条链接里带着你的账号凭据，别发给别人；哪天失效了，回来重新抓一次就行（一般能用很久，不用天天抓）。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("夸克网盘 · 粘贴参数")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onChange(of: text) { _ in
                refreshCandidates()
            }
            .sheet(isPresented: $showGuide) {
                QuarkCaptureGuideView()
            }
            .errorAlert($errorText)
        }
    }

    /// 步骤行：「1.」用等宽数字、正文换行缩进对齐。
    private func step(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("\(index).")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Text(text)
        }
    }

    /// 重新扫一遍粘贴内容：只有一条就直接用，多条就等用户挑。
    private func refreshCandidates() {
        let found = QuarkDriver.candidateLinks(in: text)
        candidates = found
        if found.count == 1 {
            pickedLink = found[0].link
        } else if let pickedLink, !found.contains(where: { $0.link == pickedLink }) {
            self.pickedLink = nil
        }
    }

    /// 从粘贴内容里定出要用的参数：优先用识别到的候选，识别不到才退回整段解析。
    private func resolvedParams() -> [String: String]? {
        let found = candidates.isEmpty ? QuarkDriver.candidateLinks(in: text) : candidates
        if found.count == 1 { return found[0].params }
        if found.count > 1 {
            guard let pickedLink, let hit = found.first(where: { $0.link == pickedLink }) else { return nil }
            return hit.params
        }
        let plain = QuarkDriver.parseParams(text)
        return QuarkDriver.hasRequired(plain) ? plain : nil
    }

    private func submit() async {
        guard let params = resolvedParams() else {
            if candidates.count > 1 {
                errorText = "这段里有 \(candidates.count) 条能用的链接，先在下面选一条再校验"
                return
            }
            let missing = QuarkDriver.requiredKeys.filter { (QuarkDriver.parseParams(text)[$0] ?? "").isEmpty }
            errorText = "这段里没找到 \(missing.joined(separator: " / "))。"
                + "要的是域名 drive-m.quark.cn、路径里带 capacity/growth 的那条请求，不是活动页（reward）、也不是图片或上报请求。"
            return
        }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let info = try await QuarkDriver.growthInfo(params)
            let capacity = JsonText.int(info, "total_capacity") ?? 0
            let mb = capacity / 1024 / 1024
            message = mb > 0 ? "参数有效，账号总容量 \(Self.capacityText(mb))" : "参数有效"
            LogStore.info("quark", "粘贴参数校验通过")
            onSuccess(params, QuarkDriver.nickname(from: info))
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private static func capacityText(_ mb: Int64) -> String {
        if mb >= 1024 * 1024 { return String(format: "%.1f TB", Double(mb) / 1024 / 1024) }
        if mb >= 1024 { return String(format: "%.1f GB", Double(mb) / 1024) }
        return "\(mb) MB"
    }
}
