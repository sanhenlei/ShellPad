import AppKit
import SwiftUI

/// 编辑弹窗的独立窗口呈现器（SwiftUI sheet 窗口尺寸呈现后锁定，无法实现可调整大小的编辑器；
/// 独立 NSWindow 原生支持拖拽调整、最小化、绿色按钮全屏）。同一时刻只允许一个编辑窗口。
@MainActor
enum EditorWindow {
    private static var activeWindow: NSWindow?
    private static var willCloseObserver: NSObjectProtocol?

    /// 呈现编辑内容于独立窗口；已有编辑窗口时聚焦既有窗口
    static func present<Content: View>(title: String, minSize: CGSize, @ViewBuilder content: () -> Content) {
        if let existing = activeWindow {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let hosting = NSHostingController(rootView: content())
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: minSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = title
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        window.center()
        willCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            tearDown()
        }
        activeWindow = window
        window.makeKeyAndOrderFront(nil)
    }

    /// 编辑窗口的关闭入口（保存/取消按钮调用）
    static func closeActive() {
        activeWindow?.close()
    }

    private static func tearDown() {
        if let observer = willCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            willCloseObserver = nil
        }
        activeWindow = nil
    }
}
