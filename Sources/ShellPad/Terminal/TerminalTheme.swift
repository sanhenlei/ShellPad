import AppKit
import ShellPadCore

/// 终端配色主题
struct TerminalTheme: Identifiable {
    let key: String
    let title: String
    let foreground: NSColor
    let background: NSColor
    /// 16 ANSI 颜色（8 标准 + 8 亮色）
    let ansi: [NSColor]

    var id: String { key }

    /// 内置主题：跟随系统（浅）、One Dark、Solarized Dark、高对比深色
    static let builtIn: [TerminalTheme] = [
        lightTheme(key: "default", title: "浅色"),
        oneDark,
        solarizedDark,
        highContrastDark,
    ]

    static func theme(named key: String) -> TerminalTheme {
        builtIn.first { $0.key == key } ?? builtIn[0]
    }

    // MARK: - 内置配色

    private static func lightTheme(key: String, title: String) -> TerminalTheme {
        TerminalTheme(
            key: key,
            title: title,
            foreground: NSColor(calibratedWhite: 0.1, alpha: 1),
            background: .white,
            ansi: [
                NSColor(calibratedWhite: 0.0, alpha: 1),      // black
                NSColor(srgbRed: 0.80, green: 0.16, blue: 0.16, alpha: 1),
                NSColor(srgbRed: 0.10, green: 0.60, blue: 0.20, alpha: 1),
                NSColor(srgbRed: 0.70, green: 0.50, blue: 0.00, alpha: 1),
                NSColor(srgbRed: 0.10, green: 0.30, blue: 0.85, alpha: 1),
                NSColor(srgbRed: 0.60, green: 0.15, blue: 0.75, alpha: 1),
                NSColor(srgbRed: 0.10, green: 0.55, blue: 0.65, alpha: 1),
                NSColor(calibratedWhite: 0.35, alpha: 1),
                NSColor(calibratedWhite: 0.45, alpha: 1),
                NSColor(srgbRed: 0.95, green: 0.25, blue: 0.25, alpha: 1),
                NSColor(srgbRed: 0.20, green: 0.75, blue: 0.30, alpha: 1),
                NSColor(srgbRed: 0.90, green: 0.70, blue: 0.10, alpha: 1),
                NSColor(srgbRed: 0.30, green: 0.50, blue: 1.00, alpha: 1),
                NSColor(srgbRed: 0.80, green: 0.30, blue: 0.90, alpha: 1),
                NSColor(srgbRed: 0.20, green: 0.70, blue: 0.80, alpha: 1),
                NSColor(calibratedWhite: 0.1, alpha: 1),
            ]
        )
    }

    private static let oneDark = TerminalTheme(
        key: "one-dark",
        title: "One Dark",
        foreground: NSColor(srgbRed: 0.67, green: 0.70, blue: 0.75, alpha: 1),
        background: NSColor(srgbRed: 0.157, green: 0.173, blue: 0.204, alpha: 1),
        ansi: [
            NSColor(srgbRed: 0.22, green: 0.24, blue: 0.28, alpha: 1),
            NSColor(srgbRed: 0.91, green: 0.40, blue: 0.42, alpha: 1),
            NSColor(srgbRed: 0.77, green: 0.79, blue: 0.39, alpha: 1),
            NSColor(srgbRed: 0.96, green: 0.78, blue: 0.47, alpha: 1),
            NSColor(srgbRed: 0.44, green: 0.65, blue: 0.96, alpha: 1),
            NSColor(srgbRed: 0.72, green: 0.52, blue: 0.96, alpha: 1),
            NSColor(srgbRed: 0.43, green: 0.77, blue: 0.80, alpha: 1),
            NSColor(srgbRed: 0.67, green: 0.70, blue: 0.75, alpha: 1),
            NSColor(srgbRed: 0.36, green: 0.38, blue: 0.43, alpha: 1),
            NSColor(srgbRed: 0.94, green: 0.50, blue: 0.51, alpha: 1),
            NSColor(srgbRed: 0.83, green: 0.85, blue: 0.48, alpha: 1),
            NSColor(srgbRed: 0.98, green: 0.84, blue: 0.55, alpha: 1),
            NSColor(srgbRed: 0.53, green: 0.72, blue: 0.99, alpha: 1),
            NSColor(srgbRed: 0.80, green: 0.61, blue: 0.99, alpha: 1),
            NSColor(srgbRed: 0.53, green: 0.83, blue: 0.87, alpha: 1),
            NSColor(srgbRed: 0.85, green: 0.87, blue: 0.91, alpha: 1),
        ]
    )

    private static let solarizedDark = TerminalTheme(
        key: "solarized-dark",
        title: "Solarized Dark",
        foreground: NSColor(srgbRed: 0.396, green: 0.482, blue: 0.514, alpha: 1),   // base0 #839496
        background: NSColor(srgbRed: 0.000, green: 0.168, blue: 0.212, alpha: 1),   // base03 #002b36
        ansi: [
            NSColor(srgbRed: 0.027, green: 0.212, blue: 0.259, alpha: 1),  // base02
            NSColor(srgbRed: 0.867, green: 0.212, blue: 0.180, alpha: 1),  // red
            NSColor(srgbRed: 0.522, green: 0.600, blue: 0.000, alpha: 1),  // green
            NSColor(srgbRed: 0.709, green: 0.537, blue: 0.000, alpha: 1),  // yellow
            NSColor(srgbRed: 0.149, green: 0.545, blue: 0.824, alpha: 1),  // blue
            NSColor(srgbRed: 0.827, green: 0.212, blue: 0.510, alpha: 1),  // magenta
            NSColor(srgbRed: 0.164, green: 0.631, blue: 0.596, alpha: 1),  // cyan
            NSColor(srgbRed: 0.933, green: 0.910, blue: 0.835, alpha: 1),  // base2
            NSColor(srgbRed: 0.000, green: 0.168, blue: 0.212, alpha: 1),  // base03
            NSColor(srgbRed: 0.867, green: 0.212, blue: 0.180, alpha: 1),
            NSColor(srgbRed: 0.522, green: 0.600, blue: 0.000, alpha: 1),
            NSColor(srgbRed: 0.709, green: 0.537, blue: 0.000, alpha: 1),
            NSColor(srgbRed: 0.149, green: 0.545, blue: 0.824, alpha: 1),
            NSColor(srgbRed: 0.827, green: 0.212, blue: 0.510, alpha: 1),
            NSColor(srgbRed: 0.164, green: 0.631, blue: 0.596, alpha: 1),
            NSColor(srgbRed: 0.396, green: 0.482, blue: 0.514, alpha: 1),  // base0
        ]
    )

    private static let highContrastDark = TerminalTheme(
        key: "contrast-dark",
        title: "高对比深色",
        foreground: .white,
        background: .black,
        ansi: [
            NSColor(calibratedWhite: 0.25, alpha: 1),
            NSColor(srgbRed: 1.0, green: 0.0, blue: 0.0, alpha: 1),
            NSColor(srgbRed: 0.0, green: 1.0, blue: 0.0, alpha: 1),
            NSColor(srgbRed: 1.0, green: 1.0, blue: 0.0, alpha: 1),
            NSColor(srgbRed: 0.3, green: 0.5, blue: 1.0, alpha: 1),
            NSColor(srgbRed: 1.0, green: 0.3, blue: 1.0, alpha: 1),
            NSColor(srgbRed: 0.0, green: 1.0, blue: 1.0, alpha: 1),
            NSColor(calibratedWhite: 0.8, alpha: 1),
            NSColor(calibratedWhite: 0.5, alpha: 1),
            NSColor(srgbRed: 1.0, green: 0.3, blue: 0.3, alpha: 1),
            NSColor(srgbRed: 0.3, green: 1.0, blue: 0.3, alpha: 1),
            NSColor(srgbRed: 1.0, green: 1.0, blue: 0.3, alpha: 1),
            NSColor(srgbRed: 0.5, green: 0.7, blue: 1.0, alpha: 1),
            NSColor(srgbRed: 1.0, green: 0.5, blue: 1.0, alpha: 1),
            NSColor(srgbRed: 0.3, green: 1.0, blue: 1.0, alpha: 1),
            .white,
        ]
    )
}
