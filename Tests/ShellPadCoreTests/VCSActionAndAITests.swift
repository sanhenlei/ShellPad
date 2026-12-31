import XCTest
@testable import ShellPadCore

@MainActor
final class VCSActionAndAITests: XCTestCase {
    var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShellPadVCSActionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testParseGitPorcelainV1Files() {
        let output = """
         M src/main.swift
        A  docs/说明.md
        D  old file.txt
        R  src/old.swift -> src/new name.swift
        ?? untracked file.txt
        UU conflict.swift
        """
        let files = VCSActionService.parseGitPorcelainV1Files(output)
        XCTAssertEqual(files.count, 6)
        XCTAssertEqual(files[0], VCSChangeFile(path: "src/main.swift", statusCode: "M", isUntracked: false))
        XCTAssertEqual(files[1], VCSChangeFile(path: "docs/说明.md", statusCode: "A", isUntracked: false))
        XCTAssertEqual(files[2], VCSChangeFile(path: "old file.txt", statusCode: "D", isUntracked: false))
        XCTAssertEqual(files[3], VCSChangeFile(path: "src/new name.swift", originalPath: "src/old.swift", statusCode: "R", isUntracked: false))
        XCTAssertEqual(files[4], VCSChangeFile(path: "untracked file.txt", statusCode: "?", isUntracked: true))
        XCTAssertEqual(files[5], VCSChangeFile(path: "conflict.swift", statusCode: "C", isUntracked: false))
    }

    func testParseGitLogEntries() {
        let output = [
            "a1b2c3d\u{1F}feat: 新增导出功能\u{1F}Alice\u{1F}2 hours ago",
            "d4e5f6a\u{1F}fix: 修复空指针\u{1F}Bob\u{1F}1 day ago",
        ].joined(separator: "\n")

        let entries = VCSActionService.parseGitLogEntries(output)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].hash, "a1b2c3d")
        XCTAssertEqual(entries[0].summary, "feat: 新增导出功能")
        XCTAssertEqual(entries[0].author, "Alice")
        XCTAssertEqual(entries[0].relativeTime, "2 hours ago")
        XCTAssertEqual(entries[1].hash, "d4e5f6a")
    }

    func testParseSVNDetailFiles() {
        let repoRoot = "/Users/dev/project"
        let output = """
        Performing status on external item at 'ext':
        M              102   \(repoRoot)/src/my file.java
        ?                    \(repoRoot)/temp notes.txt
                *      102   \(repoRoot)/src/remote_only.java
        M       *      105   \(repoRoot)/src/both.java
              >   local file edit, incoming file delete upon update
        Status against revision:    108
        """
        let parsed = VCSActionService.parseSVNDetailFiles(output, repoRoot: repoRoot)
        XCTAssertEqual(parsed.changed.map(\.path), ["src/my file.java", "temp notes.txt", "src/both.java"])
        XCTAssertEqual(parsed.changed[1].isUntracked, true)
        XCTAssertEqual(parsed.incoming.map(\.path), ["src/remote_only.java", "src/both.java"])
    }

    func testEndToEndGitCommitSelectedFilesOnly() async throws {
        guard let gitExec = DirectoryVCSProbe.resolveExecutable(for: .git) else {
            throw XCTSkip("未找到 git 可执行文件")
        }
        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        func runGit(_ args: [String]) {
            let res = DirectoryVCSProbe.runProcess(executable: gitExec, arguments: ["-C", repo.path] + args, timeoutSeconds: 5)
            XCTAssertEqual(res?.exitCode, 0, "git \(args.joined(separator: " ")) failed: \(res?.stderr ?? "")")
        }

        runGit(["init", "-b", "main"])
        runGit(["config", "user.name", "Tester"])
        runGit(["config", "user.email", "tester@example.com"])

        try Data("v1\n".utf8).write(to: repo.appendingPathComponent("a.txt"))
        try Data("v1\n".utf8).write(to: repo.appendingPathComponent("b.txt"))
        runGit(["add", "."])
        runGit(["commit", "-m", "init"])

        try Data("v2\n".utf8).write(to: repo.appendingPathComponent("a.txt"))
        try Data("v2\n".utf8).write(to: repo.appendingPathComponent("b.txt"))

        let detailBefore = await VCSActionService.loadDetail(atPath: repo.path, kind: .git)
        XCTAssertEqual(detailBefore.changedFiles.map(\.path).sorted(), ["a.txt", "b.txt"])

        let diff = await VCSActionService.collectDiffForCommit(
            atPath: repo.path,
            kind: .git,
            selectedFiles: [VCSChangeFile(path: "a.txt", statusCode: "M")]
        )
        XCTAssertTrue(diff.contains("a.txt"))
        XCTAssertTrue(diff.contains("+v2"))

        let result = await VCSActionService.commit(
            atPath: repo.path,
            kind: .git,
            files: [VCSChangeFile(path: "a.txt", statusCode: "M")],
            message: "feat: 仅提交 a.txt",
            andPush: false
        )
        XCTAssertTrue(result.succeeded, result.output)

        let detailAfter = await VCSActionService.loadDetail(atPath: repo.path, kind: .git)
        XCTAssertEqual(detailAfter.changedFiles.map(\.path), ["b.txt"], "未勾选的 b.txt 应保留在未提交列表")
    }

    func testCommitMessageCleaningAndURLBuilder() {
        XCTAssertEqual(
            CommitMessageGenerator.chatCompletionsURL(from: "https://api-inference.modelscope.cn/v1/"),
            URL(string: "https://api-inference.modelscope.cn/v1/chat/completions")
        )
        XCTAssertEqual(
            CommitMessageGenerator.chatCompletionsURL(from: "https://api.openai.com/v1/chat/completions"),
            URL(string: "https://api.openai.com/v1/chat/completions")
        )
        XCTAssertNil(CommitMessageGenerator.chatCompletionsURL(from: "not-a-url"))

        let raw = """
        <think>
        分析改动内容...
        </think>
        ```text
        feat(vcs): 支持弹窗操作与 AI 提交信息
        ```
        """
        XCTAssertEqual(CommitMessageGenerator.cleanGeneratedMessage(raw), "feat(vcs): 支持弹窗操作与 AI 提交信息")
    }

    func testCLICommitMessageGeneration() async throws {
        let generated = try await CommitMessageGenerator.generateWithCLI(
            command: "printf 'fix(ui): 修复徽章点击事件\\n'",
            diff: "M a.swift",
            kind: .git,
            branch: "main"
        )
        XCTAssertEqual(generated, "fix(ui): 修复徽章点击事件")
    }

    func testResolveCLICommandPlaceholdersAndStdin() {
        let stdinMode = CommitMessageGenerator.resolveCLICommand(
            template: "ollama run qwen2.5-coder:7b",
            fullPrompt: "FULL PROMPT",
            diffOnly: "DIFF ONLY"
        )
        XCTAssertEqual(stdinMode.command, "ollama run qwen2.5-coder:7b")
        XCTAssertEqual(stdinMode.stdinData, "FULL PROMPT".data(using: .utf8))

        let promptPlaceholder = CommitMessageGenerator.resolveCLICommand(
            template: "agy --model gemini-helium-low --print={{prompt}}",
            fullPrompt: "it's a test",
            diffOnly: "DIFF"
        )
        XCTAssertEqual(promptPlaceholder.command, "agy --model gemini-helium-low --print='it'\\''s a test'")
        XCTAssertNil(promptPlaceholder.stdinData)

        let diffPlaceholder = CommitMessageGenerator.resolveCLICommand(
            template: "my-cli --diff {{diff}}",
            fullPrompt: "FULL",
            diffOnly: "+hello 'world'"
        )
        XCTAssertEqual(diffPlaceholder.command, "my-cli --diff '+hello '\\''world'\\'''")
        XCTAssertNil(diffPlaceholder.stdinData)
    }

    func testCLICommitMessageGenerationUsesWorkingDirectory() async throws {
        let dir = root.appendingPathComponent("workdir-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let output = try await CommitMessageGenerator.generateWithCLI(
            command: "pwd",
            diff: "M a.swift",
            kind: .git,
            branch: "main",
            workingDirectory: dir.path
        )
        XCTAssertEqual(
            URL(fileURLWithPath: output).resolvingSymlinksInPath().path,
            dir.resolvingSymlinksInPath().path
        )
    }

    func testAISecretStorePersistenceAndPermissions() throws {
        let secretURL = root.appendingPathComponent("secure/ai_secrets.json")
        let store = AISecretStore(fileURL: secretURL)

        store.setAPIKey("sk-test-123")
        XCTAssertEqual(store.apiKey, "sk-test-123")
        XCTAssertEqual(store.resolvedAPIKey(baseURL: "https://api-inference.modelscope.cn/v1", environment: [:]).key, "sk-test-123")

        let attrs = try FileManager.default.attributesOfItem(atPath: secretURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        let reloaded = AISecretStore(fileURL: secretURL)
        XCTAssertEqual(reloaded.apiKey, "sk-test-123")

        store.setAPIKey("")
        XCTAssertFalse(FileManager.default.fileExists(atPath: secretURL.path))

        let fallback = store.resolvedAPIKey(
            baseURL: "https://api-inference.modelscope.cn/v1",
            environment: ["MODELSCOPE_API_KEY": "ms-env-key"]
        )
        XCTAssertEqual(fallback.key, "ms-env-key")
        XCTAssertEqual(fallback.sourceEnvName, "MODELSCOPE_API_KEY")
    }

    func testOpenAIAndCLIConnectionTests() async {
        do {
            _ = try await CommitMessageGenerator.testOpenAI(baseURL: "", apiKey: "", model: "gpt-4o-mini")
            XCTFail("缺少 Base URL 应抛出错误")
        } catch let error as CommitMessageError {
            XCTAssertEqual(error, .missingConfiguration("请先配置 API Base URL。"))
        } catch {
            XCTFail("意外错误类型: \(error)")
        }

        do {
            _ = try await CommitMessageGenerator.testOpenAI(baseURL: "https://api.openai.com/v1", apiKey: "", model: "")
            XCTFail("缺少模型名应抛出错误")
        } catch let error as CommitMessageError {
            XCTAssertEqual(error, .missingConfiguration("请先配置模型名称。"))
        } catch {
            XCTFail("意外错误类型: \(error)")
        }

        do {
            let reply = try await CommitMessageGenerator.testCLI(command: "echo OK")
            XCTAssertEqual(reply, "OK")
        } catch {
            XCTFail("echo OK 应成功: \(error)")
        }

        do {
            _ = try await CommitMessageGenerator.testCLI(command: "echo fail >&2; exit 2")
            XCTFail("非零退出码应抛出错误")
        } catch let error as CommitMessageError {
            XCTAssertEqual(error, .cliFailed("fail"))
        } catch {
            XCTFail("意外错误类型: \(error)")
        }
    }
}
