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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("把夸克 App 里抓到的签到链接整条粘进来")
                        .font(.headline)

                    Text("形如 https://drive-m.quark.cn/1/clouddrive/act/growth/reward?...&kps=…&sign=…&vcode=… 的一段都行；粘 URL、或者只粘 kps=…&sign=…&vcode=… 这一截也认。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    TextEditor(text: $text)
                        .font(.system(.footnote, design: .monospaced))
                        .frame(minHeight: 140)
                        .padding(8)
                        .background(Color(.secondarySystemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)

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

                    Text("这组参数是账号凭据，别发给别人；失效了回来重新抓一次就行。")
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
            .errorAlert($errorText)
        }
    }

    private func submit() async {
        let params = QuarkDriver.parseParams(text)
        guard QuarkDriver.hasRequired(params) else {
            let missing = QuarkDriver.requiredKeys.filter { (params[$0] ?? "").isEmpty }
            errorText = "这段里没找到 \(missing.joined(separator: " / "))，整条签到链接再粘一次试试"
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
