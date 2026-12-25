import WidgetKit
import SwiftUI
import ActivityKit

@main
struct HeyboxWidgetBundle: WidgetBundle {
    var body: some Widget {
        MissedLiveActivity()
    }
}

/// 灵动岛展开、锁屏卡片上共用的「一个账号一个点」。
struct AccountDots: View {
    let done: Int
    let total: Int
    var accent: Color

    /// 最多画 14 个点，再多就按比例折算，免得撑破一行。
    private var shown: Int { min(max(total, 1), 14) }

    private var lit: Int {
        guard total > 0 else { return 0 }
        if total <= shown { return done }
        return Int((Double(done) / Double(total) * Double(shown)).rounded())
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<shown, id: \.self) { index in
                Circle()
                    .fill(index < lit ? accent : Color.white.opacity(0.20))
                    .frame(width: 7, height: 7)
            }
            Spacer(minLength: 6)
            Text("\(done)/\(total)")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
        }
    }
}

/// 锁屏 / 灵动岛上的「未签到」实时活动。
struct MissedLiveActivity: Widget {

    private let accent = Color(red: 0.94, green: 0.55, blue: 0.20)

    /// 没有未完成项时也要给一行文案，避免锁屏一片空白。
    private func lines(_ context: ActivityViewContext<MissedActivityAttributes>, limit: Int) -> [String] {
        context.state.items.isEmpty ? ["全部签到完成"] : Array(context.state.items.prefix(limit))
    }

    private func doneCount(_ context: ActivityViewContext<MissedActivityAttributes>) -> Int {
        max(0, context.attributes.accountCount - context.state.remaining)
    }

    /// 已完成比例：总账号数减掉未完成数。
    private func progressValue(_ context: ActivityViewContext<MissedActivityAttributes>) -> Double {
        let total = max(context.attributes.accountCount, 1)
        let done = max(0, total - context.state.remaining)
        return min(1, Double(done) / Double(total))
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MissedActivityAttributes.self) { context in
            // MARK: 锁屏卡片
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(accent)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("盒签")
                            .font(.subheadline.weight(.semibold))
                        Text("今日签到")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 6)

                    Text(context.state.remaining == 0 ? "全部完成" : "还差 \(context.state.remaining) 个")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(context.state.remaining == 0 ? Color.green : accent)
                }

                AccountDots(done: doneCount(context),
                            total: max(context.attributes.accountCount, 1),
                            accent: accent)

                ProgressView(value: progressValue(context))
                    .progressViewStyle(.linear)
                    .tint(accent)

                ForEach(Array(lines(context, limit: 2).enumerated()), id: \.offset) { _, item in
                    Text(item)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.system(size: 9))
                    Text(context.state.updatedAt, style: .time)
                        .font(.system(size: 10))
                    Spacer()
                    Text("打开盒签可下拉刷新")
                        .font(.system(size: 10))
                }
                .foregroundStyle(.tertiary)
            }
            // HIG：锁屏 / 展开态的标准边距是 20pt，别贴边，否则圆角会切到文字。
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .activityBackgroundTint(Color.black)
            .activitySystemActionForegroundColor(.white)

        } dynamicIsland: { context in
            let done = doneCount(context)
            let total = max(context.attributes.accountCount, 1)
            let first = lines(context, limit: 1).first ?? ""

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("盒签")
                                .font(.system(size: 12, weight: .semibold))
                            Text("今日签到")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(context.state.remaining == 0 ? "全部完成" : "还差 \(context.state.remaining) 个")
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .foregroundStyle(context.state.remaining == 0 ? Color.green : accent)
                        Text("共 \(total) 个账号")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    // 这一块撑起整张卡的高度：一排进度点 + 进度条 + 一句现状。
                    // 灵动岛外框是 44pt 圆角，内容必须留同心的内边距，
                    // 否则底部那行字会正好卡进圆角里被切掉。
                    VStack(alignment: .leading, spacing: 7) {
                        AccountDots(done: done, total: total, accent: accent)

                        ProgressView(value: progressValue(context))
                            .progressViewStyle(.linear)
                            .tint(accent)

                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(first)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .layoutPriority(1)
                            Spacer(minLength: 4)
                            Text(context.state.updatedAt, style: .time)
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                                .fixedSize()
                            Text("打开盒签")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(accent)
                                .fixedSize()
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 8)
                }
            } compactLeading: {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(accent)
            } compactTrailing: {
                Text("\(context.state.remaining)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(accent)
            } minimal: {
                Text("\(context.state.remaining)")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(accent)
            }
            .keylineTint(accent)
        }
    }
}
