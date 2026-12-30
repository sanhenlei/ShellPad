import Foundation

/// Git / SVN 操作弹窗页签
public enum VCSActionTab: String, Equatable, Hashable, Sendable {
    case pull
    case push
    case commit
}

/// 单个待拉取或待提交文件条目
public struct VCSChangeFile: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    /// rename / copy 的旧路径
    public let originalPath: String?
    /// 简化状态码：M / A / D / R / C / ? / ! / ~
    public let statusCode: String
    public let isUntracked: Bool

    public init(
        path: String,
        originalPath: String? = nil,
        statusCode: String,
        isUntracked: Bool = false
    ) {
        self.path = path
        self.originalPath = originalPath
        self.statusCode = statusCode
        self.isUntracked = isUntracked
    }
}

/// 单条 Git Commit 摘要
public struct VCSCommitEntry: Identifiable, Equatable, Sendable {
    public var id: String { hash }
    public let hash: String
    public let summary: String
    public let author: String
    public let relativeTime: String

    public init(hash: String, summary: String, author: String, relativeTime: String) {
        self.hash = hash
        self.summary = summary
        self.author = author
        self.relativeTime = relativeTime
    }
}

/// 操作弹窗加载的仓库详情快照
public struct VCSActionDetail: Equatable, Sendable {
    public let kind: VCSKind
    public let branch: String?
    public let incomingCommits: [VCSCommitEntry]
    public let incomingFiles: [VCSChangeFile]
    public let outgoingCommits: [VCSCommitEntry]
    public let changedFiles: [VCSChangeFile]

    public init(
        kind: VCSKind,
        branch: String? = nil,
        incomingCommits: [VCSCommitEntry] = [],
        incomingFiles: [VCSChangeFile] = [],
        outgoingCommits: [VCSCommitEntry] = [],
        changedFiles: [VCSChangeFile] = []
    ) {
        self.kind = kind
        self.branch = branch
        self.incomingCommits = incomingCommits
        self.incomingFiles = incomingFiles
        self.outgoingCommits = outgoingCommits
        self.changedFiles = changedFiles
    }
}

/// 后台执行 VCS 命令后的结果
public struct VCSCommandResult: Equatable, Sendable {
    public let succeeded: Bool
    public let commandSummary: String
    public let output: String

    public init(succeeded: Bool, commandSummary: String, output: String) {
        self.succeeded = succeeded
        self.commandSummary = commandSummary
        self.output = output
    }
}

/// Git / SVN 详情读取、Diff 收集与后台执行服务
public enum VCSActionService {
    // MARK: - 纯解析函数

    /// 解析 `git -c core.quotepath=false status --porcelain=v1 -uall`
    nonisolated public static func parseGitPorcelainV1Files(_ output: String) -> [VCSChangeFile] {
        var files: [VCSChangeFile] = []
        let lines = output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            guard line.count >= 4 else { continue }

            let idx0 = line.startIndex
            let idx1 = line.index(after: idx0)
            let idx2 = line.index(after: idx1)
            let idx3 = line.index(after: idx2)

            let x = line[idx0]
            let y = line[idx1]
            let xy = String([x, y])
            let rawPath = String(line[idx3...])
            guard !rawPath.isEmpty else { continue }

            let isUntracked = (xy == "??")
            let statusCode: String
            if isUntracked {
                statusCode = "?"
            } else if x == "U" || y == "U" || xy == "AA" || xy == "DD" {
                statusCode = "C"
            } else if x == "R" || y == "R" {
                statusCode = "R"
            } else if x != " " {
                statusCode = String(x)
            } else if y != " " {
                statusCode = String(y)
            } else {
                statusCode = "M"
            }

            if let arrowRange = rawPath.range(of: " -> ") {
                let oldPath = String(rawPath[..<arrowRange.lowerBound])
                let newPath = String(rawPath[arrowRange.upperBound...])
                files.append(VCSChangeFile(
                    path: newPath,
                    originalPath: oldPath,
                    statusCode: statusCode,
                    isUntracked: false
                ))
            } else {
                files.append(VCSChangeFile(
                    path: rawPath,
                    originalPath: nil,
                    statusCode: statusCode,
                    isUntracked: isUntracked
                ))
            }
        }

        return files
    }

    /// 解析 `git log --format=%h%x1f%s%x1f%an%x1f%cr`
    nonisolated public static func parseGitLogEntries(_ output: String) -> [VCSCommitEntry] {
        var entries: [VCSCommitEntry] = []
        let lines = output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty { continue }
            let parts = line.split(separator: "\u{1F}", omittingEmptySubsequences: false)
            guard parts.count >= 4 else { continue }
            entries.append(VCSCommitEntry(
                hash: String(parts[0]),
                summary: String(parts[1]),
                author: String(parts[2]),
                relativeTime: String(parts[3])
            ))
        }
        return entries
    }

    private static let svnDirtyCol1: Set<Character> = ["A", "C", "D", "M", "R", "!", "~", "?"]
    private static let svnDirtyCol2: Set<Character> = ["C", "M"]

    /// 解析 `svn status -u` 或 `svn status` 输出为待拉取与本地改动文件列表
    nonisolated public static func parseSVNDetailFiles(
        _ output: String,
        repoRoot: String
    ) -> (incoming: [VCSChangeFile], changed: [VCSChangeFile]) {
        var incoming: [VCSChangeFile] = []
        var changed: [VCSChangeFile] = []

        let normalizedRoot = repoRoot.hasSuffix("/") ? String(repoRoot.dropLast()) : repoRoot
        let lines = output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty { continue }
            if line.hasPrefix("Status against revision:")
                || line.hasPrefix("Performing status")
                || line.hasPrefix("---") {
                continue
            }

            let chars = Array(line)
            guard chars.count >= 9 else { continue }
            // 跳过树冲突说明续行
            if chars[6] == ">" && chars[0..<6].allSatisfy({ $0 == " " }) {
                continue
            }

            let col1 = chars[0]
            let col2 = chars[1]
            let col7 = chars[6]
            let isRemoteOutOfDate = (chars[8] == "*")
            let isDirty = svnDirtyCol1.contains(col1) || svnDirtyCol2.contains(col2) || col7 == "C"
            guard isRemoteOutOfDate || isDirty else { continue }

            // 提取路径（第 9 列之后：若是受控文件且包含修订号列，跳过可选数字/连字符/问号段）
            var rest = String(chars[9...]).trimmingCharacters(in: .whitespaces)
            let isUntracked = (col1 == "?")
            if !isUntracked && !rest.isEmpty {
                // 查找首个空白，判断首段是否为修订号（全数字、- 或 ?）
                if let wsIndex = rest.firstIndex(where: \.isWhitespace) {
                    let firstToken = rest[..<wsIndex]
                    let looksLikeRevision = firstToken == "-"
                        || firstToken == "?"
                        || firstToken.allSatisfy(\.isNumber)
                    if looksLikeRevision {
                        rest = String(rest[wsIndex...]).trimmingCharacters(in: .whitespaces)
                    }
                }
            }
            guard !rest.isEmpty else { continue }

            let relativePath: String
            if rest == normalizedRoot {
                relativePath = "."
            } else if !normalizedRoot.isEmpty && rest.hasPrefix(normalizedRoot + "/") {
                relativePath = String(rest.dropFirst(normalizedRoot.count + 1))
            } else {
                relativePath = rest
            }

            let statusCode: String
            if col7 == "C" || col1 == "C" || col2 == "C" {
                statusCode = "C"
            } else if col1 != " " {
                statusCode = String(col1)
            } else if col2 != " " {
                statusCode = String(col2)
            } else {
                statusCode = "U"
            }

            if isRemoteOutOfDate {
                incoming.append(VCSChangeFile(path: relativePath, statusCode: statusCode == "U" ? "U" : statusCode))
            }
            if isDirty {
                changed.append(VCSChangeFile(path: relativePath, statusCode: statusCode, isUntracked: isUntracked))
            }
        }

        return (incoming, changed)
    }

    // MARK: - 详情加载

    /// 异步加载仓库当前拉取/推送/未提交详情
    public static func loadDetail(atPath path: String, kind: VCSKind) async -> VCSActionDetail {
        await Task.detached(priority: .utility) {
            guard let executable = DirectoryVCSProbe.resolveExecutable(for: kind) else {
                return VCSActionDetail(kind: kind)
            }

            switch kind {
            case .git:
                let branchRes = DirectoryVCSProbe.runProcess(
                    executable: executable,
                    arguments: ["-C", path, "branch", "--show-current"],
                    timeoutSeconds: 5
                )
                let branchRaw = branchRes?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let branch = branchRaw.isEmpty ? "HEAD" : branchRaw

                let statusRes = DirectoryVCSProbe.runProcess(
                    executable: executable,
                    arguments: ["-C", path, "-c", "core.quotepath=false", "status", "--porcelain=v1", "-uall"],
                    timeoutSeconds: 6
                )
                let changedFiles = statusRes.map { parseGitPorcelainV1Files($0.stdout) } ?? []

                let incomingRes = DirectoryVCSProbe.runProcess(
                    executable: executable,
                    arguments: ["-C", path, "log", "HEAD..@{u}", "--max-count=50", "--format=%h%x1f%s%x1f%an%x1f%cr"],
                    timeoutSeconds: 6
                )
                let incomingCommits = (incomingRes?.exitCode == 0)
                    ? parseGitLogEntries(incomingRes!.stdout)
                    : []

                let outgoingRes = DirectoryVCSProbe.runProcess(
                    executable: executable,
                    arguments: ["-C", path, "log", "@{u}..HEAD", "--max-count=50", "--format=%h%x1f%s%x1f%an%x1f%cr"],
                    timeoutSeconds: 6
                )
                let outgoingCommits = (outgoingRes?.exitCode == 0)
                    ? parseGitLogEntries(outgoingRes!.stdout)
                    : []

                return VCSActionDetail(
                    kind: .git,
                    branch: branch,
                    incomingCommits: incomingCommits,
                    outgoingCommits: outgoingCommits,
                    changedFiles: changedFiles
                )

            case .svn:
                if let remoteRes = DirectoryVCSProbe.runProcess(
                    executable: executable,
                    arguments: ["status", "-u", "--non-interactive", path],
                    timeoutSeconds: 8
                ), remoteRes.exitCode == 0 {
                    let parsed = parseSVNDetailFiles(remoteRes.stdout, repoRoot: path)
                    return VCSActionDetail(
                        kind: .svn,
                        incomingFiles: parsed.incoming,
                        changedFiles: parsed.changed
                    )
                }

                let localRes = DirectoryVCSProbe.runProcess(
                    executable: executable,
                    arguments: ["status", "--non-interactive", path],
                    timeoutSeconds: 6
                )
                let changed = localRes.map { parseSVNDetailFiles($0.stdout, repoRoot: path).changed } ?? []
                return VCSActionDetail(
                    kind: .svn,
                    changedFiles: changed
                )
            }
        }.value
    }

    // MARK: - Diff 收集

    /// 收集勾选文件的变更摘要与 diff（供 AI 生成提交信息使用，限制总字节数）
    public static func collectDiffForCommit(
        atPath path: String,
        kind: VCSKind,
        selectedFiles: [VCSChangeFile],
        maxBytes: Int = 8000
    ) async -> String {
        await Task.detached(priority: .utility) {
            var sections: [String] = []
            let summaryLines = selectedFiles.map { file in
                if let orig = file.originalPath {
                    return "\(file.statusCode) \(orig) -> \(file.path)"
                }
                return "\(file.statusCode) \(file.path)"
            }
            sections.append("变更文件（\(selectedFiles.count) 个）：\n" + summaryLines.joined(separator: "\n"))

            let trackedPaths = selectedFiles.filter { !$0.isUntracked }.flatMap { file -> [String] in
                if let orig = file.originalPath {
                    return [orig, file.path]
                }
                return [file.path]
            }

            if let executable = DirectoryVCSProbe.resolveExecutable(for: kind), !trackedPaths.isEmpty {
                switch kind {
                case .git:
                    let headCheck = DirectoryVCSProbe.runProcess(
                        executable: executable,
                        arguments: ["-C", path, "rev-parse", "--verify", "HEAD"],
                        timeoutSeconds: 4
                    )
                    let diffText: String
                    if headCheck?.exitCode == 0 {
                        let args = ["-C", path, "-c", "core.quotepath=false", "diff", "HEAD", "--"] + trackedPaths
                        diffText = DirectoryVCSProbe.runProcess(executable: executable, arguments: args, timeoutSeconds: 8)?.stdout ?? ""
                    } else {
                        let cachedArgs = ["-C", path, "-c", "core.quotepath=false", "diff", "--cached", "--"] + trackedPaths
                        let unstagedArgs = ["-C", path, "-c", "core.quotepath=false", "diff", "--"] + trackedPaths
                        let cached = DirectoryVCSProbe.runProcess(executable: executable, arguments: cachedArgs, timeoutSeconds: 8)?.stdout ?? ""
                        let unstaged = DirectoryVCSProbe.runProcess(executable: executable, arguments: unstagedArgs, timeoutSeconds: 8)?.stdout ?? ""
                        diffText = [cached, unstaged].filter { !$0.isEmpty }.joined(separator: "\n")
                    }
                    if !diffText.isEmpty {
                        sections.append("Diff：\n\(diffText)")
                    }
                case .svn:
                    let fullPaths = trackedPaths.map { resolveAbsolutePath($0, repoRoot: path) }
                    let args = ["diff", "--non-interactive"] + fullPaths
                    let diffText = DirectoryVCSProbe.runProcess(executable: executable, arguments: args, timeoutSeconds: 8)?.stdout ?? ""
                    if !diffText.isEmpty {
                        sections.append("Diff：\n\(diffText)")
                    }
                }
            }

            // 对未跟踪文本文件附加有限预览（最多 1000 字节/文件，跳过二进制）
            let untracked = selectedFiles.filter(\.isUntracked)
            for file in untracked.prefix(5) {
                let fullURL = URL(fileURLWithPath: resolveAbsolutePath(file.path, repoRoot: path))
                guard let handle = try? FileHandle(forReadingFrom: fullURL) else { continue }
                defer { try? handle.close() }
                let chunk = (try? handle.read(upToCount: 1000)) ?? Data()
                guard !chunk.isEmpty, !chunk.contains(0), let preview = String(data: chunk, encoding: .utf8) else {
                    continue
                }
                sections.append("新增文件预览 \(file.path)：\n\(preview)")
            }

            let combined = sections.joined(separator: "\n\n")
            return truncateUTF8(combined, maxBytes: maxBytes)
        }.value
    }

    // MARK: - 执行操作

    /// 执行拉取（`git pull` / `svn update`）
    public static func pull(atPath path: String, kind: VCSKind) async -> VCSCommandResult {
        await Task.detached(priority: .utility) {
            guard let executable = DirectoryVCSProbe.resolveExecutable(for: kind) else {
                return VCSCommandResult(succeeded: false, commandSummary: "未找到 \(kind.rawValue)", output: "系统中未找到可用的 \(kind.rawValue) 可执行文件。")
            }
            let args: [String]
            let summary: String
            switch kind {
            case .git:
                args = ["-C", path, "pull"]
                summary = "git pull"
            case .svn:
                args = ["update", "--non-interactive", path]
                summary = "svn update"
            }
            return executeAndFormat(executable: executable, arguments: args, summary: summary, timeoutSeconds: 30)
        }.value
    }

    /// 执行推送（仅 Git：`git push`）
    public static func push(atPath path: String) async -> VCSCommandResult {
        await Task.detached(priority: .utility) {
            guard let executable = DirectoryVCSProbe.resolveExecutable(for: .git) else {
                return VCSCommandResult(succeeded: false, commandSummary: "未找到 git", output: "系统中未找到可用的 git 可执行文件。")
            }
            return executeAndFormat(executable: executable, arguments: ["-C", path, "push"], summary: "git push", timeoutSeconds: 30)
        }.value
    }

    /// 提交勾选的文件（Git 可选同时推送）
    public static func commit(
        atPath path: String,
        kind: VCSKind,
        files: [VCSChangeFile],
        message: String,
        andPush: Bool
    ) async -> VCSCommandResult {
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !files.isEmpty else {
            return VCSCommandResult(succeeded: false, commandSummary: "提交", output: "请至少勾选一个要提交的文件。")
        }
        guard !trimmedMessage.isEmpty else {
            return VCSCommandResult(succeeded: false, commandSummary: "提交", output: "请输入提交信息。")
        }

        return await Task.detached(priority: .utility) {
            guard let executable = DirectoryVCSProbe.resolveExecutable(for: kind) else {
                return VCSCommandResult(succeeded: false, commandSummary: "未找到 \(kind.rawValue)", output: "系统中未找到可用的 \(kind.rawValue) 可执行文件。")
            }

            switch kind {
            case .git:
                var allPaths: [String] = []
                var seen = Set<String>()
                for file in files {
                    if let orig = file.originalPath, seen.insert(orig).inserted {
                        allPaths.append(orig)
                    }
                    if seen.insert(file.path).inserted {
                        allPaths.append(file.path)
                    }
                }

                let addRes = executeAndFormat(
                    executable: executable,
                    arguments: ["-C", path, "add", "-A", "--"] + allPaths,
                    summary: "git add",
                    timeoutSeconds: 20
                )
                guard addRes.succeeded else { return addRes }

                let commitRes = executeAndFormat(
                    executable: executable,
                    arguments: ["-C", path, "commit", "-m", trimmedMessage, "--"] + allPaths,
                    summary: "git commit",
                    timeoutSeconds: 25
                )
                var logs = [addRes.output, commitRes.output].filter { !$0.isEmpty }
                guard commitRes.succeeded else {
                    return VCSCommandResult(succeeded: false, commandSummary: "git commit", output: logs.joined(separator: "\n"))
                }

                if andPush {
                    let pushRes = executeAndFormat(
                        executable: executable,
                        arguments: ["-C", path, "push"],
                        summary: "git push",
                        timeoutSeconds: 30
                    )
                    if !pushRes.output.isEmpty {
                        logs.append(pushRes.output)
                    }
                    return VCSCommandResult(
                        succeeded: pushRes.succeeded,
                        commandSummary: "git commit && git push",
                        output: logs.joined(separator: "\n\n")
                    )
                }

                return VCSCommandResult(succeeded: true, commandSummary: "git commit", output: logs.joined(separator: "\n"))

            case .svn:
                var logs: [String] = []
                let untracked = files.filter(\.isUntracked).map { resolveAbsolutePath($0.path, repoRoot: path) }
                if !untracked.isEmpty {
                    let addRes = executeAndFormat(
                        executable: executable,
                        arguments: ["add", "--parents", "--non-interactive"] + untracked,
                        summary: "svn add",
                        timeoutSeconds: 20
                    )
                    if !addRes.output.isEmpty { logs.append(addRes.output) }
                    guard addRes.succeeded else {
                        return VCSCommandResult(succeeded: false, commandSummary: "svn add", output: logs.joined(separator: "\n"))
                    }
                }

                let missing = files.filter { $0.statusCode == "!" }.map { resolveAbsolutePath($0.path, repoRoot: path) }
                if !missing.isEmpty {
                    let delRes = executeAndFormat(
                        executable: executable,
                        arguments: ["delete", "--non-interactive"] + missing,
                        summary: "svn delete",
                        timeoutSeconds: 20
                    )
                    if !delRes.output.isEmpty { logs.append(delRes.output) }
                    guard delRes.succeeded else {
                        return VCSCommandResult(succeeded: false, commandSummary: "svn delete", output: logs.joined(separator: "\n"))
                    }
                }

                let commitTargets = files.map { resolveAbsolutePath($0.path, repoRoot: path) }
                let commitRes = executeAndFormat(
                    executable: executable,
                    arguments: ["commit", "--non-interactive", "-m", trimmedMessage] + commitTargets,
                    summary: "svn commit",
                    timeoutSeconds: 30
                )
                if !commitRes.output.isEmpty { logs.append(commitRes.output) }
                return VCSCommandResult(
                    succeeded: commitRes.succeeded,
                    commandSummary: "svn commit",
                    output: logs.joined(separator: "\n\n")
                )
            }
        }.value
    }

    // MARK: - 内部辅助

    nonisolated private static func resolveAbsolutePath(_ path: String, repoRoot: String) -> String {
        if path == "." { return repoRoot }
        if path.hasPrefix("/") { return path }
        return URL(fileURLWithPath: repoRoot).appendingPathComponent(path).path
    }

    nonisolated private static func executeAndFormat(
        executable: String,
        arguments: [String],
        summary: String,
        timeoutSeconds: TimeInterval
    ) -> VCSCommandResult {
        guard let result = DirectoryVCSProbe.runProcess(
            executable: executable,
            arguments: arguments,
            timeoutSeconds: timeoutSeconds
        ) else {
            return VCSCommandResult(succeeded: false, commandSummary: summary, output: "执行 \(summary) 超时或无法启动。")
        }

        let parts = [result.stdout, result.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let output = parts.isEmpty ? (result.exitCode == 0 ? "执行完成。" : "退出码：\(result.exitCode)") : parts.joined(separator: "\n")
        return VCSCommandResult(succeeded: result.exitCode == 0, commandSummary: summary, output: output)
    }

    nonisolated private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        let data = Data(text.utf8)
        guard data.count > maxBytes else { return text }
        var end = maxBytes
        // 向前回退以避免截断多字节 UTF-8 字符
        while end > 0 && (data[end] & 0xC0) == 0x80 {
            end -= 1
        }
        let prefix = String(data: data.prefix(end), encoding: .utf8) ?? String(text.prefix(maxBytes / 2))
        return prefix + "\n\n…（diff 已截断）"
    }
}
