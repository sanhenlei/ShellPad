import ShellPadCore
import XCTest
@testable import ShellPad

/// 终端当前工作目录解析与文件面板初始路径同步测试
@MainActor
final class WorkingDirectorySyncTests: XCTestCase {

    func testProcessWorkingDirectoryReturnsCurrentProcessCWD() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let resolved = TerminalController.processWorkingDirectory(pid: pid)
        let expected = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .standardized.resolvingSymlinksInPath().path
        XCTAssertEqual(resolved, expected)
        XCTAssertNil(TerminalController.processWorkingDirectory(pid: 0))
        XCTAssertNil(TerminalController.processWorkingDirectory(pid: -1))
    }

    func testResolveWorkingDirectoryPrefersLiveProcessOverStaleReportedPath() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("shellpad-cwd-\(UUID().uuidString)", isDirectory: true)
        let dirA = tempRoot.appendingPathComponent("dirA", isDirectory: true)
        let dirB = tempRoot.appendingPathComponent("dirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let controller = TerminalController(initialWorkingDirectory: dirA.path)
        controller.shellTitle = "user@host:\(dirA.path)"

        // 无 OSC 7 时即便 initialWorkingDirectory/shellTitle 仍指向 dirA，实时内核目录 dirB 应胜出
        let resolved = controller.resolveWorkingDirectory(liveDirectory: dirB.path)
        XCTAssertEqual(resolved, dirB.path)
    }

    func testResolveWorkingDirectoryPreservesSymlinkWhenMatchingLiveDirectory() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("shellpad-symlink-\(UUID().uuidString)", isDirectory: true)
        let realDir = tempRoot.appendingPathComponent("real", isDirectory: true)
        let linkDir = tempRoot.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let controller = TerminalController()
        controller.currentDirectory = linkDir.path
        let realResolved = realDir.standardized.resolvingSymlinksInPath().path

        let resolved = controller.resolveWorkingDirectory(liveDirectory: realResolved)
        XCTAssertEqual(resolved, linkDir.path, "逻辑路径与内核真实路径一致时应保留符号链接路径")
    }

    func testResolveWorkingDirectoryFallsBackForRemoteAndMissingLiveDirectory() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shellpad-fallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localController = TerminalController(initialWorkingDirectory: tempDir.path)
        XCTAssertEqual(localController.resolveWorkingDirectory(liveDirectory: nil), tempDir.path)

        let host = TunnelHostProfile(name: "prod", source: .custom, host: "192.0.2.10", port: 22, username: "ops")
        let remoteController = TerminalController(remoteHost: host)
        remoteController.currentDirectory = tempDir.path
        XCTAssertEqual(remoteController.resolveWorkingDirectory(liveDirectory: tempDir.path), NSHomeDirectory())
    }

    func testFilePanelResolveInitialPathValidatesDirectory() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("shellpad-filepanel-\(UUID().uuidString)", isDirectory: true)
        let subDir = tempRoot.appendingPathComponent("sub", isDirectory: true)
        let regularFile = tempRoot.appendingPathComponent("file.txt")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: regularFile)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fallback = NSHomeDirectory()
        XCTAssertEqual(FilePanelView.resolveInitialPath(subDir.path, fallback: fallback), subDir.path)
        XCTAssertEqual(FilePanelView.resolveInitialPath(regularFile.path, fallback: fallback), fallback)
        XCTAssertEqual(FilePanelView.resolveInitialPath(tempRoot.appendingPathComponent("missing").path, fallback: fallback), fallback)
        XCTAssertEqual(FilePanelView.resolveInitialPath("", fallback: fallback), fallback)
        XCTAssertEqual(FilePanelView.resolveInitialPath(nil, fallback: fallback), fallback)
    }
}
