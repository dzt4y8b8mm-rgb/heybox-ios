import SwiftUI

@main
struct HeyboxCheckinApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {

    @StateObject private var login = LoginFlow()

    @State private var phone = ""
    @State private var code = ""
    @State private var busy = false
    @State private var message: String?
    @State private var isError = false
    @State private var signedIn = SessionStore.hasSession
    @State private var showDiagnostics = false

    @State private var selfCheck: (passed: Int, total: Int, failures: [String])?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    header

                    if signedIn {
                        signedInSection
                    } else {
                        loginSection
                    }

                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(isError ? .red : .green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }

                    diagnosticsSection

                    Text("每日定时请在「快捷指令 → 自动化」里加一条个人自动化，动作选「小黑盒签到」。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(20)
            }
            .navigationTitle("盒签")
        }
    }

    // MARK: - 区块

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 48))
                .foregroundStyle(.orange)
            Text("小黑盒每日签到")
                .font(.headline)
            Text(signedIn ? "已登录" : "未登录")
                .font(.caption)
                .foregroundStyle(signedIn ? .green : .secondary)
        }
        .padding(.top, 8)
    }

    private var loginSection: some View {
        VStack(spacing: 12) {
            TextField("手机号", text: $phone)
                .keyboardType(.numberPad)
                .textContentType(.telephoneNumber)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            Button {
                Task { await requestCode() }
            } label: {
                actionLabel("获取验证码")
            }
            .disabled(busy)

            TextField("短信验证码", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .padding(12)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            Button {
                Task { await verify() }
            } label: {
                actionLabel("登录")
            }
            .disabled(busy)
        }
    }

    private var signedInSection: some View {
        VStack(spacing: 12) {
            Button {
                Task { await runCheckin() }
            } label: {
                actionLabel("一键签到")
            }
            .disabled(busy)

            Button(role: .destructive) {
                SessionStore.clear()
                signedIn = false
                message = "已退出登录"
                isError = false
            } label: {
                Text("退出登录")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
        }
    }

    private var diagnosticsSection: some View {
        DisclosureGroup("算法自检", isExpanded: $showDiagnostics) {
            VStack(spacing: 10) {
                Button {
                    runSelfCheck()
                } label: {
                    actionLabel("运行签名自检")
                }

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
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 8)
        }
        .font(.footnote)
    }

    private func actionLabel(_ title: String) -> some View {
        HStack {
            if busy { ProgressView().tint(.white) }
            Text(title).bold()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .background(Color.orange)
        .foregroundStyle(.white)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 动作

    private func requestCode() async {
        busy = true
        message = "正在准备设备指纹，首次需要十几秒…"
        isError = false
        defer { busy = false }
        do {
            message = try await login.requestCode(rawPhone: phone)
        } catch {
            message = error.localizedDescription
            isError = true
        }
    }

    private func verify() async {
        busy = true
        defer { busy = false }
        do {
            _ = try await login.verify(code: code)
            signedIn = true
            message = "登录成功"
            isError = false
            code = ""
        } catch {
            message = error.localizedDescription
            isError = true
        }
    }

    private func runCheckin() async {
        busy = true
        message = "签到中…"
        isError = false
        defer { busy = false }
        let outcome = await CheckinService.run()
        message = outcome.message
        isError = !outcome.ok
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
}
