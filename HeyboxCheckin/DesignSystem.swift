import SwiftUI

/// 视觉系统（规则写在仓库根 DESIGN.md）。
/// 三条硬规则：全 App 只有一个强调色；绿色只表示「已经做完」；可读文字不小于 12pt。
enum Palette {
    /// 主操作与品牌色。除此之外界面只用系统中性色。
    static let accent = Color(red: 0.87, green: 0.55, blue: 0.22)
    /// 完成态专用，绝不做装饰、绝不用来表示「在线」「可用」。
    static let success = Color.green
}

/// 间距阶梯：所有 padding / spacing 都从这里取，避免全篇同一个数字。
enum Space {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 24
    static let xl: CGFloat = 32
}

/// 分组标题：13pt、中等字重、次级墨色、句首大写。
/// 不做全大写间距、不做小标签，那是模板感最重的一处。
struct GroupLabel: View {
    private let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 一屏只放一个的实心主按钮：44pt 高、强调色、白字。
struct PrimaryButton: View {
    private let title: String
    private let enabled: Bool
    private let action: () -> Void

    init(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Palette.accent.opacity(enabled ? 1 : 0.35))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// 次要操作只有这一种样式：中性底、主墨色字，同样 44pt 高。
struct SecondaryButton: View {
    private let title: String
    private let enabled: Bool
    private let action: () -> Void

    init(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.enabled = enabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Color(.tertiarySystemFill))
                .foregroundStyle(enabled ? Color.primary : Color.secondary)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// 空态：一句结论、一句怎么开始、一个能直接点的下一步。
/// 只留灰字不给入口，是这套界面最常被吐槽的地方。
struct EmptyStateCard: View {
    private let icon: String
    private let title: String
    private let message: String
    private let actionTitle: String?
    private let action: (() -> Void)?

    /// 只说明情况，没有下一步（少见）。
    init(icon: String, title: String, message: String) {
        self.icon = icon
        self.title = title
        self.message = message
        self.actionTitle = nil
        self.action = nil
    }

    /// 说明情况 + 一个能直接点的下一步。
    init(icon: String,
         title: String,
         message: String,
         actionTitle: String,
         action: @escaping () -> Void) {
        self.icon = icon
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        VStack(spacing: Space.sm) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(.secondary)

            Text(title)
                .font(.headline)

            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.accent)
                    .controlSize(.large)
                    .padding(.top, Space.xxs)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.xl)
        .padding(.horizontal, Space.md)
    }
}
