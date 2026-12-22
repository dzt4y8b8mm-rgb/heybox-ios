import SwiftUI

@main
struct HeyboxCheckinApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// 全局状态：主页的四个任务状态 + 跨页刷新信号。
@MainActor
final class AppState: ObservableObject {
    @Published var statuses: [TaskKind: TaskStatus] = [:]
    @Published var notes: [TaskKind: String] = [:]
    @Published var running = false
    @Published var message: String?
    @Published var isError = false
    /// 记录页刷新信号
    @Published var recordVersion = 0
    /// 账号页 / 今天页刷新信号（新增、删除、切换账号后自增）
    @Published var accountVersion = 0
    /// 各账号的在线状态，key 是 heybox_id
    @Published var accountStatus: [String: AccountStatus] = [:]

    func reset() {
        statuses = [:]
        notes = [:]
        message = nil
        isError = false
    }

    func apply(_ step: CheckinStep) {
        statuses[step.kind] = step.status
        if !step.note.isEmpty { notes[step.kind] = step.note }
    }
}

struct RootView: View {

    @StateObject private var state = AppState()

    var body: some View {
        TabView {
            TodayView()
                .tabItem { Label("今天", systemImage: "checkmark.seal.fill") }

            RecordView()
                .tabItem { Label("记录", systemImage: "list.bullet.rectangle") }

            AccountView()
                .tabItem { Label("账号", systemImage: "person.crop.circle") }

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .environmentObject(state)
        .tint(.orange)
    }
}
