import WidgetKit
import SwiftUI
import ActivityKit

@main
struct HeyboxWidgetBundle: WidgetBundle {
    var body: some Widget {
        MissedLiveActivity()
    }
}

/// 锁屏 / 灵动岛上的「未签到」实时活动。
struct MissedLiveActivity: Widget {

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MissedActivityAttributes.self) { context in
            // MARK: 锁屏样式
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(red: 0.94, green: 0.55, blue: 0.20))
                    Text("盒签")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 6)
                    Text("还差 \(context.state.remaining) 个")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color(red: 0.94, green: 0.55, blue: 0.20))
                }

                if context.state.items.isEmpty {
                    Text("全部签到完成")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(context.state.items.prefix(3).enumerated()), id: \.offset) { _, item in
                        Text(item)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Text(context.state.updatedAt, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .activityBackgroundTint(Color.black.opacity(0.45))
            .activitySystemActionForegroundColor(.white)

        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(Color(red: 0.94, green: 0.55, blue: 0.20))
                        Text("盒签")
                            .font(.caption.weight(.semibold))
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.remaining) 个未签")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color(red: 0.94, green: 0.55, blue: 0.20))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        if context.state.items.isEmpty {
                            Text("全部签到完成").font(.caption2).foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(context.state.items.prefix(2).enumerated()), id: \.offset) { _, item in
                                Text(item)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(Color(red: 0.94, green: 0.55, blue: 0.20))
            } compactTrailing: {
                Text("\(context.state.remaining)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color(red: 0.94, green: 0.55, blue: 0.20))
            } minimal: {
                Text("\(context.state.remaining)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color(red: 0.94, green: 0.55, blue: 0.20))
            }
        }
    }
}
