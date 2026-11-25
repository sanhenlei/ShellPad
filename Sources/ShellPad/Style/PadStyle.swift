import SwiftUI

/// 设计令牌：ApexTerm ApexStyle 的轻量等价物（系统语义色，自动适配明暗主题，精致层次感）
enum PadStyle {
    /// 基础网格：16pt
    static let s4: CGFloat = 16

    static var surface: Color { Color(nsColor: .windowBackgroundColor) }
    static var sidebarSurface: Color { Color(nsColor: .controlBackgroundColor).opacity(0.45) }
    static var subtleSurface: Color { Color(nsColor: .quaternaryLabelColor).opacity(0.14) }
    static var elevatedSurface: Color { Color(nsColor: .controlBackgroundColor).opacity(0.75) }
    static var primary: Color { Color(nsColor: .labelColor) }
    static var secondary: Color { Color(nsColor: .secondaryLabelColor) }
    static var tertiary: Color { Color(nsColor: .tertiaryLabelColor) }
    static var accent: Color { .accentColor }
    static var success: Color { Color(nsColor: .systemGreen) }
    static var warning: Color { Color(nsColor: .systemYellow) }
    static var error: Color { Color(nsColor: .systemRed) }
    static var border: Color { Color(nsColor: .separatorColor) }
    static var selection: Color { .accentColor }

    static let springSnappy = Animation.spring(response: 0.26, dampingFraction: 0.84)
    static let springSmooth = Animation.spring(response: 0.38, dampingFraction: 0.9)
    static let hoverTransition = Animation.easeOut(duration: 0.12)
}

/// 图标按钮（带精致悬浮态、边框高光与帮助提示）
struct PadIconButton: View {
    let icon: String
    let label: String
    var size: CGFloat = 26
    var iconSize: CGFloat = 12
    var isActive: Bool = false
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? PadStyle.accent : (hovered ? PadStyle.primary : PadStyle.secondary))
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            isActive
                                ? PadStyle.accent.opacity(0.14)
                                : (hovered ? PadStyle.primary.opacity(0.08) : PadStyle.subtleSurface)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(
                            isActive ? PadStyle.accent.opacity(0.45) : PadStyle.border.opacity(hovered ? 0.7 : 0.45),
                            lineWidth: 0.75
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(PadStyle.hoverTransition) { hovered = hovering }
        }
        .help(label)
    }
}

/// 小型文字操作按钮
struct PadActionButton: View {
    let title: String
    var icon: String? = nil
    let tint: Color
    let action: () -> Void

    @State private var hovered = false

    init(_ title: String, icon: String? = nil, tint: Color, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 9, weight: .semibold))
                }
                Text(title).font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                tint.opacity(hovered ? 0.18 : 0.10),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(tint.opacity(hovered ? 0.55 : 0.35), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(PadStyle.hoverTransition) { hovered = hovering }
        }
    }
}
