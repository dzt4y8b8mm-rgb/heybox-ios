import SwiftUI

/// 「记录」页：按天列出每个账号四个任务的完成情况。
struct RecordView: View {

    @EnvironmentObject private var state: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var records: [DayRecord] = []

    var body: some View {
        NavigationStack {
            List {
                if records.isEmpty {
                    emptyState
                } else {
                    Section {
                        ForEach(records) { record in
                            row(record)
                        }
                    } header: {
                        Text("最近 \(records.count) 天")
                    } footer: {
                        Text("同一天多次执行会合并成一条，只记完成情况，不记录账号密码。")
                    }
                }
            }
            .navigationTitle("记录")
            .onAppear { records = RecordStore.all() }
            .onChange(of: state.recordVersion) { _ in
                records = RecordStore.all()
            }
            .onChange(of: scenePhase) { phase in
                // 快捷指令在后台跑完也会落记录，回到前台时重新读一次。
                if phase == .active { records = RecordStore.all() }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("还没有记录").font(.headline)
            Text("回到「今天」页点一次一键签到，这里就会有当天四个任务的结果。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .listRowBackground(Color.clear)
    }

    private func row(_ record: DayRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(record.day)
                    .font(.subheadline.weight(.semibold))
                Text(record.account == "-1" ? "未登录" : "ID \(record.account)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(record.doneCount)/\(TaskKind.allCases.count)")
                    .font(.caption.bold())
                    .foregroundStyle(record.allDone ? .green : .orange)
            }

            HStack(spacing: 6) {
                ForEach(TaskKind.allCases) { kind in
                    badge(kind.title, done: record.done(kind))
                }
            }

            if record.coin != 0 || record.exp != 0 || record.streak != 0 {
                HStack(spacing: 10) {
                    if record.coin != 0 { tag("+\(record.coin) H 币", .orange) }
                    if record.exp != 0 { tag("+\(record.exp) 经验", .blue) }
                    if record.streak != 0 { tag("连签 \(record.streak) 天", .green) }
                }
            }

            if !record.message.isEmpty {
                Text(record.message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private func badge(_ title: String, done: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 10, weight: .bold))
            Text(title)
                .font(.system(size: 10))
        }
        .foregroundStyle(done ? .green : .secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background((done ? Color.green : Color.secondary).opacity(0.12))
        .clipShape(Capsule())
    }

    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }
}
