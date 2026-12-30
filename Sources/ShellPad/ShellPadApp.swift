import AppKit
import ShellPadCore
import SwiftUI

@main
struct ShellPadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var tabStore = TerminalTabStore.shared

    init() {
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 200])
    }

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
        .handlesExternalEvents(matching: [])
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
    /// 解析外部传入的 URL（支持 `shellpad://open?path=...` 与 `file://` 文件/文件夹路径）：
    /// - 目录直接返回标准化路径；
    /// - 普通文件自动取其父目录；
    /// - 不存在的路径忽略；
    /// - 按原顺序去重（同一目录下多选文件只打开 1 个该目录的标签页）。
    static func resolveDirectories(from urls: [URL], fileManager: FileManager = .default) -> [String] {
        var seen: Set<String> = []
        var directories: [String] = []

        for url in urls {
            let candidatePath: String?
            if url.scheme == "shellpad" {
                if url.host == "open",
                   let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                    candidatePath = components.queryItems?.first(where: { $0.name == "path" })?.value
                } else {
                    candidatePath = nil
                }
            } else if url.isFileURL {
                candidatePath = url.path
            } else {
                candidatePath = nil
            }

            guard let rawPath = candidatePath, !rawPath.isEmpty else { continue }
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: rawPath, isDirectory: &isDir) else { continue }

            let resolvedDir: String
            if isDir.boolValue {
                resolvedDir = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            } else {
                let parentURL = URL(fileURLWithPath: rawPath).deletingLastPathComponent().standardizedFileURL
                var parentIsDir: ObjCBool = false
                guard fileManager.fileExists(atPath: parentURL.path, isDirectory: &parentIsDir),
                      parentIsDir.boolValue else { continue }
                resolvedDir = parentURL.path
            }

            if seen.insert(resolvedDir).inserted {
                directories.append(resolvedDir)
            }
        }

        return directories
    }

    /// shellpad://open?path=<路径>：唤醒主窗口并在新页签打开指定目录（兼容旧调用方）
    static func handle(_ url: URL, tabStore: TerminalTabStore) {
        handleOpenURLs([url], tabStore: tabStore, hasExistingWindow: AppDelegate.hasMainWindow)
    }

    /// 统一路由 `open -a ShellPad "$@"`、`shellpad://` 或 Dock 拖入的 URL：
    /// 若已有打开（含隐藏）的主窗口，将其唤醒到前台并在其中新建标签页；
    /// 若处于冷启动尚无窗口，首个目录复用默认空页签，其余依次新建标签页。
    static func handleOpenURLs(
        _ urls: [URL],
        tabStore: TerminalTabStore,
        hasExistingWindow: Bool? = nil
    ) {
        let windowExists = hasExistingWindow ?? AppDelegate.hasMainWindow
        let directories = resolveDirectories(from: urls)
        guard !directories.isEmpty else {
            if windowExists {
                AppDelegate.ensureMainWindowVisible()
            }
            return
        }
        tabStore.openExternalDirectories(directories, hasExistingWindow: windowExists)
        if windowExists {
            AppDelegate.ensureMainWindowVisible()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private(set) static weak var mainWindow: NSWindow?
    private static let windowDelegate = MainWindowDelegate()

    static var hasMainWindow: Bool {
        mainWindow != nil || NSApp.windows.contains(where: { $0.canBecomeMain })
    }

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
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 200])
        // 注册 shellpad:// URL 与 open -a / 文件拖放 (odoc) 事件处理。
        // 必须在启动早期注册，冷启动时排在队列里的 AppleEvent 才不会丢失，
        // 并由本应用自行路由到唯一主窗口，永不新建第二个窗口。
        let eventManager = NSAppleEventManager.shared()
        eventManager.setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kAEGetURL),
            andEventID: AEEventID(kAEGetURL)
        )
        eventManager.setEventHandler(
            self,
            andSelector: #selector(handleOpenDocumentsEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenDocuments)
        )
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let urlString = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: urlString) else { return }
        ShellPadURLRouter.handle(url, tabStore: TerminalTabStore.shared)
    }

    @objc private func handleOpenDocumentsEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let directObject = event.paramDescriptor(forKeyword: keyDirectObject) else { return }
        let urls = Self.extractFileURLs(from: directObject)
        ShellPadURLRouter.handleOpenURLs(urls, tabStore: TerminalTabStore.shared)
    }

    static func extractFileURLs(from descriptor: NSAppleEventDescriptor) -> [URL] {
        if descriptor.descriptorType == typeAEList {
            guard descriptor.numberOfItems > 0 else { return [] }
            return (1...descriptor.numberOfItems).compactMap { index in
                guard let item = descriptor.atIndex(index) else { return nil }
                return extractURL(from: item)
            }
        }
        return extractURL(from: descriptor).map { [$0] } ?? []
    }

    private static func extractURL(from item: NSAppleEventDescriptor) -> URL? {
        if let fileURL = item.fileURLValue {
            return fileURL
        }
        if let coerced = item.coerce(toDescriptorType: typeFileURL) {
            if let fileURL = coerced.fileURLValue {
                return fileURL
            }
            if let raw = String(data: coerced.data, encoding: .utf8),
               let url = URL(string: raw) {
                return url
            }
        }
        if let raw = item.stringValue {
            if raw.hasPrefix("/") {
                return URL(fileURLWithPath: raw)
            }
            return URL(string: raw)
        }
        return nil
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        ShellPadURLRouter.handleOpenURLs(urls, tabStore: TerminalTabStore.shared)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        SSHTunnelManager.shared.stopAll()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if Self.ensureMainWindowVisible() {
            return false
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
