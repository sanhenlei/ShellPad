import AppKit
import Carbon.HIToolbox
import SwiftTerm
import XCTest
@testable import ShellPad

/// 命令注入 payload 的括号粘贴回归测试
@MainActor
final class InsertionPayloadTests: XCTestCase {

    func testBracketedFillWithoutExecute() {
        let payload = TerminalController.insertionPayload(
            command: "echo a\necho b", executeNow: false, bracketedPaste: true)
        XCTAssertEqual(payload, "\u{15}\u{1b}[200~echo a\necho b\u{1b}[201~",
                       "括号模式：整体进入缓冲且不追加换行")
        XCTAssertFalse(payload.hasSuffix("\n"), "填入模式不应触发执行")
    }

    func testBracketedExecuteAppendsSingleNewline() {
        let payload = TerminalController.insertionPayload(
            command: "echo a\necho b", executeNow: true, bracketedPaste: true)
        XCTAssertEqual(payload, "\u{1b}[200~echo a\necho b\u{1b}[201~\n".insertingCtrlU(),
                       "执行模式：整段进入缓冲后仅一次回车")
    }

    func testNonBracketedKeepsLegacyBehavior() {
        let payload = TerminalController.insertionPayload(
            command: "echo hi", executeNow: true, bracketedPaste: false)
        XCTAssertEqual(payload, "\u{15}echo hi\n")

        let fillOnly = TerminalController.insertionPayload(
            command: "echo hi", executeNow: false, bracketedPaste: false)
        XCTAssertEqual(fillOnly, "\u{15}echo hi")
    }

    func testClearLineCountGeneratesMultilineClearPrefix() {
        XCTAssertEqual(
            TerminalController.insertionPayload(
                command: "ls", executeNow: false, bracketedPaste: true, clearLineCount: 1),
            "\u{15}\u{1b}[200~ls\u{1b}[201~"
        )
        XCTAssertEqual(
            TerminalController.insertionPayload(
                command: "ls", executeNow: false, bracketedPaste: true, clearLineCount: 3),
            "\u{15}\u{7f}\u{15}\u{7f}\u{15}\u{1b}[200~ls\u{1b}[201~"
        )
    }

    func testLineCountCountsUnixWindowsAndTrailingNewlines() {
        XCTAssertEqual(TerminalController.lineCount(of: "echo hi"), 1)
        XCTAssertEqual(TerminalController.lineCount(of: "a\nb\nc"), 3)
        XCTAssertEqual(TerminalController.lineCount(of: "a\nb\nc\n"), 4)
        XCTAssertEqual(TerminalController.lineCount(of: "a\r\nb\r\nc"), 3)
    }

    func testControllerTracksAndResetsPendingMultilineCount() {
        let controller = TerminalController()
        let view = FocusAwareTerminalView(
            frame: NSRect(x: 0, y: 0, width: 640, height: 320),
            font: nil,
            options: TerminalOptions()
        )
        controller.attach(view)
        defer { controller.shutdownSession() }

        // 开启 bracketed paste 模式（DECSET 2004）
        view.feed(text: "\u{1b}[?2004h")
        XCTAssertEqual(controller.pendingInsertedLineCount, 1)

        controller.insertCommand("echo 1\necho 2\necho 3", executeNow: false)
        XCTAssertEqual(controller.pendingInsertedLineCount, 3)

        controller.insertCommand("echo single", executeNow: false)
        XCTAssertEqual(controller.pendingInsertedLineCount, 1)

        controller.insertCommand("echo a\necho b", executeNow: false)
        XCTAssertEqual(controller.pendingInsertedLineCount, 2)
        controller.resetPendingInsertedLines()
        XCTAssertEqual(controller.pendingInsertedLineCount, 1)

        controller.insertCommand("echo a\necho b", executeNow: true)
        XCTAssertEqual(controller.pendingInsertedLineCount, 1)

        XCTAssertTrue(FocusAwareTerminalView.shouldResetPendingMultiline(
            keyCode: UInt16(kVK_Return), modifiers: [], hasMarkedText: false))
        XCTAssertTrue(FocusAwareTerminalView.shouldResetPendingMultiline(
            keyCode: UInt16(kVK_ANSI_KeypadEnter), modifiers: [], hasMarkedText: false))
        XCTAssertTrue(FocusAwareTerminalView.shouldResetPendingMultiline(
            keyCode: UInt16(kVK_ANSI_C), modifiers: [.control], hasMarkedText: false))
        XCTAssertFalse(FocusAwareTerminalView.shouldResetPendingMultiline(
            keyCode: UInt16(kVK_Return), modifiers: [], hasMarkedText: true))
        XCTAssertFalse(FocusAwareTerminalView.shouldResetPendingMultiline(
            keyCode: UInt16(kVK_ANSI_A), modifiers: [], hasMarkedText: false))
    }
}

private extension String {
    /// 测试可读性辅助：前置 Ctrl+U
    func insertingCtrlU() -> String {
        "\u{15}" + self
    }
}
