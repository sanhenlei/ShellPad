import AppKit
import Darwin
import Foundation
import os
import ShellPadCore
import SwiftTerm

/// 终端控制器：持有当前 `LocalProcessTerminalView` 的引用，
/// 供侧栏命令注入、重开 shell、窗口标题联动及远程 SSH 会话使用。
@MainActor
final class TerminalController: ObservableObject {
    /// 远程 SSH 连接与重连状态（本地终端始终为 `.connected`）
    enum RemoteConnectionState: Equatable {
        case connected
        case reconnecting(attempt: Int, maxAttempts: Int, secondsRemaining: Int, exitCode: Int32?)
        case disconnected(exitCode: Int32?, autoReconnectExhausted: Bool)
        case dismissed
    }

    static let maxAutoReconnectAttempts = 5

    /// 当前 shell 标题（由 OSC 0/2 转义序列更新，如 "user@host — zsh"）
    @Published var shellTitle: String = "shell"
    /// shell 是否已退出
    @Published var shellExited = false
    /// 远程连接状态（用于显示断连/重连提示条）
    @Published private(set) var remoteConnectionState: RemoteConnectionState = .connected
    /// 当前工作目录（OSC 7，需要 shell 集成支持，可能为 nil）
    @Published var currentDirectory: String?

    /// 终端视图标识：重开 shell 时更换 id 让 SwiftUI 重建视图
    @Published private(set) var sessionID = UUID()

    /// 终端内容查找状态
    @Published var isSearchPresented = false
    @Published var searchQuery = ""
    @Published var searchCaseSensitive = false
    @Published private(set) var searchMatches: [TerminalSearchMatch] = []
    @Published private(set) var currentMatchIndex: Int?
    @Published private(set) var searchMatchesTruncated = false
    @Published private(set) var searchFocusTrigger = 0

    /// 当前终端视图（强持有：切换标签页时视图离开视图层级，但 shell 与输出解析持续存活）
    private(set) var terminalView: LocalProcessTerminalView?

    /// 启动时使用的初始工作目录（复制会话/分屏时继承原会话工作目录，默认 nil 使用家目录）
    var initialWorkingDirectory: String?

    /// 关联的远程 SSH 服务器配置（nil 表示本机登录 Shell）
    let remoteHost: TunnelHostProfile?

    /// 是否为远程 SSH 会话
    var isRemote: Bool { remoteHost != nil }

    /// 终端视图获得焦点或被点击时的回调（用于分屏模式下自动切换当前激活窗格）
    var onActivated: (() -> Void)?

    /// 最近一次已应用的字体与主题快照（避免 SwiftUI 重绘时重复注入 OSC 序列和重置字体）
    private var appliedAppearanceKey: String?

    /// 临时 askpass 脚本路径（线程安全包装，确保 deinit / 退出时可无警告清理）
    private let askPassCleanup = OSAllocatedUnfairLock<String?>(initialState: nil)
    /// 当前远程 SSH 会话的 ControlMaster socket 路径（线程安全包装，退出时清理）
    private let controlPathCleanup = OSAllocatedUnfairLock<String?>(initialState: nil)
    /// 当前远程会话的 ControlMaster socket 路径（供远程文件面板复用已认证通道）
    @Published private(set) var controlSocketPath: String?

    /// 当前已完成的自动重连次数
    private var reconnectAttempt = 0
    /// 是否由用户/应用主动关闭会话（主动关闭不触发重连）
    private var isShuttingDown = false
    /// 上次用户键盘或命令注入的时间（用于空闲 NUL 心跳防重）
    private var lastUserInputDate = Date()
    /// 最近一次通过括号粘贴填入、尚未执行的待定多行命令行数（用于替换整块多行命令）
    private(set) var pendingInsertedLineCount: Int = 1
    nonisolated(unsafe) private var reconnectTimer: Timer?
    nonisolated(unsafe) private var antiIdleTimer: Timer?
    nonisolated(unsafe) private var searchRefreshTask: Task<Void, Never>?

    /// 用户默认登录 shell（$SHELL），回退 /bin/zsh
    static let defaultShell: String = {
        ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }()

    init(initialWorkingDirectory: String? = nil, remoteHost: TunnelHostProfile? = nil) {
        self.initialWorkingDirectory = initialWorkingDirectory
        self.remoteHost = remoteHost
        if let remoteHost {
            self.shellTitle = remoteHost.name
        } else if let dir = initialWorkingDirectory {
            self.currentDirectory = dir
        }
    }

    deinit {
        reconnectTimer?.invalidate()
        antiIdleTimer?.invalidate()
        searchRefreshTask?.cancel()
        let path = askPassCleanup.withLock { current -> String? in
            let p = current
            current = nil
            return p
        }
        if let path {
            unlink(path)
        }
        let sockPath = controlPathCleanup.withLock { current -> String? in
            let p = current
            current = nil
            return p
        }
        if let sockPath {
            unlink(sockPath)
        }
    }

    /// 解析当前有效工作目录（供复制会话、分屏继承与文件面板同步；若无效或不存在则回退家目录）
    var resolvedWorkingDirectory: String {
        resolveWorkingDirectory(liveDirectory: liveProcessWorkingDirectory)
    }

    /// 尝试解析远程终端上报的当前目录（OSC 7 或 `user@host:/path` 标题）；拿不到时返回 nil（由 SFTP 默认打开远端家目录）
    var resolvedRemoteWorkingDirectory: String? {
        guard remoteHost != nil else { return nil }
        if let reported = currentDirectory.flatMap({ Self.cleanReportedPath($0) }) {
            return reported
        }
        if let titlePath = Self.pathFromWindowTitle(shellTitle), titlePath.hasPrefix("/") || titlePath == "~" || titlePath.hasPrefix("~/") {
            return titlePath
        }
        return nil
    }

    /// 根据实时进程目录与 shell 上报路径（OSC 7 / 窗口标题）解析最终工作目录
    func resolveWorkingDirectory(liveDirectory: String?) -> String {
        if remoteHost != nil {
            return NSHomeDirectory()
        }
        let reported = currentDirectory.flatMap { Self.cleanReportedPath($0) }
            ?? Self.pathFromWindowTitle(shellTitle).map { raw in
                if raw == "~" { return NSHomeDirectory() }
                if raw.hasPrefix("~/") { return NSHomeDirectory() + raw.dropFirst(1) }
                return raw
            }

        let candidate: String?
        if let liveDirectory {
            if let reported,
               Self.isExistingDirectory(reported),
               URL(fileURLWithPath: reported).standardized.resolvingSymlinksInPath().path
                == URL(fileURLWithPath: liveDirectory).standardized.resolvingSymlinksInPath().path {
                // 逻辑路径与内核真实路径指向同一目录时优先保留逻辑路径（保留符号链接名称）
                candidate = reported
            } else {
                candidate = liveDirectory
            }
        } else {
            candidate = reported ?? initialWorkingDirectory
        }

        if let dir = candidate, Self.isExistingDirectory(dir) {
            return dir
        }
        return NSHomeDirectory()
    }

    /// 查询当前本地 shell 进程在内核中的实时工作目录（未配置 OSC 7 的 shell 也能准确同步）
    var liveProcessWorkingDirectory: String? {
        guard remoteHost == nil,
              !shellExited,
              let pid = terminalView?.process?.shellPid,
              pid > 0 else {
            return nil
        }
        return Self.processWorkingDirectory(pid: pid)
    }

    /// 通过 `PROC_PIDVNODEPATHINFO` 读取指定进程的当前工作目录
    nonisolated static func processWorkingDirectory(pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let bytesRead = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size)
        guard bytesRead == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { rawBuffer -> String? in
            let bytes = rawBuffer.prefix(while: { $0 != 0 })
            guard !bytes.isEmpty else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
        guard let path, path.hasPrefix("/") else { return nil }
        return path
    }

    private static func isExistingDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: - 外观应用

    /// 按设置应用字体与配色（完整版：attach / 设置变更时用）
    /// - 重要：SwiftTerm 在视图布局/渲染循环启动后可能把引擎默认色打回出厂值，
    ///   `installColors` 写入的调色板对实时渲染路径不总生效；
    ///   OSC 4/10/11 走解析器状态通道（与 shell 输出同一路径），是可靠的应用方式。
    func applyAppearance(to view: LocalProcessTerminalView, force: Bool = false) {
        let settings = ShellPadSettings.shared
        let key = "\(settings.terminalFontFamily)|\(settings.terminalFontSize)|\(settings.terminalTheme)"
        if !force, appliedAppearanceKey == key {
            return
        }
        appliedAppearanceKey = key
        let size = CGFloat(settings.terminalFontSize)
        if !settings.terminalFontFamily.isEmpty,
           let namedFont = NSFont(name: settings.terminalFontFamily, size: size) {
            view.font = namedFont
        } else {
            view.font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        applyColors(to: view)
    }

    /// 仅重应用配色（sizeChanged 时用：不能碰字体，否则字体→布局→sizeChanged 无限递归栈溢出）
    func applyColors(to view: LocalProcessTerminalView) {
        let theme = TerminalTheme.theme(named: ShellPadSettings.shared.terminalTheme)
        view.nativeForegroundColor = theme.foreground
        view.nativeBackgroundColor = theme.background
        // 显式设置 layer 背景：OSC 11 的视图侧回声可能被 stale-guard 丢弃，
        // layer 背景是浅色主题可见性的最终兜底
        view.layer?.backgroundColor = theme.background.cgColor
        view.installColors(theme.ansi.map(Self.termColor))
        view.feed(text: Self.oscPaletteSequence(for: theme))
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

    /// 生成 OSC 4/10/11 调色板注入序列（走解析器路径，等价于应用直接应答调色板设置）
    static func oscPaletteSequence(for theme: TerminalTheme) -> String {
        func hex(_ ns: NSColor) -> String {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            ns.usingColorSpace(.sRGB)?.getRed(&r, green: &g, blue: &b, alpha: &a)
            return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        }
        var sequence = "\u{1b}]10;\(hex(theme.foreground))\u{1b}\\"
        sequence += "\u{1b}]11;\(hex(theme.background))\u{1b}\\"
        for (index, color) in theme.ansi.enumerated() {
            sequence += "\u{1b}]4;\(index);\(hex(color))\u{1b}\\"
        }
        return sequence
    }

    // MARK: - 生命周期

    /// 当前会话启动时间（用于判断是否为稳定连接后的断连，从而重置重试计数）
    private var sessionStartDate = Date()

    func attach(_ view: LocalProcessTerminalView) {
        terminalView = view
        view.setProcessOutputHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleSearchRefreshAfterOutput()
            }
        }
        startShell(in: view)
        applyAppearance(to: view, force: true)
    }

    private func startShell(in view: LocalProcessTerminalView) {
        stopTimers()
        isShuttingDown = false
        shellExited = false
        remoteConnectionState = .connected
        sessionStartDate = Date()
        lastUserInputDate = Date()
        pendingInsertedLineCount = 1
        cleanupAskPass()
        cleanupControlSocket()

        if let remoteHost {
            var env = Terminal.getEnvironmentVariables(termName: "xterm-256color") + ["CLICOLOR=1"]
            var useAskPass = false
            if remoteHost.authMethod == .password,
               let secret = TunnelSecretStore.shared.secret(for: remoteHost.id),
               !secret.isEmpty {
                let scriptURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("shellpad-ssh-askpass-\(UUID().uuidString).sh")
                let scriptBody = "#!/bin/sh\nprintf '%s\\n' \"$SHELLPAD_SSH_SECRET\"\n"
                if (try? Data(scriptBody.utf8).write(to: scriptURL, options: .atomic)) != nil {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
                    askPassCleanup.withLock { $0 = scriptURL.path }
                    env.append(contentsOf: [
                        "SSH_ASKPASS=\(scriptURL.path)",
                        "SSH_ASKPASS_REQUIRE=force",
                        "DISPLAY=shellpad:0",
                        "SHELLPAD_SSH_SECRET=\(secret)",
                    ])
                    useAskPass = true
                }
            }
            let socketPath = SSHTunnelManager.makeControlSocketPath()
            controlPathCleanup.withLock { $0 = socketPath }
            controlSocketPath = socketPath
            let sshArgs = SSHTunnelManager.buildInteractiveSSHArguments(
                for: remoteHost,
                useAskPass: useAskPass,
                controlPath: socketPath
            )
            view.startProcess(
                executable: "/usr/bin/ssh",
                args: sshArgs,
                environment: env,
                execName: "ssh",
                currentDirectory: NSHomeDirectory()
            )
            startAntiIdleTimerIfNeeded()
            return
        }

        let startDir = resolvedWorkingDirectory
        // 环境沿用 SwiftTerm 默认（TERM=xterm-256color、COLORTERM、LANG、USER/HOME 白名单），
        // 额外注入 CLICOLOR=1：与 Terminal.app 行为对齐，裸 zsh 机器上 ls 才会输出目录颜色；
        // 启动目录优先使用会话指定目录，否则回退家目录（App 进程 CWD 会随启动方式变化，Finder 启动时是 /）
        view.startProcess(
            executable: Self.defaultShell,
            args: ["-l"],
            environment: Terminal.getEnvironmentVariables(termName: "xterm-256color") + ["CLICOLOR=1"],
            execName: nil,
            currentDirectory: startDir
        )
    }

    /// 清理临时 askpass 脚本
    func cleanupAskPass() {
        let path = askPassCleanup.withLock { current -> String? in
            let p = current
            current = nil
            return p
        }
        if let path {
            unlink(path)
        }
    }

    /// 清理 ControlMaster socket 文件
    func cleanupControlSocket() {
        let path = controlPathCleanup.withLock { current -> String? in
            let p = current
            current = nil
            return p
        }
        if let path {
            unlink(path)
        }
        controlSocketPath = nil
    }

    /// 重开 shell：终止旧进程并重建终端视图
    func restartShell() {
        if remoteHost == nil {
            initialWorkingDirectory = resolvedWorkingDirectory
        }
        shutdownSession()
        sessionID = UUID()
    }

    /// 关闭会话（关闭标签页或分屏窗格时调用）：终止 shell 并释放视图
    func shutdownSession() {
        isShuttingDown = true
        stopTimers()
        searchRefreshTask?.cancel()
        searchRefreshTask = nil
        appliedAppearanceKey = nil
        pendingInsertedLineCount = 1
        cleanupAskPass()
        cleanupControlSocket()
        terminalView?.terminate()
        terminalView = nil
    }

    // MARK: - 远程 SSH 重连与防空闲保活

    /// 记录用户键盘/命令输入时间，重置防空闲心跳计时器
    func markUserInput() {
        lastUserInputDate = Date()
    }

    /// 进程退出处理（由 Coordinator 调用）
    func handleProcessTerminated(exitCode: Int32?) {
        shellExited = true
        cleanupAskPass()
        cleanupControlSocket()
        antiIdleTimer?.invalidate()
        antiIdleTimer = nil

        guard !isShuttingDown, isRemote else { return }

        if Date().timeIntervalSince(sessionStartDate) >= 15 {
            reconnectAttempt = 0
        }
        if Self.shouldAutoReconnect(isRemote: isRemote, exitCode: exitCode) {
            scheduleAutoReconnect(exitCode: exitCode)
        } else {
            remoteConnectionState = .disconnected(exitCode: exitCode, autoReconnectExhausted: false)
        }
    }

    /// 进程启动失败处理（由 Coordinator 调用）
    func handleProcessFailedToStart() {
        shellTitle = "启动失败"
        shellExited = true
        cleanupAskPass()
        cleanupControlSocket()
        antiIdleTimer?.invalidate()
        antiIdleTimer = nil

        guard !isShuttingDown, isRemote else { return }
        scheduleAutoReconnect(exitCode: nil)
    }

    /// 立即手动重连（重置自动重连次数）
    func reconnectNow() {
        stopTimers()
        reconnectAttempt = 0
        restartShell()
    }

    /// 取消自动重连，保留手动重连入口
    func cancelReconnect() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        if case .reconnecting(_, _, _, let exitCode) = remoteConnectionState {
            remoteConnectionState = .disconnected(exitCode: exitCode, autoReconnectExhausted: false)
        }
    }

    /// 关闭断连提示条
    func dismissDisconnectBanner() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        remoteConnectionState = .dismissed
    }

    /// 判断是否应自动重连：仅远程 SSH 会话且非主动正常退出（exitCode != 0）才自动重连
    static func shouldAutoReconnect(isRemote: Bool, exitCode: Int32?) -> Bool {
        guard isRemote else { return false }
        return exitCode != 0
    }

    /// 计算第 N 次（从 1 开始）重连前的退避等待秒数
    static func reconnectDelaySeconds(forAttempt attempt: Int) -> Int {
        switch attempt {
        case ...1: return 2
        case 2: return 4
        case 3: return 8
        default: return 15
        }
    }

    private func scheduleAutoReconnect(exitCode: Int32?) {
        reconnectTimer?.invalidate()
        reconnectTimer = nil

        let nextAttempt = reconnectAttempt + 1
        guard nextAttempt <= Self.maxAutoReconnectAttempts else {
            remoteConnectionState = .disconnected(exitCode: exitCode, autoReconnectExhausted: true)
            return
        }

        reconnectAttempt = nextAttempt
        var remaining = Self.reconnectDelaySeconds(forAttempt: nextAttempt)
        remoteConnectionState = .reconnecting(
            attempt: nextAttempt,
            maxAttempts: Self.maxAutoReconnectAttempts,
            secondsRemaining: remaining,
            exitCode: exitCode
        )

        reconnectTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self, !self.isShuttingDown else {
                    timer.invalidate()
                    return
                }
                remaining -= 1
                if remaining <= 0 {
                    timer.invalidate()
                    self.reconnectTimer = nil
                    self.restartShell()
                } else {
                    self.remoteConnectionState = .reconnecting(
                        attempt: nextAttempt,
                        maxAttempts: Self.maxAutoReconnectAttempts,
                        secondsRemaining: remaining,
                        exitCode: exitCode
                    )
                }
            }
        }
    }

    private func startAntiIdleTimerIfNeeded() {
        antiIdleTimer?.invalidate()
        antiIdleTimer = nil
        guard isRemote else { return }

        antiIdleTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self, !self.isShuttingDown, !self.shellExited, self.isRemote else {
                    timer.invalidate()
                    return
                }
                let settings = ShellPadSettings.shared
                guard settings.sshAntiIdleEnabled, let view = self.terminalView else { return }
                let interval = TimeInterval(settings.sshAntiIdleIntervalSeconds)
                guard Date().timeIntervalSince(self.lastUserInputDate) >= interval else { return }

                // 仅发送单个 NUL 字节，不会输入可见字符，也不会提交未回车的命令
                view.send([0x00])
                self.lastUserInputDate = Date()
            }
        }
    }

    private func stopTimers() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        antiIdleTimer?.invalidate()
        antiIdleTimer = nil
    }

    // MARK: - 标签页显示名

    /// 标签页显示名：`用户名@路径`（如 wjh@~/work）；远程 SSH 页签直接显示服务器名称。
    /// 路径优先取 OSC 7 上报的工作目录，回退解析 shell 标题（oh-my-zsh 风格 user@host:路径）；
    /// 家目录缩写为 ~，路径超长时省略左侧保留右侧（深层目录名可见）。
    var tabTitle: String {
        if let remoteHost {
            return Self.tailTruncate(remoteHost.name, max: Self.maxTabTitleLength)
        }
        let rawPath = currentDirectory.flatMap { Self.cleanReportedPath($0) }
            ?? Self.pathFromWindowTitle(shellTitle)
        guard var path = rawPath else {
            return Self.tailTruncate(shellTitle, max: Self.maxTabTitleLength)
        }
        let home = NSHomeDirectory()
        if path == home {
            path = "~"
        } else if path.hasPrefix(home + "/") {
            path = "~" + path.dropFirst(home.count)
        }
        return "\(NSUserName())@\(Self.tailTruncate(path, max: Self.maxTabTitleLength))"
    }

    /// 页签名最大长度（超出省略左侧）
    static let maxTabTitleLength = 24

    /// OSC 7 上报路径清理：file:// URL 还原为绝对路径
    static func cleanReportedPath(_ raw: String) -> String? {
        if raw.hasPrefix("file://") {
            return URL(string: raw)?.path
        }
        return raw.hasPrefix("/") ? raw : nil
    }

    /// 从 shell 窗口标题解析路径（兼容 oh-my-zsh 的 "user@host:dir" 格式）
    static func pathFromWindowTitle(_ title: String) -> String? {
        guard let atIndex = title.firstIndex(of: "@"),
              let colonIndex = title.firstIndex(of: ":"),
              colonIndex > atIndex else { return nil }
        let path = String(title[title.index(after: colonIndex)...])
        return (path.hasPrefix("/") || path.hasPrefix("~")) ? path : nil
    }

    /// 超长时省略左侧保留右侧："…" + 尾部
    static func tailTruncate(_ text: String, max: Int) -> String {
        guard text.count > max else { return text }
        return "…" + text.suffix(max - 1)
    }

    // MARK: - 输入注入

    /// 向终端发送原始文本
    func send(text: String) {
        terminalView?.send(txt: text)
    }

    /// 将输入焦点（第一响应者）切回终端视图
    func focusTerminal() {
        guard let view = terminalView, let window = view.window else { return }
        if window.firstResponder !== view {
            window.makeFirstResponder(view)
        }
    }

    /// 重置待清理的多行命令计数（用户在终端按回车提交或 Ctrl+C 中断后调用）
    func resetPendingInsertedLines() {
        pendingInsertedLineCount = 1
    }

    /// 统计命令文本在编辑器中占用的行数（换行符归一化后为换行数 + 1，至少为 1）
    static func lineCount(of command: String) -> Int {
        let normalized = command
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return normalized.filter { $0 == "\n" }.count + 1
    }

    /// 注入命令：Ctrl+U（\\u{15}）清掉半输入行；若上一条是括号粘贴填入的多行命令，
    /// 则重复 Backspace + Ctrl+U 逐行清空整个缓冲块。
    /// shell 开启括号粘贴模式（zsh/bash5 默认开启）时用 ESC[200~…ESC[201~ 包裹：
    /// 多行命令整体进入编辑缓冲（换行不触发执行），一次回车由 shell 完整解析，
    /// for 循环等跨行语法正确；未开启时退回逐字符注入（行为与旧版一致）。
    func insertCommand(_ command: String, executeNow: Bool) {
        markUserInput()
        let bracketed = terminalView?.terminalStateSnapshot().bracketedPasteMode ?? false
        send(text: Self.insertionPayload(
            command: command,
            executeNow: executeNow,
            bracketedPaste: bracketed,
            clearLineCount: pendingInsertedLineCount
        ))
        pendingInsertedLineCount = (!executeNow && bracketed) ? Self.lineCount(of: command) : 1
        focusTerminal()
        // 若刚从变量输入 sheet 关闭触发，延迟一帧确保 sheet 收起后焦点不被窗口抢走
        if terminalView?.window?.attachedSheet != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.focusTerminal()
            }
        }
    }

    static func insertionPayload(
        command: String,
        executeNow: Bool,
        bracketedPaste: Bool,
        clearLineCount: Int = 1
    ) -> String {
        let lines = max(1, clearLineCount)
        var payload = "\u{15}" + String(repeating: "\u{7f}\u{15}", count: lines - 1)
        if bracketedPaste {
            payload += "\u{1b}[200~" + command + "\u{1b}[201~"
        } else {
            payload += command
        }
        if executeNow {
            payload += "\n"
        }
        return payload
    }

    // MARK: - 终端内容查找

    /// 查找计数文案（如 "2 / 14"、"12 / 5000+"、"0 / 0"）
    var searchStatusText: String {
        guard !searchQuery.isEmpty else { return "" }
        guard !searchMatches.isEmpty else { return "0 / 0" }
        let current = (currentMatchIndex ?? 0) + 1
        let suffix = searchMatchesTruncated ? "+" : ""
        return "\(current) / \(searchMatches.count)\(suffix)"
    }

    /// 打开悬浮查找栏；若当前有单行选区则自动预填，并聚焦输入框
    func openSearch() {
        isSearchPresented = true
        if let selected = terminalView?.getSelection()?
            .trimmingCharacters(in: .newlines),
           !selected.isEmpty,
           !selected.contains("\n") {
            searchQuery = selected
        }
        searchFocusTrigger &+= 1
        if searchQuery.isEmpty {
            clearSearchResults()
        } else {
            performSearch(autoScroll: true, preserveCurrentIfPossible: false)
        }
    }

    /// 关闭查找栏、清除全部高亮并将焦点还给终端
    func closeSearch() {
        isSearchPresented = false
        searchRefreshTask?.cancel()
        searchRefreshTask = nil
        clearSearchResults()
        focusTerminal()
    }

    /// 更新查找关键字并实时全量高亮
    func updateSearchQuery(_ query: String) {
        guard searchQuery != query else { return }
        searchQuery = query
        if query.isEmpty {
            clearSearchResults()
        } else {
            performSearch(autoScroll: true, preserveCurrentIfPossible: false)
        }
    }

    /// 切换大小写敏感并重新扫描
    func toggleSearchCaseSensitive() {
        searchCaseSensitive.toggle()
        if !searchQuery.isEmpty {
            performSearch(autoScroll: true, preserveCurrentIfPossible: false)
        }
    }

    /// 查找下一个匹配项（支持环绕）
    func findNextMatch() {
        stepMatch(forward: true)
    }

    /// 查找上一个匹配项（支持环绕）
    func findPreviousMatch() {
        stepMatch(forward: false)
    }

    /// 标签切换或视图重新挂载后同步当前查找高亮
    func syncSearchHighlights() {
        guard isSearchPresented, !searchMatches.isEmpty else {
            (terminalView as? FocusAwareTerminalView)?.updateSearchHighlights(matches: [], activeIndex: nil)
            return
        }
        (terminalView as? FocusAwareTerminalView)?.updateSearchHighlights(
            matches: searchMatches,
            activeIndex: currentMatchIndex
        )
    }

    /// 终端尺寸变更（可能引发软换行重排）时防抖重算匹配坐标
    func handleTerminalFrameChanged() {
        guard isSearchPresented, !searchQuery.isEmpty else { return }
        scheduleSearchRefreshAfterOutput()
    }

    private func stepMatch(forward: Bool) {
        if !isSearchPresented {
            if searchQuery.isEmpty {
                openSearch()
                return
            }
            isSearchPresented = true
            performSearch(autoScroll: false, preserveCurrentIfPossible: true)
        } else if searchMatches.isEmpty, !searchQuery.isEmpty {
            performSearch(autoScroll: false, preserveCurrentIfPossible: false)
        }

        guard let nextIndex = TerminalSearchEngine.nextMatchIndex(
            current: currentMatchIndex,
            count: searchMatches.count,
            forward: forward
        ) else {
            return
        }

        currentMatchIndex = nextIndex
        scrollToCurrentMatch()
        (terminalView as? FocusAwareTerminalView)?.updateSearchHighlights(
            matches: searchMatches,
            activeIndex: currentMatchIndex
        )
    }

    private func scheduleSearchRefreshAfterOutput() {
        guard isSearchPresented, !searchQuery.isEmpty else { return }
        searchRefreshTask?.cancel()
        searchRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, !Task.isCancelled else { return }
            guard self.isSearchPresented, !self.searchQuery.isEmpty else { return }
            self.performSearch(autoScroll: false, preserveCurrentIfPossible: true)
        }
    }

    private func clearSearchResults() {
        searchMatches = []
        currentMatchIndex = nil
        searchMatchesTruncated = false
        (terminalView as? FocusAwareTerminalView)?.updateSearchHighlights(matches: [], activeIndex: nil)
    }

    private func performSearch(autoScroll: Bool, preserveCurrentIfPossible: Bool) {
        guard !searchQuery.isEmpty,
              let view = terminalView,
              let content = view.terminalContentSnapshot(region: .all, buffer: .active) else {
            clearSearchResults()
            return
        }

        let previousMatch: TerminalSearchMatch? = {
            guard let idx = currentMatchIndex, idx >= 0, idx < searchMatches.count else { return nil }
            return searchMatches[idx]
        }()
        let previousIndex = currentMatchIndex

        let searchRows = content.rows.enumerated().map { rowIndex, row in
            TerminalSearchRow(
                bufferRow: rowIndex,
                isWrapped: row.isWrapped,
                cells: row.cells.map { TerminalSearchCell(text: $0.text, width: $0.width) }
            )
        }

        let outcome = TerminalSearchEngine.search(
            query: searchQuery,
            in: searchRows,
            caseSensitive: searchCaseSensitive
        )

        searchMatches = outcome.matches
        searchMatchesTruncated = outcome.truncated

        let state = view.terminalStateSnapshot()
        if outcome.matches.isEmpty {
            currentMatchIndex = nil
        } else if preserveCurrentIfPossible {
            if let previousMatch,
               let sameIndex = outcome.matches.firstIndex(where: {
                   $0.primaryRow == previousMatch.primaryRow && $0.startCol == previousMatch.startCol
               }) {
                currentMatchIndex = sameIndex
            } else if let previousIndex {
                currentMatchIndex = max(0, min(previousIndex, outcome.matches.count - 1))
            } else {
                let viewportRange = state.viewportRow..<(state.viewportRow + max(1, state.dimensions.rows))
                currentMatchIndex = TerminalSearchEngine.initialMatchIndex(
                    in: outcome.matches,
                    viewportRowRange: viewportRange
                )
            }
        } else {
            let viewportRange = state.viewportRow..<(state.viewportRow + max(1, state.dimensions.rows))
            currentMatchIndex = TerminalSearchEngine.initialMatchIndex(
                in: outcome.matches,
                viewportRowRange: viewportRange
            )
        }

        if autoScroll {
            scrollToCurrentMatch(
                totalRows: content.rows.count,
                isAlternateBuffer: content.inputState.isAlternateBuffer,
                state: state
            )
        }

        (view as? FocusAwareTerminalView)?.updateSearchHighlights(
            matches: searchMatches,
            activeIndex: currentMatchIndex
        )
    }

    private func scrollToCurrentMatch(
        totalRows: Int? = nil,
        isAlternateBuffer: Bool? = nil,
        state cachedState: TerminalViewStateSnapshot? = nil
    ) {
        guard let view = terminalView,
              let idx = currentMatchIndex,
              idx >= 0,
              idx < searchMatches.count else {
            return
        }

        let isAlt: Bool
        if let isAlternateBuffer {
            isAlt = isAlternateBuffer
        } else {
            isAlt = view.terminalInputStateSnapshot()?.isAlternateBuffer ?? false
        }
        guard !isAlt else { return }

        let resolvedTotalRows: Int
        if let totalRows {
            resolvedTotalRows = totalRows
        } else if let content = view.terminalContentSnapshot(region: .all, buffer: .active) {
            resolvedTotalRows = content.rows.count
        } else {
            return
        }

        let state = cachedState ?? view.terminalStateSnapshot()
        if let target = TerminalSearchEngine.scrollTargetRow(
            forMatchRow: searchMatches[idx].primaryRow,
            viewportRow: state.viewportRow,
            visibleRows: state.dimensions.rows,
            totalRows: resolvedTotalRows
        ) {
            view.scrollTo(row: target)
        }
    }
}
