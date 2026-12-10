import AppKit
import SwiftTerm
import XCTest
@testable import ShellPad

@MainActor
final class TerminalSearchControllerTests: XCTestCase {
    func testSearchFindNextPreviousCaseSensitiveAndClose() {
        let controller = TerminalController()
        let view = FocusAwareTerminalView(
            frame: NSRect(x: 0, y: 0, width: 640, height: 320),
            font: nil,
            options: TerminalOptions()
        )
        controller.attach(view)
        defer { controller.shutdownSession() }

        view.feed(text: "alpha beta ALPHA\r\n中文测试 alpha 结束\r\n")

        controller.openSearch()
        XCTAssertTrue(controller.isSearchPresented)
        XCTAssertEqual(controller.searchStatusText, "")

        controller.updateSearchQuery("alpha")
        XCTAssertEqual(controller.searchMatches.count, 3)
        XCTAssertEqual(controller.currentMatchIndex, 0)
        XCTAssertEqual(controller.searchStatusText, "1 / 3")

        controller.findNextMatch()
        XCTAssertEqual(controller.currentMatchIndex, 1)
        XCTAssertEqual(controller.searchStatusText, "2 / 3")

        controller.findNextMatch()
        XCTAssertEqual(controller.currentMatchIndex, 2)
        XCTAssertEqual(controller.searchStatusText, "3 / 3")

        // 环绕回到第 1 个
        controller.findNextMatch()
        XCTAssertEqual(controller.currentMatchIndex, 0)
        XCTAssertEqual(controller.searchStatusText, "1 / 3")

        // 向上环绕到最后一个
        controller.findPreviousMatch()
        XCTAssertEqual(controller.currentMatchIndex, 2)
        XCTAssertEqual(controller.searchStatusText, "3 / 3")

        // 切换区分大小写：只剩小写的 2 处
        controller.toggleSearchCaseSensitive()
        XCTAssertTrue(controller.searchCaseSensitive)
        XCTAssertEqual(controller.searchMatches.count, 2)
        XCTAssertEqual(controller.searchStatusText, "1 / 2")

        // 中文查找
        controller.updateSearchQuery("中文测试")
        XCTAssertEqual(controller.searchMatches.count, 1)
        XCTAssertEqual(controller.searchStatusText, "1 / 1")

        // 无匹配
        controller.updateSearchQuery("not_found_xyz")
        XCTAssertTrue(controller.searchMatches.isEmpty)
        XCTAssertNil(controller.currentMatchIndex)
        XCTAssertEqual(controller.searchStatusText, "0 / 0")

        // 关闭清理
        controller.closeSearch()
        XCTAssertFalse(controller.isSearchPresented)
        XCTAssertTrue(controller.searchMatches.isEmpty)
        XCTAssertNil(controller.currentMatchIndex)
    }
}
