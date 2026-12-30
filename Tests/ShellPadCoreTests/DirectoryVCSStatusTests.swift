import XCTest
@testable import ShellPadCore

final class DirectoryVCSStatusTests: XCTestCase {
    var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShellPadVCSTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testParseGitPorcelainV2BranchesAheadBehindAndDirty() {
        let dirtyOutput = """
        # branch.oid 1234567890abcdef
        # branch.head main
        # branch.upstream origin/main
        # branch.ab +2 -3
        1 .M N... 100644 100644 100644 aaa bbb src/a.swift
        2 R. N... 100644 100644 100644 ccc ddd R100 old.txt\tnew.txt
        u UU N... 100644 100644 100644 100644 eee fff ggg conflict.txt
        ? untracked.md
        """
        let parsed = DirectoryVCSProbe.parseGitPorcelainV2(dirtyOutput)
        XCTAssertEqual(parsed.branch, "main")
        XCTAssertEqual(parsed.pushCount, 2)
        XCTAssertEqual(parsed.pullCount, 3)
        XCTAssertEqual(parsed.dirtyCount, 4)

        let detachedOutput = """
        # branch.oid 1234567890abcdef
        # branch.head (detached)
        """
        let detached = DirectoryVCSProbe.parseGitPorcelainV2(detachedOutput)
        XCTAssertEqual(detached.branch, "HEAD")
        XCTAssertEqual(detached.pushCount, 0)
        XCTAssertEqual(detached.pullCount, 0)
        XCTAssertEqual(detached.dirtyCount, 0)

        let cleanNoUpstream = """
        # branch.oid 1234567890abcdef
        # branch.head feature/test
        """
        let clean = DirectoryVCSProbe.parseGitPorcelainV2(cleanNoUpstream)
        XCTAssertEqual(clean.branch, "feature/test")
        XCTAssertEqual(clean.pushCount, 0)
        XCTAssertEqual(clean.pullCount, 0)
        XCTAssertEqual(clean.dirtyCount, 0)
    }

    func testParseSVNStatusLocalAndRemote() {
        let remoteOutput = """
        Performing status on external item at 'ext':
        M              102   101 alice     src/app.java
         M             102   101 alice     src/props.xml
        A              -     -   -         src/new.java
        D              102   100 bob       src/old.java
        ?                                  temp.log
        !              102   100 bob       missing.txt
        ~              102   100 bob       obstructed
        C     C        102   101 alice     conflict.txt
              >   local file edit, incoming file delete upon update
                *      102   100 bob       remote_only.java
        M       *      102   101 alice     both_changed.java
        X                                  external_dir
        Status against revision:    105
        """

        let remoteParsed = DirectoryVCSProbe.parseSVNStatus(remoteOutput, includesRemote: true)
        XCTAssertEqual(remoteParsed.dirtyCount, 9, "应包含 M / 属性M / A / D / ? / ! / ~ / C / both_changed，排除续行、X 和 Status 行")
        XCTAssertEqual(remoteParsed.pullCount, 2, "仅第 9 列为 '*' 的条目计入待拉取")

        let localParsed = DirectoryVCSProbe.parseSVNStatus(remoteOutput, includesRemote: false)
        XCTAssertEqual(localParsed.dirtyCount, 9)
        XCTAssertEqual(localParsed.pullCount, 0, "includesRemote=false 时不计远端待拉取")
    }

    func testDetectVCSKindAndLiveGitProbe() async throws {
        let fm = FileManager.default
        let gitDirRepo = root.appendingPathComponent("git-dir-repo", isDirectory: true)
        let gitFileRepo = root.appendingPathComponent("git-file-repo", isDirectory: true)
        let svnRepo = root.appendingPathComponent("svn-repo", isDirectory: true)
        let plainDir = root.appendingPathComponent("plain-dir", isDirectory: true)

        try fm.createDirectory(at: gitDirRepo.appendingPathComponent(".git", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: gitFileRepo, withIntermediateDirectories: true)
        try Data("gitdir: /tmp/worktree\n".utf8).write(to: gitFileRepo.appendingPathComponent(".git"))
        try fm.createDirectory(at: svnRepo.appendingPathComponent(".svn", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: plainDir, withIntermediateDirectories: true)

        XCTAssertEqual(DirectoryVCSProbe.detectVCSKind(atPath: gitDirRepo.path), .git)
        XCTAssertEqual(DirectoryVCSProbe.detectVCSKind(atPath: gitFileRepo.path), .git)
        XCTAssertEqual(DirectoryVCSProbe.detectVCSKind(atPath: svnRepo.path), .svn)
        XCTAssertNil(DirectoryVCSProbe.detectVCSKind(atPath: plainDir.path))

        // 端到端实测临时 git 仓库
        guard let gitExec = DirectoryVCSProbe.resolveExecutable(for: .git) else {
            throw XCTSkip("未找到 git 可执行文件")
        }
        let liveRepo = root.appendingPathComponent("live-git", isDirectory: true)
        try fm.createDirectory(at: liveRepo, withIntermediateDirectories: true)

        let initProc = Process()
        initProc.executableURL = URL(fileURLWithPath: gitExec)
        initProc.arguments = ["-C", liveRepo.path, "init", "-b", "main"]
        initProc.standardOutput = FileHandle.nullDevice
        initProc.standardError = FileHandle.nullDevice
        try initProc.run()
        initProc.waitUntilExit()
        XCTAssertEqual(initProc.terminationStatus, 0)

        try Data("hello".utf8).write(to: liveRepo.appendingPathComponent("README.md"))

        let status = await DirectoryVCSProbe.probe(
            atPath: liveRepo.path,
            kind: .git,
            includeRemote: false
        )
        XCTAssertNotNil(status)
        XCTAssertEqual(status?.kind, .git)
        XCTAssertEqual(status?.branch, "main")
        XCTAssertEqual(status?.dirtyCount, 1)
        XCTAssertEqual(status?.pullCount, 0)
        XCTAssertEqual(status?.pushCount, 0)
        XCTAssertNil(status?.lastRemoteCheck)
    }

    func testSummaryTextFormatting() {
        let gitClean = DirectoryVCSStatus(kind: .git, branch: "main")
        XCTAssertEqual(gitClean.summaryText, "Git (main) · 已同步")
        XCTAssertFalse(gitClean.hasChanges)

        let gitMixed = DirectoryVCSStatus(kind: .git, branch: "dev", pullCount: 2, pushCount: 1, dirtyCount: 3)
        XCTAssertEqual(gitMixed.summaryText, "Git (dev) · 待拉取 2 · 待推送 1 · 未提交 3")
        XCTAssertTrue(gitMixed.hasChanges)

        let svnClean = DirectoryVCSStatus(kind: .svn)
        XCTAssertEqual(svnClean.summaryText, "SVN · 工作副本干净")

        let svnDirty = DirectoryVCSStatus(kind: .svn, pullCount: 4, dirtyCount: 2)
        XCTAssertEqual(svnDirty.summaryText, "SVN · 待拉取 4 · 未提交 2")
    }
}
