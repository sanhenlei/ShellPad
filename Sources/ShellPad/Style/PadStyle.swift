import SwiftUI

/// 设计令牌：ApexTerm ApexStyle 的轻量等价物（系统语义色，自动适配明暗主题）
enum PadStyle {
    /// 基础网格：16pt
    static let s4: CGFloat = 16

    static var surface: Color { Color(nsColor: .windowBackgroundColor) }
    static var subtleSurface: Color { Color(nsColor: .quaternaryLabelColor).opacity(0.12) }
    static var primary: Color { Color(nsColor: .labelColor) }
    static var secondary: Color { Color(nsColor: .secondaryLabelColor) }
    static var accent: Color { .accentColor }
    static var success: Color { Color(nsColor: .systemGreen) }
    static var warning: Color { Color(nsColor: .systemYellow) }
    static var error: Color { Color(nsColor: .systemRed) }
    static var border: Color { Color(nsColor: .separatorColor) }
    static var selection: Color { .accentColor }

    static let springSnappy = Animation.spring(response: 0.28, dampingFraction: 0.82)
    static let springSmooth = Animation.spring(response: 0.4, dampingFraction: 0.9)
    static let hoverTransition = Animation.easeOut(duration: 0.12)
}

/// 图标按钮（带悬浮底与帮助提示）
struct PadIconButton: View {
    let icon: String
    let label: String
    var size: CGFloat = 26
    var iconSize: CGFloat = 12
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(hovered ? PadStyle.primary : PadStyle.secondary)
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(hovered ? PadStyle.primary.opacity(0.08) : PadStyle.subtleSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(PadStyle.border.opacity(0.5), lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(label)
    }
}

/// 小型文字操作按钮
struct PadActionButton: View {
    let title: String
    var icon: String? = nil
    let tint: Color
    let action: () -> Void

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
            .padding(.vertical, 3)
            .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(tint.opacity(0.35), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }
}
