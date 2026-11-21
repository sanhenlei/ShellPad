import XCTest
@testable import ShellPadCore

final class FilePanelTests: XCTestCase {
    var root: URL!
    let backend = LocalFileBackend()

    override func setUp() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShellPadFileTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - TC-FILE-01: 列目录（目录优先 + .. 父级 + 隐藏过滤）
    func testListDirectory() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("dir", isDirectory: true), withIntermediateDirectories: true)
        try "hello".write(toFile: root.appendingPathComponent("b.txt").path, atomically: true, encoding: .utf8)
        try "x".write(toFile: root.appendingPathComponent("a.md").path, atomically: true, encoding: .utf8)
        try "secret".write(toFile: root.appendingPathComponent(".hidden").path, atomically: true, encoding: .utf8)

        let entries = try backend.listDirectory(atPath: root.path)
        XCTAssertEqual(entries.first?.name, "..", "首行为父级导航条目")
        XCTAssertEqual(entries[1].name, "dir", "目录优先")
        XCTAssertEqual(entries.map(\.name).suffix(3), ["dir", "a.md", "b.txt"], "目录优先 + Finder 风格字母排序")
        XCTAssertFalse(entries.contains { $0.name == ".hidden" }, "默认过滤隐藏文件")

        let all = try backend.listDirectory(atPath: root.path, includeHidden: true)
        XCTAssertTrue(all.contains { $0.name == ".hidden" })

        let file = entries.first { $0.name == "b.txt" }!
        XCTAssertEqual(file.size, 5)
        XCTAssertTrue(file.permissionString.hasPrefix("-"))
    }

    // MARK: - TC-FILE-02: 新建目录/文件与重名冲突
    func testCreateAndConflict() throws {
        _ = try backend.createDirectory(in: root.path, name: "新建文件夹")
        XCTAssertThrowsError(try backend.createDirectory(in: root.path, name: "新建文件夹")) { error in
            XCTAssertEqual(error as? FilePanelError, .targetExists("新建文件夹"))
        }

        let file = try backend.createFile(in: root.path, name: "note.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file))
        XCTAssertThrowsError(try backend.createFile(in: root.path, name: "note.md"))
    }

    // MARK: - TC-FILE-03: 复制自动“副本”命名与移动
    func testCopyWithCollisionNamingAndMove() throws {
        try "a".write(toFile: root.appendingPathComponent("f.txt").path, atomically: true, encoding: .utf8)
        let sub = root.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        try backend.copyItems(atPaths: [root.appendingPathComponent("f.txt").path], toDirectory: root.path)
        let rootNames = Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
        XCTAssertEqual(rootNames.count, 3, "f.txt + 副本 + sub 目录")
        XCTAssertTrue(rootNames.contains("f 副本.txt"), "复制到自身目录生成 副本")

        try backend.moveItems(atPaths: [root.appendingPathComponent("f.txt").path], toDirectory: sub.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("f.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sub.appendingPathComponent("f.txt").path))
    }

    // MARK: - TC-FILE-04: 重命名与权限
    func testRenameAndPermissions() throws {
        let file = root.appendingPathComponent("old.txt")
        try "data".write(toFile: file.path, atomically: true, encoding: .utf8)

        try backend.renameItem(atPath: file.path, toName: "new.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("new.txt").path))

        try backend.setPermissions(0o600, atPath: root.appendingPathComponent("new.txt").path)
        let perms = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("new.txt").path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o600)
    }

    // MARK: - TC-FILE-05: 文本文件探测
    func testTextFileDetection() throws {
        let textFile = root.appendingPathComponent("t.log")
        try "日志内容".write(toFile: textFile.path, atomically: true, encoding: .utf8)
        XCTAssertTrue(backend.isTextFile(atPath: textFile.path))

        let binFile = root.appendingPathComponent("b.bin")
        try Data([0x00, 0x01, 0x02, 0x00]).write(to: binFile)
        XCTAssertFalse(backend.isTextFile(atPath: binFile.path), "含 NUL 判定为二进制")
    }
}
