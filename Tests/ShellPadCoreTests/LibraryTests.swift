import XCTest
@testable import ShellPadCore

@MainActor
final class LibraryStoreTests: XCTestCase {
    var workdir: URL!
    var store: LibraryStore!

    override func setUp() async throws {
        workdir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShellPadTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workdir, withIntermediateDirectories: true)
        store = LibraryStore(workdir: workdir)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: workdir)
    }

    // MARK: - 扫描（兼容 ApexTerm 工作台格式）

    func testScanSeesExternallyCreatedFilesAndGroups() throws {
        let fm = FileManager.default
        // 外部（Finder/ApexTerm）创建的结构
        try fm.createDirectory(at: workdir.appendingPathComponent("commands/Docker", isDirectory: true), withIntermediateDirectories: true)
        try "docker ps".write(toFile: workdir.appendingPathComponent("commands/Docker/列出容器.sh").path, atomically: true, encoding: .utf8)
        try "df -h".write(toFile: workdir.appendingPathComponent("commands/磁盘.sh").path, atomically: true, encoding: .utf8)
        try "# 笔记".write(toFile: workdir.appendingPathComponent("notes/新笔记.md").path, atomically: true, encoding: .utf8)
        // 应被过滤：隐藏文件、非库扩展名、会话镜像
        try "x".write(toFile: workdir.appendingPathComponent("commands/.隐藏.sh").path, atomically: true, encoding: .utf8)
        try "x".write(toFile: workdir.appendingPathComponent("commands/README.txt").path, atomically: true, encoding: .utf8)
        try "{}".write(toFile: workdir.appendingPathComponent("sessions.json").path, atomically: true, encoding: .utf8)
        // 扩展名大小写不敏感
        try "x".write(toFile: workdir.appendingPathComponent("commands/大写.SH").path, atomically: true, encoding: .utf8)

        store.rescan()

        XCTAssertEqual(store.commands.count, 3, "顶层2个（含大写.SH）+ Docker 分组1个")
        XCTAssertEqual(store.notes.count, 1)
        XCTAssertEqual(store.commandGroups, ["Docker"])
        XCTAssertTrue(store.notes.isEmpty == false)
        XCTAssertEqual(store.noteGroups, [], "notes 下没有子目录")

        let grouped = store.commands.first { $0.group == "Docker" }
        XCTAssertEqual(grouped?.title, "列出容器")
    }

    func testScanIgnoresSecondLevelDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: workdir.appendingPathComponent("commands/a/b", isDirectory: true), withIntermediateDirectories: true)
        try "x".write(toFile: workdir.appendingPathComponent("commands/a/b/深层.sh").path, atomically: true, encoding: .utf8)
        store.rescan()
        XCTAssertEqual(store.commands.count, 0, "只扫一层：commands/a 是分组但 b 内文件不扫")
        XCTAssertEqual(store.commandGroups, ["a"])
    }

    // MARK: - 文件生命周期

    func testCreateFileSanitizesAndDedupesTitle() throws {
        let first = try store.createFile(kind: .command, title: "看 日志/线上:", content: "tail -f app.log")
        XCTAssertEqual(first.title, "看 日志-线上-")
        XCTAssertEqual(first.group, nil)

        let second = try store.createFile(kind: .command, title: "看 日志/线上:", content: "tail -f app2.log")
        XCTAssertEqual(second.title, "看 日志-线上- 2", "同名冲突追加序号")
        XCTAssertEqual(store.commands.count, 2)
    }

    func testReadWriteRoundtrip() throws {
        let file = try store.createFile(kind: .note, title: "新笔记", content: "# 标题\n正文")
        XCTAssertEqual(try store.read(file), "# 标题\n正文")
        XCTAssertEqual(store.previewText(for: file), "# 标题", "首行预览应命中缓存")
        try store.write(file, content: "# 改过")
        XCTAssertEqual(try store.read(file), "# 改过")
        XCTAssertEqual(store.previewText(for: file), "# 改过", "写入后应同步刷新首行预览缓存")
    }

    func testRenameMovesFileOnDisk() throws {
        let file = try store.createFile(kind: .command, title: "旧名", content: "ls")
        let oldURL = file.url
        let renamed = try store.rename(file, toTitle: "新 名/称")
        XCTAssertEqual(renamed.title, "新 名-称")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.url.path))
        XCTAssertEqual(try store.read(renamed), "ls", "改名只动文件名，内容保留")
    }

    func testMoveBetweenGroups() throws {
        let file = try store.createFile(kind: .command, title: "迁移", group: "旧组", content: "pwd")
        let moved = try store.move(file, toGroup: "新组")
        XCTAssertEqual(moved.group, "新组")
        XCTAssertTrue(moved.url.path.hasPrefix(workdir.appendingPathComponent("commands/新组").path))
        XCTAssertEqual(store.commands.first { $0.title == "迁移" }?.group, "新组")
    }

    func testDeleteRemovesFile() throws {
        let file = try store.createFile(kind: .command, title: "待删", content: "x")
        try store.delete(file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
        XCTAssertEqual(store.commands.count, 0)
    }

    // MARK: - 分组管理

    func testRenameGroupCascadesToFiles() throws {
        _ = try store.createFile(kind: .command, title: "文件", group: "数据库", content: "mysql")
        let newName = try store.renameGroup("数据库", to: "DB", kind: .command)
        XCTAssertEqual(newName, "DB")
        XCTAssertEqual(store.commandGroups, ["DB"])
        XCTAssertEqual(store.commands.first?.group, "DB")
    }

    func testDeleteNonEmptyGroupRequiresExplicitFlag() throws {
        _ = try store.createFile(kind: .command, title: "文件", group: "组", content: "x")
        XCTAssertThrowsError(try store.deleteGroup("组", kind: .command)) { error in
            guard case LibraryStoreError.groupNotEmpty("组", 1) = error else {
                return XCTFail("应抛出 groupNotEmpty，实际 \(error)")
            }
        }
        XCTAssertNoThrow(try store.deleteGroup("组", kind: .command, includingFiles: true))
        XCTAssertEqual(store.commands.count, 0)
    }

    // MARK: - 命名清洗

    func testSanitizedTitle() {
        XCTAssertEqual(LibraryStore.sanitizedTitle("  空格  "), "空格")
        XCTAssertEqual(LibraryStore.sanitizedTitle("a/b\\c:d"), "a-b-c-d")
        XCTAssertEqual(LibraryStore.sanitizedTitle(".隐藏"), "隐藏")
        XCTAssertEqual(LibraryStore.sanitizedTitle("..."), "")
    }

    func testUniqueURLFallsBackToUntitled() throws {
        let url = LibraryStore.uniqueURL(title: "...", kind: .command, group: nil, workdir: workdir)
        XCTAssertEqual(url.lastPathComponent, "未命名.sh")
    }
}

final class CommandTemplateTests: XCTestCase {
    func testExtractVariablesPreservesOrderAndDedupes() {
        let command = "ssh {{user}}@{{host}} 'tail {{log}} {{host}}' && echo {{date}}"
        XCTAssertEqual(CommandTemplate.extractVariables(in: command), ["user", "host", "log"])
    }

    func testExtractSkipsDateAndIrregularNames() {
        XCTAssertEqual(CommandTemplate.extractVariables(in: "echo {{date}} {{DATE}}"), [])
        XCTAssertEqual(CommandTemplate.extractVariables(in: "echo {{中文变量}}"), [], "仅字母数字下划线连字符")
        XCTAssertEqual(CommandTemplate.extractVariables(in: "echo {{a-b_2}}"), ["a-b_2"])
    }

    func testResolvedInterpolatesContextAndDate() {
        let result = CommandTemplate.resolved(command: "ssh {{user}}@{{host}} {{date}}", context: ["user": "root", "host": "10.0.0.1"])
        XCTAssertTrue(result.hasPrefix("ssh root@10.0.0.1 "))
        let datePart = result.dropFirst("ssh root@10.0.0.1 ".count)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        XCTAssertEqual(String(datePart), formatter.string(from: Date()), "{{date}} 解析为本地 yyyy-MM-dd")
    }

    func testUnresolvedVariablesRespectContext() {
        let command = "kill -9 {{pid}} && ssh {{host}}"
        XCTAssertEqual(CommandTemplate.unresolvedVariables(in: command, context: [:]), ["pid", "host"])
        XCTAssertEqual(
            CommandTemplate.unresolvedVariables(in: command, context: ["pid": "123", "host": "  "]),
            ["host"], "空白值视为未解析")
    }
}
