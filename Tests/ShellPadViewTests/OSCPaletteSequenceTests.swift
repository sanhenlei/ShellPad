import ShellPadCore
import XCTest
@testable import ShellPad

/// OSC 调色板注入序列生成器的逻辑回归测试
///
/// 背景：浅色主题下 SwiftTerm 实时渲染路径不完全采用 installColors 写入的调色板，
/// SGR 彩色文字被渲染成白色（白底白字不可见）。修复：applyColors 通过
/// oscPaletteSequence 生成 OSC 4/10/11 序列并经解析器路径注入。
@MainActor
final class OSCPaletteSequenceTests: XCTestCase {

    func testSequenceContainsOSC10and11andAll16Colors() {
        let theme = TerminalTheme.theme(named: "default")
        let sequence = TerminalController.oscPaletteSequence(for: theme)

        // OSC 10（默认前景）与 OSC 11（默认背景）
        XCTAssertTrue(sequence.hasPrefix("\u{1b}]10;#"), "应以 OSC 10（前景色）开头")
        XCTAssertTrue(sequence.contains("\u{1b}]11;#"), "应包含 OSC 11（背景色）")

        // OSC 4 覆盖全部 16 个调色板索引
        for index in 0...15 {
            XCTAssertTrue(sequence.contains("\u{1b}]4;\(index);#"), "缺少 OSC 4 索引 \(index)")
        }
        XCTAssertFalse(sequence.contains("\u{1b}]4;16;#"), "不应超出 16 色")

        // 每条 OSC 均以 ST（ESC \）结束
        let parts = sequence.components(separatedBy: "\u{1b}\\")
        XCTAssertEqual(parts.count - 1, 18, "应为 18 条 OSC（10/11 + 16 色），每条以 ST 结束")
    }

    func testSequenceHexColorsMatchThemeANSI() {
        let theme = TerminalTheme.theme(named: "one-dark")
        let sequence = TerminalController.oscPaletteSequence(for: theme)

        func hex(_ ns: NSColor) -> String {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            ns.usingColorSpace(.sRGB)?.getRed(&r, green: &g, blue: &b, alpha: &a)
            return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        }

        for (index, color) in theme.ansi.enumerated() {
            XCTAssertTrue(sequence.contains("\u{1b}]4;\(index);\(hex(color))\u{1b}\\"),
                          "OSC 4 索引 \(index) 的颜色值应与主题一致")
        }
    }

    func testAllBuiltInThemesProduceValidSequence() {
        for theme in TerminalTheme.builtIn {
            let sequence = TerminalController.oscPaletteSequence(for: theme)
            XCTAssertGreaterThan(sequence.count, 100, "主题 \(theme.key) 的序列不应为空")
            XCTAssertTrue(sequence.hasSuffix("\u{1b}\\"), "主题 \(theme.key) 的序列应以 ST 结束")
        }
    }
}
