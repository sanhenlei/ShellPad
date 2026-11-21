import AppKit
import ShellPadCore
import SwiftTerm
import SwiftUI

/// SwiftTerm 本地终端视图的 SwiftUI 桥接（按标签复用 NSView）。
/// 标签切换时 SwiftUI 销毁旧的 representable、为新的标签调用 makeNSView——
/// 若 controller 已持有视图则原样复用（processDelegate 重新接线），shell 不受影响。
struct TerminalHostView: NSViewRepresentable {
    @ObservedObject var tab: TerminalTab

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: tab.controller)
    }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let controller = tab.controller
        if let existing = controller.terminalView {
            // 标签切换复用：视图从旧层级移出后重新挂载
            existing.processDelegate = context.coordinator
            controller.applyColors(to: existing)
            return existing
        }
        let view = LocalProcessTerminalView(frame: .zero, font: nil, options: {
            var options = TerminalOptions()
            options.scrollback = ShellPadSettings.shared.terminalScrollback
            return options
        }())
        view.processDelegate = context.coordinator
        controller.attach(view)
        return view
    }

    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {
        // 设置变化时热更新字体与配色（仅激活标签的 representable 存在于视图层级）
        tab.controller.applyAppearance(to: nsView)
    }

    // MARK: - 委托

    @MainActor
    final class Coordinator: NSObject, LocalProcessTerminalViewDelegate {
        let controller: TerminalController

        init(controller: TerminalController) {
            self.controller = controller
        }

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
            // SwiftTerm 在布局/重置时会把引擎默认色打回出厂值，这里重应用配色
            // （只动颜色不动字体：字体变更会触发重新布局，造成无限递归）
            controller.applyColors(to: source)
        }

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
