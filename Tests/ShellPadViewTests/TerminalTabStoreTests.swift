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

    func testDuplicateTabInsertsAdjacentAndInheritsWorkingDirectory() {
        let store = TerminalTabStore()
        let first = store.activeTab!
        let tmpDir = NSTemporaryDirectory()
        first.primaryController.currentDirectory = tmpDir
        _ = store.newTab()

        let duplicated = store.duplicate(first)
        XCTAssertEqual(store.tabs.count, 3)
        XCTAssertEqual(store.tabs[1].id, duplicated.id, "复制的会话应紧挨在源标签右侧")
        XCTAssertEqual(store.activeTabID, duplicated.id, "复制后应激活新标签")
        XCTAssertEqual(duplicated.controller.initialWorkingDirectory, first.controller.resolvedWorkingDirectory)
    }

    func testSplitTabCreatesSecondaryPaneAndFocusesIt() {
        let store = TerminalTabStore()
        let tab = store.activeTab!
        XCTAssertFalse(tab.isSplit)
        XCTAssertTrue(tab.isPrimaryFocused)

        store.split(tab, direction: .right)
        XCTAssertTrue(tab.isSplit)
        XCTAssertEqual(tab.splitDirection, .right)
        XCTAssertNotNil(tab.secondaryController)
        XCTAssertFalse(tab.isPrimaryFocused, "拆分后默认聚焦新拆出的子窗格")
        XCTAssertTrue(tab.controller === tab.secondaryController, "tab.controller 应指向当前激活的拆分子窗格")

        // 切换拆分方向复用副窗格
        let secondary = tab.secondaryController
        store.split(tab, direction: .bottom)
        XCTAssertEqual(tab.splitDirection, .bottom)
        XCTAssertTrue(tab.secondaryController === secondary)

        // 关闭主窗格时副窗格晋升为主窗格
        tab.closeSplitPane(isPrimary: true)
        XCTAssertFalse(tab.isSplit)
        XCTAssertTrue(tab.primaryController === secondary)
        XCTAssertTrue(tab.isPrimaryFocused)
    }

    func testCloseOthersKeepsOnlyTargetTab() {
        let store = TerminalTabStore()
        let first = store.activeTab!
        let second = store.newTab()
        let third = store.newTab()
        XCTAssertEqual(store.tabs.count, 3)

        store.closeOthers(keeping: second)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertEqual(store.tabs.first?.id, second.id)
        XCTAssertEqual(store.activeTabID, second.id)
        _ = (first, third)
    }

    func testHandleCloseCommandClosesTabsOrRequestsQuitOnLastTab() {
        let store = TerminalTabStore()
        let first = store.activeTab!
        let second = store.newTab()

        // 1. 若当前标签有拆分子窗格且焦点在副窗格，⌘W 优先关闭副窗格
        store.split(second, direction: .left)
        XCTAssertTrue(second.isSplit)
        store.handleCloseCommand()
        XCTAssertFalse(second.isSplit, "⌘W 应先关闭激活的拆分子窗格")
        XCTAssertEqual(store.tabs.count, 2, "标签本身不应被关闭")
        XCTAssertFalse(store.showQuitConfirmation)

        // 2. 多标签时 ⌘W 关闭当前标签
        store.handleCloseCommand()
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertEqual(store.activeTabID, first.id)
        XCTAssertFalse(store.showQuitConfirmation)

        // 3. 仅剩最后一个单窗格标签时 ⌘W 触发退出确认弹窗，不销毁该标签
        store.handleCloseCommand()
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertTrue(store.showQuitConfirmation)
    }

    func testNewRemoteTabAndDuplicateInheritsRemoteHost() {
        let store = TerminalTabStore()
        let host = TunnelHostProfile(
            name: "测试跳板机",
            source: .custom,
            host: "192.0.2.15",
            port: 2222,
            username: "ops"
        )

        let remoteTab = store.newRemoteTab(host: host)
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertEqual(store.activeTabID, remoteTab.id)
        XCTAssertTrue(remoteTab.controller.isRemote)
        XCTAssertEqual(remoteTab.controller.remoteHost, host)
        XCTAssertEqual(remoteTab.controller.tabTitle, "测试跳板机")

        let duplicated = store.duplicate(remoteTab)
        XCTAssertEqual(store.tabs.count, 3)
        XCTAssertTrue(duplicated.controller.isRemote)
        XCTAssertEqual(duplicated.controller.remoteHost, host, "复制远程会话页签应继承相同的远程服务器配置")
    }

    func testResolveDirectoriesHandlesFoldersFilesDeduplicationAndShellPadURL() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("shellpad-open-test-\(UUID().uuidString)", isDirectory: true)
        let dirA = root.appendingPathComponent("dirA", isDirectory: true)
        let dirB = root.appendingPathComponent("dirB", isDirectory: true)
        try fm.createDirectory(at: dirA, withIntermediateDirectories: true)
        try fm.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let fileA1 = dirA.appendingPathComponent("a1.txt")
        let fileA2 = dirA.appendingPathComponent("a2.txt")
        let fileB1 = dirB.appendingPathComponent("b1.log")
        try Data("1".utf8).write(to: fileA1)
        try Data("2".utf8).write(to: fileA2)
        try Data("3".utf8).write(to: fileB1)

        let missing = root.appendingPathComponent("does-not-exist")
        var components = URLComponents()
        components.scheme = "shellpad"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "path", value: fileB1.path)]
        let customURL = components.url!

        let resolved = ShellPadURLRouter.resolveDirectories(from: [
            fileA1,
            fileA2,
            dirA,
            missing,
            customURL,
        ])

        XCTAssertEqual(resolved, [dirA.standardizedFileURL.path, dirB.standardizedFileURL.path])
    }

    func testOpenExternalDirectoriesReusesColdLaunchTabOrCreatesNewTabsWhenWindowExists() {
        // 1. 冷启动尚无窗口（hasExistingWindow == false）：首个目录复用唯一未启动的初始标签，第二个目录新建
        let coldStore = TerminalTabStore()
        let firstColdTab = coldStore.activeTab!
        coldStore.openExternalDirectories(["/tmp/a", "/tmp/b"], hasExistingWindow: false)
        XCTAssertEqual(coldStore.tabs.count, 2)
        XCTAssertTrue(coldStore.tabs[0] === firstColdTab)
        XCTAssertEqual(coldStore.tabs[0].primaryController.initialWorkingDirectory, "/tmp/a")
        XCTAssertEqual(coldStore.tabs[1].primaryController.initialWorkingDirectory, "/tmp/b")
        XCTAssertEqual(coldStore.activeTabID, coldStore.tabs[1].id)

        // 2. 已有打开窗口（hasExistingWindow == true）：即使首标签未 attach，也一律新建标签并激活
        let warmStore = TerminalTabStore()
        let existingTab = warmStore.activeTab!
        warmStore.openExternalDirectories(["/tmp/c"], hasExistingWindow: true)
        XCTAssertEqual(warmStore.tabs.count, 2)
        XCTAssertNil(existingTab.primaryController.initialWorkingDirectory)
        XCTAssertEqual(warmStore.activeTab?.primaryController.initialWorkingDirectory, "/tmp/c")
    }

    func testExtractFileURLsFromAppleEventDescriptorSingleAndList() {
        let singleURL = URL(fileURLWithPath: "/tmp/本地需求开发 2")
        let singleDescriptor = NSAppleEventDescriptor(fileURL: singleURL)
        let extractedSingle = AppDelegate.extractFileURLs(from: singleDescriptor)
        XCTAssertEqual(extractedSingle.map(\.path), [singleURL.path])

        let listDescriptor = NSAppleEventDescriptor.list()
        let url1 = URL(fileURLWithPath: "/tmp/海南性能平台/本地需求开发")
        let url2 = URL(fileURLWithPath: "/tmp/notes/readme.md")
        listDescriptor.insert(NSAppleEventDescriptor(fileURL: url1), at: 1)
        listDescriptor.insert(NSAppleEventDescriptor(fileURL: url2), at: 2)
        let extractedList = AppDelegate.extractFileURLs(from: listDescriptor)
        XCTAssertEqual(extractedList.map(\.path), [url1.path, url2.path])

        let emptyList = NSAppleEventDescriptor.list()
        XCTAssertTrue(AppDelegate.extractFileURLs(from: emptyList).isEmpty)
    }
}
