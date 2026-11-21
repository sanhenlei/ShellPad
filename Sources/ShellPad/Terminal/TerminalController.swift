import Foundation
import SwiftTerm

/// 终端控制器：持有当前 `LocalProcessTerminalView` 的引用，
/// 供侧栏命令注入、重开 shell、窗口标题联动等操作使用。
@MainActor
final class TerminalController: ObservableObject {
    /// 当前 shell 标题（由 OSC 0/2 转义序列更新，如 "user@host — zsh"）
    @Published var shellTitle: String = "shell"
    /// shell 是否已退出
    @Published var shellExited = false
    /// 当前工作目录（OSC 7，需要 shell 集成支持，可能为 nil）
    @Published var currentDirectory: String?

    /// 终端视图标识：重开 shell 时更换 id 让 SwiftUI 重建视图
    @Published private(set) var sessionID = UUID()

    weak var terminalView: LocalProcessTerminalView?

    /// 用户默认登录 shell（$SHELL），回退 /bin/zsh
    static let defaultShell: String = {
        ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }()

    // MARK: - 生命周期

    func attach(_ view: LocalProcessTerminalView) {
        terminalView = view
        startShell(in: view)
    }

    private func startShell(in view: LocalProcessTerminalView) {
        shellExited = false
        // environment 传 nil：由 SwiftTerm 注入默认环境（含 TERM=xterm-256color）并继承父进程
        view.startProcess(
            executable: Self.defaultShell,
            args: ["-l"],
            environment: nil,
            execName: nil
        )
    }

    /// 重开 shell：终止旧进程并重建终端视图
    func restartShell() {
        terminalView?.terminate()
        sessionID = UUID()
    }

    // MARK: - 输入注入

    /// 向终端发送原始文本
    func send(text: String) {
        terminalView?.send(txt: text)
    }

    /// 注入命令：Ctrl+U（\\u{15}）清掉半输入行，executeNow 时追加换行立即执行
    func insertCommand(_ command: String, executeNow: Bool) {
        let payload = "\u{15}" + command + (executeNow ? "\n" : "")
        send(text: payload)
    }
}
