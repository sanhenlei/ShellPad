import XCTest
@testable import ShellPadCore

@MainActor
final class FavoriteDirectoriesTests: XCTestCase {
    var root: URL!
    var suiteName: String!
    var defaults: UserDefaults!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShellPadFavDirTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "com.shellpad.tests.favdirs.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    func testNormalizeAbbreviateAndDisplayNameDisambiguation() {
        let home = "/Users/tester"
        XCTAssertEqual(FavoriteDirectoriesStore.normalizePath("~/work/Project/", homeDirectory: home), "/Users/tester/work/Project")
        XCTAssertEqual(FavoriteDirectoriesStore.normalizePath("~", homeDirectory: home), "/Users/tester")
        XCTAssertEqual(FavoriteDirectoriesStore.normalizePath("/", homeDirectory: home), "/")

        XCTAssertEqual(FavoriteDirectoriesStore.abbreviatePath("/Users/tester/work/Project", homeDirectory: home), "~/work/Project")
        XCTAssertEqual(FavoriteDirectoriesStore.abbreviatePath("/opt/app", homeDirectory: home), "/opt/app")

        let pathsUnique = ["/Users/tester/work/Project", "/Users/tester/work/Project/frontground"]
        XCTAssertEqual(FavoriteDirectoriesStore.displayName(for: pathsUnique[0], among: pathsUnique, homeDirectory: home), "Project")
        XCTAssertEqual(FavoriteDirectoriesStore.displayName(for: pathsUnique[1], among: pathsUnique, homeDirectory: home), "frontground")

        let pathsDuplicateLast = ["/Users/tester/work/a/web", "/Users/tester/work/b/web"]
        XCTAssertEqual(FavoriteDirectoriesStore.displayName(for: pathsDuplicateLast[0], among: pathsDuplicateLast, homeDirectory: home), "a/web")
        XCTAssertEqual(FavoriteDirectoriesStore.displayName(for: pathsDuplicateLast[1], among: pathsDuplicateLast, homeDirectory: home), "b/web")
    }

    func testListSubdirectoriesFiltersFilesAndHiddenIncludesSymlinkDir() throws {
        let fm = FileManager.default
        let project = root.appendingPathComponent("Project", isDirectory: true)
        let external = root.appendingPathComponent("ExternalTarget", isDirectory: true)
        try fm.createDirectory(at: project.appendingPathComponent("frontground", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: project.appendingPathComponent("background", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: project.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: project.appendingPathComponent("README.md"))
        try fm.createSymbolicLink(at: project.appendingPathComponent("linked-repo"), withDestinationURL: external)

        let scan = FavoriteDirectoriesStore.listSubdirectories(atPath: project.path)
        XCTAssertTrue(scan.exists)
        XCTAssertEqual(scan.children.map(\.name), ["background", "frontground", "linked-repo"])

        let missing = FavoriteDirectoriesStore.listSubdirectories(atPath: root.appendingPathComponent("missing").path)
        XCTAssertFalse(missing.exists)
        XCTAssertTrue(missing.children.isEmpty)
    }

    func testReorderFilterAndCdCommand() {
        let list = ["/a", "/b", "/c"]
        XCTAssertEqual(FavoriteDirectoriesStore.reorder(list, moving: "/c", to: "/a"), ["/c", "/a", "/b"])
        XCTAssertEqual(FavoriteDirectoriesStore.reorder(list, moving: "/a", to: "/c"), ["/b", "/c", "/a"])
        XCTAssertEqual(FavoriteDirectoriesStore.reorder(list, moving: "/a", to: "/a"), list)

        let groups = [
            FavoriteDirectoryGroup(
                path: "/work/frontground",
                displayName: "frontground",
                exists: true,
                children: [
                    FavoriteDirectoryChild(name: "Magic.Api.Web", path: "/work/frontground/Magic.Api.Web"),
                    FavoriteDirectoryChild(name: "pi-web", path: "/work/frontground/pi-web"),
                ]
            ),
            FavoriteDirectoryGroup(
                path: "/work/background",
                displayName: "background",
                exists: true,
                children: [
                    FavoriteDirectoryChild(name: "faultInfoApi", path: "/work/background/faultInfoApi"),
                ]
            ),
        ]

        let byChild = FavoriteDirectoriesStore.filter(groups, query: "pi-web")
        XCTAssertEqual(byChild.count, 1)
        XCTAssertEqual(byChild[0].children.map(\.name), ["pi-web"])

        let byGroup = FavoriteDirectoriesStore.filter(groups, query: "frontground")
        XCTAssertEqual(byGroup.count, 1)
        XCTAssertEqual(byGroup[0].children.count, 2, "命中一级目录名应保留其全部子目录")

        XCTAssertEqual(
            FavoriteDirectoriesStore.cdCommand(for: "/Users/wjh/work/my'app dir"),
            "cd '/Users/wjh/work/my'\\''app dir'"
        )
    }

    func testStoreAddDeduplicateMoveCollapseAndRemove() throws {
        let fm = FileManager.default
        let dirA = root.appendingPathComponent("Project", isDirectory: true)
        let dirB = dirA.appendingPathComponent("frontground", isDirectory: true)
        let sub = dirB.appendingPathComponent("pi-web", isDirectory: true)
        let regularFile = root.appendingPathComponent("plain.txt")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: regularFile)

        let settings = ShellPadSettings(defaults: defaults)
        let store = FavoriteDirectoriesStore(settings: settings)

        let added = store.addDirectories([dirA.path, dirB.path, dirA.path, regularFile.path])
        XCTAssertEqual(added, 2, "应去重且忽略普通文件")
        XCTAssertEqual(store.groups.map(\.displayName), ["Project", "frontground"])
        XCTAssertEqual(store.groups[1].children.map(\.name), ["pi-web"])

        store.moveDirectory(from: dirB.path, to: dirA.path)
        XCTAssertEqual(store.groups.map(\.displayName), ["frontground", "Project"])
        XCTAssertEqual(settings.favoriteDirectoryPaths, [dirB.standardizedFileURL.path, dirA.standardizedFileURL.path])

        store.toggleCollapsed(dirB.standardizedFileURL.path)
        XCTAssertTrue(store.isCollapsed(dirB.standardizedFileURL.path))
        XCTAssertFalse(store.allExpanded)
        store.setAllCollapsed(false)
        XCTAssertTrue(store.allExpanded)

        store.removeDirectory(dirA.path)
        XCTAssertEqual(store.groups.map(\.displayName), ["frontground"])
        XCTAssertTrue(fm.fileExists(atPath: dirA.path), "移出常用目录不应删除磁盘文件")
    }

    func testThreeLevelScanFilterAndExpandState() throws {
        let fm = FileManager.default
        let project = root.appendingPathComponent("Project", isDirectory: true)
        let background = project.appendingPathComponent("background", isDirectory: true)
        let api = background.appendingPathComponent("faultInfoApi", isDirectory: true)
        let worker = background.appendingPathComponent("syncWorker", isDirectory: true)
        let level4 = api.appendingPathComponent("Sources", isDirectory: true)
        try fm.createDirectory(at: level4, withIntermediateDirectories: true)
        try fm.createDirectory(at: worker, withIntermediateDirectories: true)

        // 1. maxDepth=2 扫描到第 3 级，不扫描第 4 级
        let scan = FavoriteDirectoriesStore.listSubdirectories(atPath: project.path, maxDepth: 2)
        XCTAssertTrue(scan.exists)
        XCTAssertEqual(scan.children.map(\.name), ["background"])
        let scannedGrandchildren = scan.children[0].children
        XCTAssertEqual(scannedGrandchildren.map(\.name), ["faultInfoApi", "syncWorker"])
        XCTAssertTrue(scannedGrandchildren[0].children.isEmpty, "第 4 级目录不应被扫描")

        // 2. filter 支持命中 3 级目录及 2 级目录
        let groups = [
            FavoriteDirectoryGroup(
                path: project.path,
                displayName: "Project",
                exists: true,
                children: scan.children
            )
        ]
        let byGrandchild = FavoriteDirectoriesStore.filter(groups, query: "faultInfo")
        XCTAssertEqual(byGrandchild.count, 1)
        XCTAssertEqual(byGrandchild[0].children.map(\.name), ["background"])
        XCTAssertEqual(byGrandchild[0].children[0].children.map(\.name), ["faultInfoApi"])

        let byChild = FavoriteDirectoriesStore.filter(groups, query: "background")
        XCTAssertEqual(byChild.count, 1)
        XCTAssertEqual(byChild[0].children[0].children.map(\.name), ["faultInfoApi", "syncWorker"])

        // 3. Store 默认加载 3 级树，二级默认展开；切换折叠、全部折叠/展开及移除时清理折叠状态
        let settings = ShellPadSettings(defaults: defaults)
        let store = FavoriteDirectoriesStore(settings: settings)
        store.addDirectories([project.path])

        let bgPath = background.standardizedFileURL.path
        XCTAssertEqual(store.groups[0].children[0].children.map(\.name), ["faultInfoApi", "syncWorker"])
        XCTAssertTrue(store.isChildExpanded(bgPath))
        XCTAssertTrue(store.allExpanded)

        store.toggleChildExpanded(bgPath)
        XCTAssertFalse(store.isChildExpanded(bgPath))
        XCTAssertFalse(store.allExpanded)

        store.setAllCollapsed(false)
        XCTAssertTrue(store.isChildExpanded(bgPath))
        XCTAssertTrue(store.allExpanded)

        store.setAllCollapsed(true)
        XCTAssertFalse(store.isChildExpanded(bgPath))
        XCTAssertTrue(store.collapsedChildPaths.contains(bgPath))
        XCTAssertFalse(store.allExpanded)

        store.removeDirectory(project.path)
        XCTAssertFalse(store.collapsedChildPaths.contains(bgPath))
    }

    func testFilterByVCSChangesKeepsChangedNodesAndAncestors() {
        let g1 = FavoriteDirectoryGroup(
            path: "/work/a",
            displayName: "a",
            exists: true,
            children: [
                FavoriteDirectoryChild(
                    name: "clean-l2",
                    path: "/work/a/clean-l2",
                    children: [
                        FavoriteDirectoryChild(name: "clean-l3", path: "/work/a/clean-l2/clean-l3"),
                    ]
                ),
                FavoriteDirectoryChild(
                    name: "parent-l2",
                    path: "/work/a/parent-l2",
                    children: [
                        FavoriteDirectoryChild(name: "dirty-l3", path: "/work/a/parent-l2/dirty-l3"),
                        FavoriteDirectoryChild(name: "clean-sibling", path: "/work/a/parent-l2/clean-sibling"),
                    ]
                ),
            ]
        )
        let g2 = FavoriteDirectoryGroup(
            path: "/work/b",
            displayName: "b",
            exists: true,
            children: [
                FavoriteDirectoryChild(name: "clean-child", path: "/work/b/clean-child"),
            ]
        )

        // 仅三级 dirty 时，保留对应祖先链 L1 -> L2 -> L3
        let dirtySet: Set<String> = ["/work/a/parent-l2/dirty-l3"]
        let filteredL3 = FavoriteDirectoriesStore.filterByVCSChanges([g1, g2]) { dirtySet.contains($0) }
        XCTAssertEqual(filteredL3.map(\.path), ["/work/a"])
        XCTAssertEqual(filteredL3[0].children.map(\.path), ["/work/a/parent-l2"])
        XCTAssertEqual(filteredL3[0].children[0].children.map(\.path), ["/work/a/parent-l2/dirty-l3"])

        // 仅一级 dirty 时，保留 L1，过滤掉干净的子节点
        let filteredL1 = FavoriteDirectoriesStore.filterByVCSChanges([g1, g2]) { $0 == "/work/b" }
        XCTAssertEqual(filteredL1.map(\.path), ["/work/b"])
        XCTAssertTrue(filteredL1[0].children.isEmpty)

        // 全部干净时返回空数组
        let filteredNone = FavoriteDirectoriesStore.filterByVCSChanges([g1, g2]) { _ in false }
        XCTAssertTrue(filteredNone.isEmpty)
    }
}
