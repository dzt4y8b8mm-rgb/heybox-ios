import SwiftUI

@main
struct HeyboxCheckinApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}

/// 全局状态：主页的四个任务状态 + 记录页的刷新信号。
@MainActor
final class AppState: ObservableObject {
    @Published var statuses: [TaskKind: TaskStatus] = [:]
    @Published var notes: [TaskKind: String] = [:]
    @Published var running = false
    @Published var message: String?
    @Published var isError = false
    @Published var recordVersion = 0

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
    @State private var signedIn = SessionStore.hasSession

    var body: some View {
        TabView {
            TodayView(signedIn: $signedIn)
                .tabItem { Label("今天", systemImage: "checkmark.seal.fill") }

            RecordView()
                .tabItem { Label("记录", systemImage: "list.bullet.rectangle") }
        }
        .environmentObject(state)
        .tint(.orange)
    }
}
