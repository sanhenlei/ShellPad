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
}

private extension String {
    /// 测试可读性辅助：前置 Ctrl+U
    func insertingCtrlU() -> String {
        "\u{15}" + self
    }
}
