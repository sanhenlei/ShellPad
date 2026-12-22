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
    var onCommitOrCancelInput: (() -> Void)?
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

    private var cursorClickDownPoint: NSPoint?
    private var cursorClickCount: Int = 0
    private var cursorClickModifiers: NSEvent.ModifierFlags = []

    private struct PendingEditableSelection {
        let anchorCol: Int
        let anchorScreenRow: Int
        let extentCol: Int
        let extentScreenRow: Int
        let cursorRow: Int
        let text: String
    }
    private var pendingEditableSelection: PendingEditableSelection?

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
        pendingEditableSelection = nil
        cursorClickDownPoint = convert(event.locationInWindow, from: nil)
        cursorClickCount = event.clickCount
        cursorClickModifiers = event.modifierFlags
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let downPoint = cursorClickDownPoint
        let clickCount = cursorClickCount
        let modifiers = cursorClickModifiers
        defer {
            cursorClickDownPoint = nil
            cursorClickCount = 0
            cursorClickModifiers = []
        }

        super.mouseUp(with: event)

        let upPoint = convert(event.locationInWindow, from: nil)

        // 若刚完成拖拽选区或双击选词，记录选区上下文以便下次输入/退格/粘贴直接替换
        if selectionActive {
            pendingEditableSelection = nil
            guard let downPoint,
                  !canScroll || scrollPosition >= 0.999,
                  let snapshot = terminalContentSnapshot(region: .viewport, buffer: .active),
                  !snapshot.inputState.isAlternateBuffer,
                  snapshot.inputState.mouseMode == .off,
                  let selected = getSelection(),
                  !selected.isEmpty,
                  !selected.contains("\n"),
                  !selected.contains("\r") else {
                return
            }
            let dims = snapshot.inputState.dimensions
            guard dims.cols > 0, dims.rows > 0, !snapshot.rows.isEmpty else { return }
            let metrics = cellMetrics(for: dims)
            guard metrics.width > 0, metrics.height > 0 else { return }

            let anchorCol = max(0, min(Int(downPoint.x / metrics.width), dims.cols - 1))
            let anchorScreenRow = max(0, min(Int((bounds.height - downPoint.y) / metrics.height), snapshot.rows.count - 1))
            let extentCol = max(0, min(Int(upPoint.x / metrics.width), dims.cols - 1))
            let extentScreenRow = max(0, min(Int((bounds.height - upPoint.y) / metrics.height), snapshot.rows.count - 1))

            pendingEditableSelection = PendingEditableSelection(
                anchorCol: anchorCol,
                anchorScreenRow: anchorScreenRow,
                extentCol: extentCol,
                extentScreenRow: extentScreenRow,
                cursorRow: snapshot.cursorRow,
                text: selected
            )
            return
        }

        pendingEditableSelection = nil

        guard clickCount == 1,
              let downPoint else {
            return
        }

        guard hypot(upPoint.x - downPoint.x, upPoint.y - downPoint.y) < 4.0 else {
            return
        }

        let relevantModifiers = modifiers.intersection([.shift, .control, .option, .command])
        guard relevantModifiers.isEmpty || relevantModifiers == .option else {
            return
        }

        // 仅在终端位于底部实时输入状态时响应点击移动光标，避免翻阅历史日志时误发方向键
        guard !canScroll || scrollPosition >= 0.999 else {
            return
        }

        guard let snapshot = terminalContentSnapshot(region: .viewport, buffer: .active),
              !snapshot.inputState.isAlternateBuffer,
              snapshot.inputState.mouseMode == .off else {
            return
        }

        let dims = snapshot.inputState.dimensions
        guard dims.cols > 0, dims.rows > 0, !snapshot.rows.isEmpty else {
            return
        }

        let metrics = cellMetrics(for: dims)
        guard metrics.width > 0, metrics.height > 0 else {
            return
        }

        let clickCol = max(0, min(Int(upPoint.x / metrics.width), dims.cols - 1))
        let clickScreenRow = max(0, min(Int((bounds.height - upPoint.y) / metrics.height), snapshot.rows.count - 1))
        let cursorScreenRow = snapshot.cursorRow - snapshot.capturedRange.lowerBound
        guard cursorScreenRow >= 0, cursorScreenRow < snapshot.rows.count else {
            return
        }

        let cursorRows = snapshot.rows.map { row in
            TerminalCursorRow(
                isWrapped: row.isWrapped,
                cells: row.cells.map { TerminalSearchCell(text: $0.text, width: $0.width) }
            )
        }

        guard let bytes = TerminalCursorClickPlanner.arrowKeyBytes(
            clickCol: clickCol,
            clickScreenRow: clickScreenRow,
            cursorCol: snapshot.cursorColumn,
            cursorScreenRow: cursorScreenRow,
            visibleRows: cursorRows,
            applicationCursor: snapshot.inputState.applicationCursor
        ) else {
            return
        }

        onUserInput?()
        send(bytes)
    }

    override func rightMouseDown(with event: NSEvent) {
        onActivate?()
        super.rightMouseDown(with: event)
    }

    override func paste(_ sender: Any) {
        if selectionActive && pendingEditableSelection != nil {
            _ = consumeEditableSelectionIfValid()
        }
        super.paste(sender)
    }

    /// 安装局部按键监听：仅当当前终端视图为 keyWindow 的 firstResponder 时拦截纯 Command 行编辑快捷键与选区替换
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
            let hasMarkedText = self.hasMarkedText()
            if Self.shouldResetPendingMultiline(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                hasMarkedText: hasMarkedText
            ) {
                self.onCommitOrCancelInput?()
            }
            if self.selectionActive && self.pendingEditableSelection != nil {
                switch Self.selectionKeyAction(
                    keyCode: event.keyCode,
                    modifiers: event.modifierFlags,
                    characters: event.characters,
                    hasMarkedText: hasMarkedText
                ) {
                case .deleteOnly:
                    if self.consumeEditableSelectionIfValid() {
                        return nil
                    }
                case .replaceBeforeTyping:
                    _ = self.consumeEditableSelectionIfValid()
                case .clearTracking:
                    self.pendingEditableSelection = nil
                case .none:
                    break
                }
            }
            guard let bytes = Self.commandShortcutBytes(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags,
                hasMarkedText: hasMarkedText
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

    /// 按下回车提交或 Ctrl+C 中断时，重置待清理的多行命令计数
    static func shouldResetPendingMultiline(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        hasMarkedText: Bool
    ) -> Bool {
        guard !hasMarkedText else { return false }
        let relevant = modifiers.intersection([.shift, .control, .option, .command])
        let code = Int(keyCode)
        if (code == kVK_Return || code == kVK_ANSI_KeypadEnter) && (relevant.isEmpty || relevant == .control) {
            return true
        }
        if code == kVK_ANSI_C && relevant == .control {
            return true
        }
        return false
    }

    enum SelectionKeyAction: Equatable {
        case none
        case deleteOnly
        case replaceBeforeTyping
        case clearTracking
    }

    /// 分类终端存在待替换选区时的按键意图（保留 ⌘ 快捷键与中文输入法组合态）
    static func selectionKeyAction(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        characters: String?,
        hasMarkedText: Bool
    ) -> SelectionKeyAction {
        guard !hasMarkedText else { return .none }
        let relevant = modifiers.intersection([.shift, .control, .option, .command])
        if relevant.contains(.command) {
            return .none
        }
        if relevant.contains(.control) {
            return .clearTracking
        }
        let code = Int(keyCode)
        if (code == kVK_Delete || code == kVK_ForwardDelete) && !relevant.contains(.option) {
            return .deleteOnly
        }
        let navigationOrControlKeys: Set<Int> = [
            kVK_Escape, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab,
            kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
            kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
            kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8,
            kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15,
            kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
        ]
        if navigationOrControlKeys.contains(code) {
            return .clearTracking
        }
        if let chars = characters,
           let scalar = chars.unicodeScalars.first,
           scalar.value >= 0x20,
           scalar.value != 0x7F,
           !(0xF700...0xF8FF).contains(scalar.value) {
            return .replaceBeforeTyping
        }
        return .none
    }

    private func consumeEditableSelectionIfValid() -> Bool {
        guard selectionActive,
              let pending = pendingEditableSelection,
              !canScroll || scrollPosition >= 0.999,
              let currentSelected = getSelection(),
              currentSelected == pending.text,
              let snapshot = terminalContentSnapshot(region: .viewport, buffer: .active),
              !snapshot.inputState.isAlternateBuffer,
              snapshot.inputState.mouseMode == .off,
              snapshot.cursorRow == pending.cursorRow else {
            pendingEditableSelection = nil
            return false
        }

        let cursorScreenRow = snapshot.cursorRow - snapshot.capturedRange.lowerBound
        guard cursorScreenRow >= 0, cursorScreenRow < snapshot.rows.count else {
            pendingEditableSelection = nil
            return false
        }

        let cursorRows = snapshot.rows.map { row in
            TerminalCursorRow(
                isWrapped: row.isWrapped,
                cells: row.cells.map { TerminalSearchCell(text: $0.text, width: $0.width) }
            )
        }

        guard let bytes = TerminalCursorClickPlanner.deleteSelectionBytes(
            selectedText: pending.text,
            anchorCol: pending.anchorCol,
            anchorScreenRow: pending.anchorScreenRow,
            extentCol: pending.extentCol,
            extentScreenRow: pending.extentScreenRow,
            cursorCol: snapshot.cursorColumn,
            cursorScreenRow: cursorScreenRow,
            visibleRows: cursorRows,
            applicationCursor: snapshot.inputState.applicationCursor
        ) else {
            pendingEditableSelection = nil
            return false
        }

        selectNone()
        pendingEditableSelection = nil
        send(bytes)
        return true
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

        let metrics = cellMetrics(for: dims)

        overlay.frame = bounds
        overlay.matches = currentSearchMatches
        overlay.activeIndex = currentActiveMatchIndex
        overlay.viewportRow = viewportRow
        overlay.visibleRows = dims.rows
        overlay.cellWidth = metrics.width
        overlay.cellHeight = metrics.height
        overlay.isHidden = false
        overlay.needsDisplay = true
    }

    private func cellMetrics(for dims: TerminalDimensions) -> (width: CGFloat, height: CGFloat) {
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
        return (cellWidth, cellHeight)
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
        focusView.onCommitOrCancelInput = { [weak controller] in
            controller?.resetPendingInsertedLines()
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
