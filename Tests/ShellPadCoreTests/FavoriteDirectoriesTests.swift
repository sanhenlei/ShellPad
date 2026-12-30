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
}
