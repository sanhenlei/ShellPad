import AppKit
import Carbon.HIToolbox
import ShellPadCore
import SwiftTerm
import SwiftUI

/// 终端全量查找高亮覆盖层：透传一切鼠标/滚轮事件，仅绘制可见区域内的全部匹配项与当前激活项
final class TerminalSearchHighlightOverlayView: NSView {
    var matches: [TerminalSearchMatch] = []
    var activeIndex: Int?
    var viewportRow: Int = 0
    var visibleRows: Int = 0
    var cellWidth: CGFloat = 0
    var cellHeight: CGFloat = 0

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard cellWidth > 0,
              cellHeight > 0,
              visibleRows > 0,
              !matches.isEmpty else {
            return
        }

        let endRow = viewportRow + visibleRows
        let normalFill = NSColor.systemYellow.withAlphaComponent(0.35)
        let activeFill = NSColor.systemOrange.withAlphaComponent(0.62)
        let activeStroke = NSColor.systemOrange.withAlphaComponent(0.95)

        for (index, match) in matches.enumerated() {
            let isActive = (index == activeIndex)
            for segment in match.segments {
                guard segment.bufferRow >= viewportRow,
                      segment.bufferRow < endRow else {
                    continue
                }
                let screenRow = segment.bufferRow - viewportRow
                let rect = NSRect(
                    x: CGFloat(segment.startCol) * cellWidth,
                    y: bounds.height - CGFloat(screenRow + 1) * cellHeight,
                    width: CGFloat(segment.colSpan) * cellWidth,
                    height: cellHeight
                )
                guard rect.intersects(dirtyRect) else { continue }
                let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
                if isActive {
                    activeFill.setFill()
                    path.fill()
                    activeStroke.setStroke()
                    path.lineWidth = 1.2
                    path.stroke()
                } else {
                    normalFill.setFill()
                    path.fill()
                }
            }
        }
    }
}

/// 支持鼠标点击激活通知、macOS Command 行编辑快捷键及自定义查找高亮覆盖层的本地终端视图子类
/// （用于分屏窗格焦点联动；SwiftTerm 的 becomeFirstResponder / keyDown 均声明为 public 而非 open，
/// 故鼠标激活走 mouseDown/rightMouseDown，Command 快捷键通过局部 NSEvent monitor 拦截）
final class FocusAwareTerminalView: LocalProcessTerminalView {
    var onActivate: (() -> Void)?
    var onUserInput: (() -> Void)?
    var onOpenSearch: (() -> Void)?
    var onFindNext: (() -> Void)?
    var onFindPrevious: (() -> Void)?
    var onCloseSearch: (() -> Void)?
    var onFrameSizeChanged: (() -> Void)?

    nonisolated(unsafe) private var keyMonitor: Any?
    nonisolated(unsafe) private var scrollMonitor: Any?
    nonisolated(unsafe) private var viewportSyncTimer: Timer?

    private var highlightOverlay: TerminalSearchHighlightOverlayView?
    private var currentSearchMatches: [TerminalSearchMatch] = []
    private var currentActiveMatchIndex: Int?
    private var lastSyncedViewportRow: Int = -1
    private var lastSyncedBoundsSize: CGSize = .zero

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
        }
        viewportSyncTimer?.invalidate()
    }

    override func mouseDown(with event: NSEvent) {
        onActivate?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onActivate?()
        super.rightMouseDown(with: event)
    }

    /// 安装局部按键监听：仅当当前终端视图为 keyWindow 的 firstResponder 时拦截纯 Command 行编辑快捷键
    func installKeyMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let window = self.window,
                  window.isKeyWindow,
                  event.window === window,
                  window.firstResponder === self else {
                return event
            }
            self.onUserInput?()
            guard let bytes = Self.commandShortcutBytes(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                hasMarkedText: self.hasMarkedText()
            ) else {
                return event
            }
            if NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
                return event
            }
            self.send(bytes)
            return nil
        }
    }

    /// SwiftTerm 默认丢弃 Command+方向键且未处理 deleteToBeginningOfLine，
    /// 这里将纯 Command 行编辑快捷键映射为通用 readline/zsh 控制字节（Ctrl+A/E/U）。
    static func commandShortcutBytes(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        hasMarkedText: Bool
    ) -> [UInt8]? {
        guard !hasMarkedText,
              modifiers.intersection([.shift, .control, .option, .command]) == .command else {
            return nil
        }
        switch Int(keyCode) {
        case kVK_LeftArrow:
            return [0x01] // Ctrl+A: 行首
        case kVK_RightArrow:
            return [0x05] // Ctrl+E: 行尾
        case kVK_Delete:
            return [0x15] // Ctrl+U: 删除至行首
        default:
            return nil
        }
    }

    // MARK: - 查找覆盖层与系统 Find 面板拦截

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        highlightOverlay?.frame = bounds
        if !currentSearchMatches.isEmpty {
            refreshHighlightGeometry(force: true)
            onFrameSizeChanged?()
        }
    }

    /// 拦截任何系统 Edit -> Find 入口，统一使用 ShellPad 悬浮查找栏而非 SwiftTerm 默认 FindBar
    @objc override func performFindPanelAction(_ sender: Any?) {
        guard let item = sender as? NSMenuItem else {
            onOpenSearch?()
            return
        }
        switch item.tag {
        case Int(NSFindPanelAction.showFindPanel.rawValue),
             Int(NSFindPanelAction.setFindString.rawValue):
            onOpenSearch?()
        case Int(NSFindPanelAction.next.rawValue):
            onFindNext?()
        case Int(NSFindPanelAction.previous.rawValue):
            onFindPrevious?()
        default:
            break
        }
    }

    override func performTextFinderAction(_ sender: Any?) {
        guard let item = sender as? NSMenuItem,
              let action = NSTextFinder.Action(rawValue: item.tag) else {
            return
        }
        switch action {
        case .showFindInterface, .setSearchString:
            onOpenSearch?()
        case .nextMatch:
            onFindNext?()
        case .previousMatch:
            onFindPrevious?()
        case .hideFindInterface:
            onCloseSearch?()
        default:
            break
        }
    }

    func updateSearchHighlights(matches: [TerminalSearchMatch], activeIndex: Int?) {
        currentSearchMatches = matches
        currentActiveMatchIndex = activeIndex

        guard !matches.isEmpty else {
            highlightOverlay?.matches = []
            highlightOverlay?.activeIndex = nil
            highlightOverlay?.isHidden = true
            stopSearchViewportObservers()
            return
        }

        ensureHighlightOverlay()
        refreshHighlightGeometry(force: true)
        startSearchViewportObserversIfNeeded()
    }

    private func ensureHighlightOverlay() {
        let overlay: TerminalSearchHighlightOverlayView
        if let existing = highlightOverlay {
            overlay = existing
        } else {
            let created = TerminalSearchHighlightOverlayView(frame: bounds)
            created.autoresizingMask = [.width, .height]
            highlightOverlay = created
            overlay = created
        }
        overlay.frame = bounds
        if overlay.superview !== self {
            if let scroller = subviews.first(where: { $0 is NSScroller }) {
                addSubview(overlay, positioned: .below, relativeTo: scroller)
            } else {
                addSubview(overlay)
            }
        }
    }

    private func refreshHighlightGeometry(force: Bool) {
        guard let overlay = highlightOverlay, !currentSearchMatches.isEmpty else { return }
        let snapshot = terminalStateSnapshot()
        let viewportRow = snapshot.viewportRow
        let dims = snapshot.dimensions
        if !force,
           viewportRow == lastSyncedViewportRow,
           bounds.size == lastSyncedBoundsSize {
            return
        }
        lastSyncedViewportRow = viewportRow
        lastSyncedBoundsSize = bounds.size

        let optimal = getOptimalFrameSize()
        let reservedScrollerWidth: CGFloat
        if let scroller = subviews.first(where: { $0 is NSScroller }) as? NSScroller,
           !scroller.isHidden,
           scroller.scrollerStyle == .legacy {
            reservedScrollerWidth = NSScroller.scrollerWidth(for: scroller.controlSize, scrollerStyle: .legacy)
        } else {
            reservedScrollerWidth = 0
        }

        let cellWidth = dims.cols > 0 ? max(1, (optimal.width - reservedScrollerWidth) / CGFloat(dims.cols)) : 0
        let cellHeight = dims.rows > 0 ? max(1, optimal.height / CGFloat(dims.rows)) : 0

        overlay.frame = bounds
        overlay.matches = currentSearchMatches
        overlay.activeIndex = currentActiveMatchIndex
        overlay.viewportRow = viewportRow
        overlay.visibleRows = dims.rows
        overlay.cellWidth = cellWidth
        overlay.cellHeight = cellHeight
        overlay.isHidden = false
        overlay.needsDisplay = true
    }

    private func startSearchViewportObserversIfNeeded() {
        if scrollMonitor == nil {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                DispatchQueue.main.async { [weak self] in
                    self?.refreshHighlightGeometry(force: false)
                }
                return event
            }
        }
        if viewportSyncTimer == nil {
            viewportSyncTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] timer in
                Task { @MainActor [weak self] in
                    guard let self, !self.currentSearchMatches.isEmpty else {
                        timer.invalidate()
                        return
                    }
                    self.refreshHighlightGeometry(force: false)
                }
            }
        }
    }

    private func stopSearchViewportObservers() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        viewportSyncTimer?.invalidate()
        viewportSyncTimer = nil
        lastSyncedViewportRow = -1
        lastSyncedBoundsSize = .zero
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
                bindFocusViewCallbacks(focusView)
                focusView.installKeyMonitorIfNeeded()
            }
            controller.applyColors(to: existing)
            controller.syncSearchHighlights()
            return existing
        }
        let view = FocusAwareTerminalView(frame: .zero, font: nil, options: {
            var options = TerminalOptions()
            options.scrollback = settings.terminalScrollback
            return options
        }())
        bindFocusViewCallbacks(view)
        view.installKeyMonitorIfNeeded()
        view.processDelegate = context.coordinator
        controller.attach(view)
        return view
    }

    private func bindFocusViewCallbacks(_ focusView: FocusAwareTerminalView) {
        focusView.onActivate = { [weak controller] in
            controller?.onActivated?()
        }
        focusView.onUserInput = { [weak controller] in
            controller?.markUserInput()
        }
        focusView.onOpenSearch = { [weak controller] in
            controller?.openSearch()
        }
        focusView.onFindNext = { [weak controller] in
            controller?.findNextMatch()
        }
        focusView.onFindPrevious = { [weak controller] in
            controller?.findPreviousMatch()
        }
        focusView.onCloseSearch = { [weak controller] in
            controller?.closeSearch()
        }
        focusView.onFrameSizeChanged = { [weak controller] in
            controller?.handleTerminalFrameChanged()
        }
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
            controller.handleProcessTerminated(exitCode: exitCode)
        }

        func processFailedToStart(source: TerminalView, error: LocalProcessError) {
            controller.handleProcessFailedToStart()
        }
    }
}
