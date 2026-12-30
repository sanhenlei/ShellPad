import XCTest
@testable import ShellPadCore

final class RemoteSFTPTests: XCTestCase {

    // MARK: - 路径与转义

    func testPathJoiningParentAndEscaping() {
        XCTAssertEqual(RemoteSFTPBackend.joinPath("/", name: "etc"), "/etc")
        XCTAssertEqual(RemoteSFTPBackend.joinPath("/var/log", name: "nginx"), "/var/log/nginx")
        XCTAssertEqual(RemoteSFTPBackend.joinPath("/var/log/", name: "app.log"), "/var/log/app.log")
        XCTAssertEqual(RemoteSFTPBackend.joinPath("/home/ops", name: "/tmp/a"), "/tmp/a")

        XCTAssertEqual(RemoteSFTPBackend.parentPath(of: "/"), "/")
        XCTAssertEqual(RemoteSFTPBackend.parentPath(of: "/etc"), "/")
        XCTAssertEqual(RemoteSFTPBackend.parentPath(of: "/var/log/nginx/"), "/var/log")

        XCTAssertEqual(RemoteSFTPBackend.escapeSFTPPath("/tmp/my file\"a\\b"), "\"/tmp/my file\\\"a\\\\b\"")
        XCTAssertEqual(RemoteSFTPBackend.sanitizedName("  foo/bar  "), "foo-bar")
    }

    // MARK: - ControlPath 与 SFTP 参数构建

    func testMakeControlSocketPathIsShortAndValid() {
        let path = SSHTunnelManager.makeControlSocketPath()
        XCTAssertTrue(path.hasPrefix("/tmp/sp-"))
        XCTAssertTrue(path.hasSuffix(".sock"))
        // macOS sockaddr_un.sun_path 上限为 104 字节
        XCTAssertLessThan(path.utf8.count, 100)
    }

    func testBuildInteractiveSSHAndSFTPArguments() {
        let host = TunnelHostProfile(
            name: "prod",
            source: .custom,
            host: "10.0.0.5",
            port: 2222,
            username: "ops",
            authMethod: .privateKey,
            identityFilePath: "~/.ssh/id_ed25519",
            proxyJump: "bastion",
            forwardAgent: true
        )
        let sock = "/tmp/sp-501/cm-123456789abc.sock"

        let sshArgs = SSHTunnelManager.buildInteractiveSSHArguments(for: host, useAskPass: false, controlPath: sock)
        XCTAssertTrue(sshArgs.contains("ControlMaster=auto"))
        XCTAssertTrue(sshArgs.contains("ControlPath=\(sock)"))
        XCTAssertTrue(sshArgs.contains("ControlPersist=no"))

        let pooledSFTP = SSHTunnelManager.buildSFTPArguments(for: host, controlPath: sock)
        XCTAssertTrue(pooledSFTP.contains("ControlMaster=no"))
        XCTAssertTrue(pooledSFTP.contains("ControlPath=\(sock)"))
        XCTAssertTrue(pooledSFTP.contains("BatchMode=yes"))
        XCTAssertTrue(pooledSFTP.contains("-P"), "sftp 必须使用大写 -P 指定端口")
        XCTAssertFalse(pooledSFTP.contains("-p"))
        XCTAssertEqual(pooledSFTP.last, "ops@10.0.0.5")

        let standaloneSFTP = SSHTunnelManager.buildSFTPArguments(for: host, controlPath: nil, useAskPass: true)
        XCTAssertFalse(standaloneSFTP.contains("BatchMode=yes"))
        XCTAssertTrue(standaloneSFTP.contains("NumberOfPasswordPrompts=1"))
        XCTAssertTrue(standaloneSFTP.contains("-J"))
        XCTAssertTrue(standaloneSFTP.contains("bastion"))
    }

    // MARK: - ls -la 与 pwd 解析

    func testParseLSOutputAndPermissions() {
        let output = """
        sftp> cd "/home/ops"
        sftp> pwd
        Remote working directory: /home/ops
        sftp> ls -la
        drwxr-xr-x    5 ops      ops          4096 Dec 30 00:01 ..
        drwxr-xr-x    5 ops      ops          4096 Dec 30 00:01 .
        drwx------    2 ops      ops          4096 May  1  2024 .ssh
        drwxr-xr-x    3 ops      ops          4096 Dec 10 14:20 my project
        lrwxrwxrwx    1 ops      ops            12 May  1  2024 latest -> releases/v2
        -rw-r--r--    1 ops      ops          2048 Dec 29 09:30 debug_not_found.log
        -rwxr-x--t    1 ops      ops           512 Nov 11 08:00 deploy.sh
        sftp> bye
        """

        XCTAssertEqual(RemoteSFTPBackend.parseWorkingDirectory(output), "/home/ops")
        XCTAssertNil(RemoteSFTPBackend.extractErrorMessage(stdout: output, stderr: ""), "文件名包含 not found 不应误判为错误")

        let entries = RemoteSFTPBackend.parseLSOutput(output, directory: "/home/ops", includeHidden: false)
        XCTAssertEqual(entries.first?.name, "..")
        XCTAssertEqual(entries.first?.path, "/home")
        XCTAssertFalse(entries.contains { $0.name == ".ssh" || $0.name == "." })
        XCTAssertEqual(entries.map(\.name), ["..", "my project", "debug_not_found.log", "deploy.sh", "latest"])

        let link = entries.first { $0.name == "latest" }
        XCTAssertEqual(link?.isSymlink, true)
        XCTAssertEqual(link?.path, "/home/ops/latest")

        let script = entries.first { $0.name == "deploy.sh" }
        XCTAssertEqual(script?.size, 512)
        XCTAssertEqual(script?.permissions, 0o1751)

        let withHidden = RemoteSFTPBackend.parseLSOutput(output, directory: "/home/ops", includeHidden: true)
        XCTAssertTrue(withHidden.contains { $0.name == ".ssh" })
    }

    func testParseOpenSSHSFTPQuestionMarkLinksAndISODates() {
        let output = """
        Connected to 117.72.110.37.
        sftp> cd "/opt"
        sftp> pwd
        Remote working directory: /opt
        sftp> ls -la
        drwxr-xr-x    ? root     root         4096 Dec 22 09:58 .
        drwxr-xr-x    ? root     root         4096 Nov 23 15:35 ..
        drwx--x--x    ? root     root         4096 Nov 23 15:51 containerd
        drwxr-xr-x    ? root     root         4096 Dec 22 09:58 life
        -rw-r--r--    1 root     root          128 2025-12-22 09:58 readme.txt
        -rw-r--r--    ? root     root           64 12月 22 09:58 notes.md
        sftp> bye
        """

        XCTAssertNil(RemoteSFTPBackend.extractErrorMessage(stdout: output, stderr: "Connected to 117.72.110.37.\n", exitCode: 0))
        let entries = RemoteSFTPBackend.parseLSOutput(output, directory: "/opt", includeHidden: false)
        XCTAssertEqual(entries.map(\.name), ["..", "containerd", "life", "notes.md", "readme.txt"])
        XCTAssertEqual(entries.first { $0.name == "containerd" }?.isDirectory, true)
        XCTAssertEqual(entries.first { $0.name == "life" }?.path, "/opt/life")
        XCTAssertEqual(entries.first { $0.name == "readme.txt" }?.size, 128)
    }

    // MARK: - 进度解析与错误提取

    func testParseTransferProgress() {
        let chunk = "\rarchive.tar.gz          42%   42MB  14.2MB/s   00:04    "
        let progress = RemoteSFTPBackend.parseTransferProgress(chunk)
        XCTAssertEqual(progress?.percent, 42)
        XCTAssertEqual(progress?.transferredText, "42MB")
        XCTAssertEqual(progress?.speedText, "14.2MB/s")
        XCTAssertEqual(progress?.etaText, "00:04")

        let stalled = "big.iso   10%  100MB  --.-KB/s   --:-- ETA"
        let stalledProgress = RemoteSFTPBackend.parseTransferProgress(stalled)
        XCTAssertEqual(stalledProgress?.percent, 10)
        XCTAssertEqual(stalledProgress?.transferredText, "100MB")
        XCTAssertNil(stalledProgress?.speedText)
        XCTAssertNil(stalledProgress?.etaText)
    }

    func testExtractErrorMessage() {
        XCTAssertEqual(
            RemoteSFTPBackend.extractErrorMessage(stdout: "remote open(\"/root/x\"): Permission denied\n", stderr: ""),
            "remote open(\"/root/x\"): Permission denied"
        )
        XCTAssertEqual(
            RemoteSFTPBackend.extractErrorMessage(stdout: "", stderr: "subsystem request failed on channel 0\n"),
            "subsystem request failed on channel 0"
        )
    }

    // MARK: - 传输管理器并发与取消

    @MainActor
    func testFileTransferManagerCancelQueuedTask() {
        let manager = FileTransferManager(maxConcurrentTransfers: 1)
        let firstDone = expectation(description: "first")
        var cancelledIDs: [UUID] = []

        let id1 = manager.enqueue(
            name: "a.bin",
            direction: .upload,
            hostName: "prod",
            operation: { _, _ in
                try await Task.sleep(nanoseconds: 200_000_000)
            },
            onCancel: { id in cancelledIDs.append(id) },
            onComplete: { _ in firstDone.fulfill() }
        )

        let id2 = manager.enqueue(
            name: "b.bin",
            direction: .download,
            hostName: "prod",
            operation: { _, _ in },
            onCancel: { id in cancelledIDs.append(id) }
        )

        manager.cancel(id: id2)
        XCTAssertEqual(manager.tasks.first { $0.id == id2 }?.state, .cancelled)
        XCTAssertEqual(manager.activeTasks.map(\.id), [id1])

        wait(for: [firstDone], timeout: 2.0)
        XCTAssertEqual(manager.tasks.first { $0.id == id1 }?.state, .completed)
        XCTAssertTrue(cancelledIDs.isEmpty)
    }
}
