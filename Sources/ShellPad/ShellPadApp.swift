import AppKit
import ShellPadCore
import SwiftUI

@main
struct ShellPadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var tabStore = TerminalTabStore()

    var body: some Scene {
        WindowGroup(id: "main") {
            MainWindowView(tabStore: tabStore)
                .frame(minWidth: 900, minHeight: 560)
                .background(MainWindowAccessor())
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建终端标签") {
                    AppDelegate.ensureMainWindowVisible()
                    tabStore.newTab()
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("关闭当前标签") {
                    // 若当前焦点在独立编辑窗口，优先关闭独立编辑窗口；否则触发终端标签关闭/退出提示
                    if let keyWin = NSApp.keyWindow, keyWin !== AppDelegate.mainWindow, keyWin.styleMask.contains(.closable) {
                        keyWin.performClose(nil)
                    } else {
                        tabStore.handleCloseCommand()
                    }
                }
                .keyboardShortcut("w", modifiers: .command)
            }
            CommandGroup(after: .sidebar) {
                Button("显示/隐藏文件面板 (⌘\\)") {
                    ShellPadSettings.shared.filePanelVisible.toggle()
                }
                .keyboardShortcut("\\", modifiers: .command)
            }
        }

        Settings {
            SettingsView()
        }
    }
}

/// 捕获主窗口 NSWindow 并绑定窗口委托：
/// 点击左上角红色关闭按钮时隐藏窗口（orderOut）而非销毁终端会话，
/// 点击 Dock 栏图标即可瞬间恢复原窗口与所有正在运行的 Shell。
struct MainWindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                AppDelegate.registerMainWindow(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                AppDelegate.registerMainWindow(window)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private(set) static weak var mainWindow: NSWindow?
    private static let windowDelegate = MainWindowDelegate()

    static func registerMainWindow(_ window: NSWindow) {
        guard mainWindow !== window else { return }
        mainWindow = window
        window.isReleasedWhenClosed = false
        window.delegate = windowDelegate
    }

    @discardableResult
    static func ensureMainWindowVisible() -> Bool {
        if let window = mainWindow {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return true
        }
        for window in NSApp.windows where window.canBecomeMain {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return true
        }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if Self.ensureMainWindowVisible() {
                return false
            }
        } else {
            Self.mainWindow?.makeKeyAndOrderFront(nil)
        }
        return true
    }
}

@MainActor
private final class MainWindowDelegate: NSObject, NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // 点击主窗口左上角关闭按钮时仅隐藏窗口，保持后台所有终端会话存活，
        // 再次点击 Dock 图标可通过 applicationShouldHandleReopen 立即重新显示
        sender.orderOut(nil)
        return false
    }
}
