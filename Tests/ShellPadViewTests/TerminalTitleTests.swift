import ShellPadCore
import XCTest
@testable import ShellPad

/// 终端标签页显示名（用户名@路径）的逻辑回归测试
@MainActor
final class TerminalTitleTests: XCTestCase {

    // MARK: - tailTruncate：超长省略左侧保留右侧

    func testTailTruncate() {
        XCTAssertEqual(TerminalController.tailTruncate("abc", max: 24), "abc", "未超长原样返回")
        XCTAssertEqual(TerminalController.tailTruncate("abcdefghijkl", max: 8), "…fghijkl", "超长省略左侧保留右侧")
        XCTAssertEqual(TerminalController.tailTruncate("abcdefghijkl", max: 12).count, 12)
        XCTAssertEqual(TerminalController.tailTruncate("abcdefghijkl", max: 12), "abcdefghijkl")
    }

    // MARK: - 从 shell 标题解析路径（oh-my-zsh user@host:dir）

    func testPathFromWindowTitle() {
        XCTAssertEqual(TerminalController.pathFromWindowTitle("wjh@wxl:/Users/wjh/work"), "/Users/wjh/work")
        XCTAssertEqual(TerminalController.pathFromWindowTitle("wjh@wxl:~/work"), "~/work")
        XCTAssertNil(TerminalController.pathFromWindowTitle("wjh@wxl"), "无冒号返回 nil")
        XCTAssertNil(TerminalController.pathFromWindowTitle("vim src/main.swift"), "非 user@host:dir 格式返回 nil")
        XCTAssertNil(TerminalController.pathFromWindowTitle("wjh@wxl:notapath"), "冒号后非路径返回 nil")
    }

    // MARK: - OSC 7 上报路径清理

    func testCleanReportedPath() {
        XCTAssertEqual(TerminalController.cleanReportedPath("/Users/wjh/work"), "/Users/wjh/work")
        XCTAssertEqual(
            TerminalController.cleanReportedPath("file:///Users/wjh/work"),
            "/Users/wjh/work", "file:// URL 还原为绝对路径")
        XCTAssertNil(TerminalController.cleanReportedPath("relative/path"))
    }

    // MARK: - tabTitle 组合：用户名@路径，家目录缩写 ~

    func testTabTitleUsesCurrentDirectoryWithHomeAbbreviation() {
        let controller = TerminalController()
        controller.currentDirectory = NSHomeDirectory() + "/work/Project"

        XCTAssertEqual(controller.tabTitle, "\(NSUserName())@~/work/Project")
    }

    func testTabTitleHomeItself() {
        let controller = TerminalController()
        controller.currentDirectory = NSHomeDirectory()
        XCTAssertEqual(controller.tabTitle, "\(NSUserName())@~")
    }

    func testTabTitleFallsBackToWindowTitlePath() {
        let controller = TerminalController()
        controller.shellTitle = "wjh@wxl:/Users/wjh/work"
        controller.currentDirectory = nil

        XCTAssertEqual(controller.tabTitle, "\(NSUserName())@\(TerminalController.tailTruncate("/Users/wjh/work", max: 24))")
    }

    func testTabTitleFallsBackToTruncatedShellTitle() {
        let controller = TerminalController()
        controller.shellTitle = "vim src/main.swift"
        controller.currentDirectory = nil

        XCTAssertEqual(controller.tabTitle, "vim src/main.swift", "无路径信息时显示标题原文（未超长）")
    }

    func testTabTitlePathLeftTruncated() {
        let controller = TerminalController()
        let deep = NSHomeDirectory() + "/work/Project/myProject/ShellPad/Sources/ShellPad/Terminal"
        controller.currentDirectory = deep

        let title = controller.tabTitle
        XCTAssertTrue(title.hasPrefix("\(NSUserName())@…"), "超长路径应省略左侧")
        XCTAssertTrue(title.hasSuffix("Terminal"), "右侧应保留深层目录")
        XCTAssertLessThanOrEqual(title.count - NSUserName().count - 1, TerminalController.maxTabTitleLength)
    }
}
