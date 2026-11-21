import AppKit
import ShellPadCore
import SwiftTerm
import SwiftUI

/// SwiftTerm 本地终端视图的 SwiftUI 桥接（应用设置中的字体与配色）
struct TerminalHostView: NSViewRepresentable {
    @ObservedObject var controller: TerminalController
    @ObservedObject private var settings = ShellPadSettings.shared

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let view = LocalProcessTerminalView(frame: .zero)
        view.processDelegate = context.coordinator
        applyAppearance(to: view)
        controller.attach(view)
        return view
    }

    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {
        // 设置变化时热更新字体与配色
        applyAppearance(to: nsView)
    }

    /// 按设置应用字体与主题
    private func applyAppearance(to view: LocalProcessTerminalView) {
        let size = CGFloat(settings.terminalFontSize)
        if !settings.terminalFontFamily.isEmpty,
           let namedFont = NSFont(name: settings.terminalFontFamily, size: size) {
            view.font = namedFont
        } else {
            view.font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }

        let theme = TerminalTheme.theme(named: settings.terminalTheme)
        view.nativeForegroundColor = theme.foreground
        view.nativeBackgroundColor = theme.background
        view.layer?.backgroundColor = theme.background.cgColor
        view.installColors(theme.ansi.map(Self.termColor))
    }

    /// NSColor → SwiftTerm.Color（16 位 RGB 分量，0..65535）
    private static func termColor(_ ns: NSColor) -> SwiftTerm.Color {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ns.usingColorSpace(.sRGB)?.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SwiftTerm.Color(
            red8: UInt16((r * 65535).rounded()),
            green8: UInt16((g * 65535).rounded()),
            blue8: UInt16((b * 65535).rounded())
        )
    }

    // MARK: - 委托

    @MainActor
    final class Coordinator: NSObject, LocalProcessTerminalViewDelegate {
        let controller: TerminalController

        init(controller: TerminalController) {
            self.controller = controller
        }

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
            controller.shellTitle = title
        }

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
            controller.currentDirectory = directory
        }

        func processTerminated(source: TerminalView, exitCode: Int32?) {
            controller.shellExited = true
        }

        func processFailedToStart(source: TerminalView, error: LocalProcessError) {
            controller.shellTitle = "启动失败"
            controller.shellExited = true
        }
    }
}
