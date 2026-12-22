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
    @State private var result: (passed: Int, total: Int, failures: [String])?
    @State private var checking = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Image(systemName: "checkmark.seal")
                    .font(.system(size: 56))
                    .foregroundStyle(.orange)

                Text("盒签 iOS")
                    .font(.title2.bold())
                Text("小黑盒每日签到 · 移植版")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Button {
                    checking = true
                    DispatchQueue.global().async {
                        let r = SelfCheck.run()
                        DispatchQueue.main.async {
                            result = r
                            checking = false
                        }
                    }
                } label: {
                    HStack {
                        if checking { ProgressView().tint(.white) }
                        Text(checking ? "自检中…" : "运行算法自检")
                            .bold()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.orange)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .disabled(checking)

                if let result {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(result.passed == result.total
                             ? "签名算法正确：\(result.passed)/\(result.total)"
                             : "有偏差：\(result.passed)/\(result.total)")
                            .font(.headline)
                            .foregroundStyle(result.passed == result.total ? .green : .red)
                        ForEach(result.failures.prefix(5), id: \.self) { f in
                            Text(f).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                Spacer()
            }
            .padding(24)
            .navigationTitle("诊断")
        }
    }
}
