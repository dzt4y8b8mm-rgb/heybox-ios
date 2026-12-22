import SwiftUI

/// 「设置」页：算法自检、任务列表调试、作者与项目信息。
struct SettingsView: View {

    @Environment(\.openURL) private var openURL

    @State private var showDiagnostics = false
    @State private var selfCheck: (passed: Int, total: Int, failures: [String])?
    @State private var showTaskDebug = false
    @State private var debugText: String?
    @State private var busy = false

    private let authorURL = URL(string: "https://github.com/huututu939")!
    private let repoURL = URL(string: "https://github.com/huututu939/heybox-checkin")!

    private var versionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "版本 \(short)（\(build)）"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DisclosureGroup("算法自检", isExpanded: $showDiagnostics) {
                        VStack(alignment: .leading, spacing: 10) {
                            Button {
                                runSelfCheck()
                            } label: {
                                HStack(spacing: 8) {
                                    if busy { ProgressView().controlSize(.mini) }
                                    Text(busy ? "运行中…" : "运行签名自检")
                                }
                            }
                            .disabled(busy)

                            if let selfCheck {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(selfCheck.passed == selfCheck.total
                                         ? "签名算法正确：\(selfCheck.passed)/\(selfCheck.total)"
                                         : "有偏差：\(selfCheck.passed)/\(selfCheck.total)")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(selfCheck.passed == selfCheck.total ? .green : .red)
                                    ForEach(selfCheck.failures.prefix(4), id: \.self) { line in
                                        Text(line).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                } header: {
                    Text("诊断")
                } footer: {
                    Text("用内置向量核对签名算法，24 组全部通过才说明请求签名没跑偏。")
                }

                Section {
                    Button {
                        Task { await loadTaskList() }
                    } label: {
                        HStack(spacing: 8) {
                            if busy { ProgressView().controlSize(.mini) }
                            Text("读取当前账号的任务列表")
                        }
                    }
                    .disabled(busy)

                    if let debugText {
                        Text(debugText)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                } header: {
                    Text("任务列表（调试）")
                } footer: {
                    Text("显示服务端返回的 task_id 和 state。分享任务靠这两个字段判断是否完成，对不上时看这里。")
                }

                Section("关于") {
                    Button {
                        openURL(authorURL)
                    } label: {
                        linkRow(icon: "person.crop.circle", title: "作者", value: "胡图图（huututu939）")
                    }

                    Button {
                        openURL(repoURL)
                    } label: {
                        linkRow(icon: "chevron.left.forwardslash.chevron.right", title: "项目", value: "heybox-checkin")
                    }
                }

                Section {
                    VStack(spacing: 6) {
                        Text("豆包 AI 生成")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(versionText)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("设置")
        }
    }

    private func linkRow(icon: String, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(.orange)
                .frame(width: 22)
            Text(title)
                .foregroundStyle(.primary)
            Spacer()
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Image(systemName: "arrow.up.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
    }

    private func runSelfCheck() {
        busy = true
        DispatchQueue.global().async {
            let result = SelfCheck.run()
            DispatchQueue.main.async {
                selfCheck = result
                busy = false
            }
        }
    }

    private func loadTaskList() async {
        guard let config = AccountStore.activeConfig() else {
            debugText = "还没有账号，请先在「账号」页登录"
            return
        }
        busy = true
        defer { busy = false }

        let client = HeyboxClient(config: config)
        do {
            let root = try await client.tasks()
            let snapshot = try TaskParser.snapshot(root, account: config.session.heyboxId)
            var lines: [String] = [
                "账号 \(config.session.heyboxId)，每日任务 \(snapshot.tasks.count) 个：",
            ]
            for task in snapshot.tasks {
                lines.append("· \(task.title)  id=\(task.id)  state=\(task.state)")
            }
            lines.append("")
            lines.append("四个任务映射：")
            for kind in TaskKind.allCases {
                let mapped = snapshot.stateOf(kind.taskId) ?? "列表里没有"
                lines.append("\(kind.title) → \(kind.taskId)：\(mapped)")
            }
            debugText = lines.joined(separator: "\n")
        } catch {
            debugText = "读取失败：\(error.localizedDescription)"
        }
    }
}
