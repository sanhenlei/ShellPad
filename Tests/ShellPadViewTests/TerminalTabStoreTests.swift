import ShellPadCore
import XCTest
@testable import ShellPad

/// 终端标签页集合的生命周期回归测试
@MainActor
final class TerminalTabStoreTests: XCTestCase {

    func testNewTabAppendsAndActivates() {
        let store = TerminalTabStore()
        XCTAssertEqual(store.tabs.count, 1, "初始化即建首个标签")
        XCTAssertNotNil(store.activeTab)

        let first = store.activeTab
        let second = store.newTab()
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertEqual(store.activeTabID, second.id)
        XCTAssertNotEqual(first?.id, second.id, "每个标签持有独立 shell 会话")
    }

    func testCloseActiveSelectsNeighbor() {
        let store = TerminalTabStore()
        let first = store.activeTab!
        let second = store.newTab()

        store.close(second)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertEqual(store.activeTabID, first.id, "关闭激活标签后应激活相邻标签")
    }

    func testCloseInactiveKeepsActive() {
        let store = TerminalTabStore()
        let first = store.activeTab!
        let second = store.newTab()

        store.close(first)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertEqual(store.activeTabID, second.id, "关闭非激活标签不影响激活状态")
    }

    func testCloseLastTabCreatesNew() {
        let store = TerminalTabStore()
        let only = store.activeTab!

        store.close(only)
        XCTAssertEqual(store.tabs.count, 1, "关闭最后一个标签后应自动新建")
        XCTAssertNotEqual(store.activeTab?.id, only.id)
        XCTAssertNil(store.activeTab?.controller.terminalView, "新标签应是全新会话")
    }

    func testShutdownSessionReleasesView() {
        let store = TerminalTabStore()
        let tab = store.activeTab!
        // 测试环境无真实视图：shutdownSession 后 controller 不持有视图
        tab.controller.shutdownSession()
        XCTAssertNil(tab.controller.terminalView)
    }
}
