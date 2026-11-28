import AppKit
import ShellPadCore
import SwiftTerm
import SwiftUI

/// 支持鼠标点击激活通知的本地终端视图子类（用于分屏窗格焦点联动；SwiftTerm 的 becomeFirstResponder 声明为 public 而非 open，故通过 mouseDown 与 rightMouseDown 捕获点击激活）
final class FocusAwareTerminalView: LocalProcessTerminalView {
    var onActivate: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onActivate?()
        super.rightMouseDown(with: event)
    }
}

/// SwiftTerm 本地终端视图的 SwiftUI 桥接（按控制器复用 NSView）。
/// 标签切换或分屏调整时 SwiftUI 销毁旧的 representable、为新的窗格调用 makeNSView——
/// 若 controller 已持有视图则原样复用（processDelegate 重新接线），shell 不受影响。
struct TerminalHostView: NSViewRepresentable {
    @ObservedObject var controller: TerminalController
    @ObservedObject private var settings = ShellPadSettings.shared

    init(controller: TerminalController) {
        self.controller = controller
    }

    /// 兼容旧调用方：直接传入 TerminalTab 时使用其当前主控制器
    init(tab: TerminalTab) {
        self.controller = tab.primaryController
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        if let existing = controller.terminalView {
            // 标签切换复用：视图从旧层级移出后重新挂载
            existing.processDelegate = context.coordinator
            if let focusView = existing as? FocusAwareTerminalView {
                focusView.onActivate = { [weak controller] in
                    controller?.onActivated?()
                }
            }
            controller.applyColors(to: existing)
            return existing
        }
        let view = FocusAwareTerminalView(frame: .zero, font: nil, options: {
            var options = TerminalOptions()
            options.scrollback = settings.terminalScrollback
            return options
        }())
        view.onActivate = { [weak controller] in
            controller?.onActivated?()
        }
        view.processDelegate = context.coordinator
        controller.attach(view)
        return view
    }

    func updateNSView(_ nsView: LocalProcessTerminalView, context: Context) {
        // 设置变化时热更新字体与配色（applyAppearance 内部有快照去重，避免无效重刷）
        _ = settings.terminalFontFamily
        _ = settings.terminalFontSize
        _ = settings.terminalTheme
        controller.applyAppearance(to: nsView)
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
            controller.cleanupAskPass()
        }

        func processFailedToStart(source: TerminalView, error: LocalProcessError) {
            controller.shellTitle = "启动失败"
            controller.shellExited = true
            controller.cleanupAskPass()
        }
    }
}
