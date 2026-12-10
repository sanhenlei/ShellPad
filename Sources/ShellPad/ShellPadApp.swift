import AppKit
import ShellPadCore
import SwiftUI

@main
struct ShellPadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var tabStore = TerminalTabStore.shared

    var body: some Scene {
        WindowGroup(id: "main") {
            MainWindowView(tabStore: tabStore)
                .frame(minWidth: 900, minHeight: 560)
                .background(MainWindowAccessor())
            // shellpad:// 由 AppDelegate 的 NSAppleEventManager 接管：SwiftUI 的 onOpenURL
            // 每次投递都会另开一个新窗口，无法满足单窗口设计。
            // 窗口恢复在 registerMainWindow 里用 isRestorable=false 关闭（restorationBehavior
            // 需要 macOS 15，本应用目标是 14）。
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    AppDelegate.ensureMainWindowVisible()
                    Task { await AppUpdater.shared.checkForUpdates(manual: true) }
                }
            }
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
            CommandGroup(after: .textEditing) {
                Button("查找…") {
                    if Self.isMainWindowActiveWithoutSheet() {
                        tabStore.activeTab?.controller.openSearch()
                    } else {
                        Self.dispatchStandardFindAction(.showFindPanel)
                    }
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("查找下一个") {
                    if Self.isMainWindowActiveWithoutSheet() {
                        tabStore.activeTab?.controller.findNextMatch()
                    } else {
                        Self.dispatchStandardFindAction(.next)
                    }
                }
                .keyboardShortcut("g", modifiers: .command)

                Button("查找上一个") {
                    if Self.isMainWindowActiveWithoutSheet() {
                        tabStore.activeTab?.controller.findPreviousMatch()
                    } else {
                        Self.dispatchStandardFindAction(.previous)
                    }
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
        }
    }

    private static func isMainWindowActiveWithoutSheet() -> Bool {
        guard let mainWindow = AppDelegate.mainWindow,
              NSApp.keyWindow === mainWindow,
              mainWindow.attachedSheet == nil else {
            return false
        }
        return true
    }

    private static func dispatchStandardFindAction(_ action: NSFindPanelAction) {
        let item = NSMenuItem()
        item.tag = Int(action.rawValue)
        NSApp.sendAction(#selector(NSTextView.performFindPanelAction(_:)), to: nil, from: item)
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
enum ShellPadURLRouter {
    /// shellpad://open?path=<目录>：唤醒主窗口并在新页签打开指定目录。
    /// 冷启动与运行中两种情况 macOS 都会把 URL 事件投递到这里。
    static func handle(_ url: URL, tabStore: TerminalTabStore) {
        guard url.scheme == "shellpad",
              url.host == "open",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let path = components.queryItems?.first(where: { $0.name == "path" })?.value else { return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
        AppDelegate.ensureMainWindowVisible()
        tabStore.newTab(initialWorkingDirectory: path)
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
        // 禁用窗口状态恢复：退出时记录的窗口布局会在冷启动时重放（旧版双窗口就是这样
        // 反复出现的），且 shell 会话随进程消亡，恢复出来的空窗口毫无意义。
        window.isRestorable = false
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

    func applicationWillFinishLaunching(_ notification: Notification) {
        // 注册 shellpad:// URL 处理。必须在启动早期注册，冷启动时排在队列里的
        // GetURL 事件才不会丢；自己路由到现有主窗口，永不新建窗口。
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kAEGetURL),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let urlString = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: urlString) else { return }
        ShellPadURLRouter.handle(url, tabStore: TerminalTabStore.shared)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        SSHTunnelManager.shared.stopAll()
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
