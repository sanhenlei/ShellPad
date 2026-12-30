import Combine
import Foundation

/// 目录所属版本控制类型
public enum VCSKind: String, Equatable, Sendable {
    case git
    case svn
}

/// 单个 Git/SVN 目录的精简状态快照
public struct DirectoryVCSStatus: Equatable, Sendable {
    public let kind: VCSKind
    public let branch: String?
    /// Git behind 或 SVN 远端待更新（`*`）条目数
    public let pullCount: Int
    /// Git ahead（SVN 恒为 0）
    public let pushCount: Int
    /// 本地未提交 / 未跟踪改动数
    public let dirtyCount: Int
    public let lastLocalCheck: Date
    public let lastRemoteCheck: Date?

    public init(
        kind: VCSKind,
        branch: String? = nil,
        pullCount: Int = 0,
        pushCount: Int = 0,
        dirtyCount: Int = 0,
        lastLocalCheck: Date = Date(),
        lastRemoteCheck: Date? = nil
    ) {
        self.kind = kind
        self.branch = branch
        self.pullCount = pullCount
        self.pushCount = pushCount
        self.dirtyCount = dirtyCount
        self.lastLocalCheck = lastLocalCheck
        self.lastRemoteCheck = lastRemoteCheck
    }

    public var hasChanges: Bool {
        pullCount > 0 || pushCount > 0 || dirtyCount > 0
    }

    /// 悬停 Tooltip 摘要文本
    public var summaryText: String {
        let header: String
        switch kind {
        case .git:
            header = branch.map { "Git (\($0))" } ?? "Git"
        case .svn:
            header = "SVN"
        }

        var parts: [String] = []
        if pullCount > 0 { parts.append("待拉取 \(pullCount)") }
        if pushCount > 0 { parts.append("待推送 \(pushCount)") }
        if dirtyCount > 0 { parts.append("未提交 \(dirtyCount)") }

        if parts.isEmpty {
            let cleanLabel = kind == .git ? "已同步" : "工作副本干净"
            return "\(header) · \(cleanLabel)"
        }
        return "\(header) · \(parts.joined(separator: " · "))"
    }
}

/// 无交互、带超时保护的 Git / SVN 状态探测器与纯解析函数
public enum DirectoryVCSProbe {
    // MARK: - 探测类型

    /// 仅检测目录自身：存在 `.git`（文件或目录）→ `.git`；存在 `.svn`（目录）→ `.svn`
    nonisolated public static func detectVCSKind(
        atPath path: String,
        fileManager: FileManager = .default
    ) -> VCSKind? {
        let gitURL = URL(fileURLWithPath: path).appendingPathComponent(".git")
        if fileManager.fileExists(atPath: gitURL.path) {
            return .git
        }
        let svnURL = URL(fileURLWithPath: path).appendingPathComponent(".svn")
        var isDir: ObjCBool = false
        if fileManager.fileExists(atPath: svnURL.path, isDirectory: &isDir), isDir.boolValue {
            return .svn
        }
        return nil
    }

    // MARK: - 纯解析函数

    /// 解析 `git status --porcelain=v2 --branch` 输出
    nonisolated public static func parseGitPorcelainV2(
        _ output: String
    ) -> (branch: String?, pullCount: Int, pushCount: Int, dirtyCount: Int) {
        var branch: String?
        var pullCount = 0
        var pushCount = 0
        var dirtyCount = 0

        let lines = output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty { continue }

            if line.hasPrefix("# branch.head ") {
                let value = String(line.dropFirst("# branch.head ".count)).trimmingCharacters(in: .whitespaces)
                branch = (value == "(detached)") ? "HEAD" : (value.isEmpty ? nil : value)
            } else if line.hasPrefix("# branch.ab ") {
                let tokens = line.dropFirst("# branch.ab ".count).split(separator: " ")
                for token in tokens {
                    if token.hasPrefix("+"), let ahead = Int(token.dropFirst()) {
                        pushCount = abs(ahead)
                    } else if token.hasPrefix("-"), let behind = Int(token.dropFirst()) {
                        pullCount = abs(behind)
                    }
                }
            } else if !line.hasPrefix("#") {
                dirtyCount += 1
            }
        }

        return (branch, pullCount, pushCount, dirtyCount)
    }

    private static let svnDirtyCol1: Set<Character> = ["A", "C", "D", "M", "R", "!", "~", "?"]
    private static let svnDirtyCol2: Set<Character> = ["C", "M"]

    /// 解析 `svn status` / `svn status -u` 输出
    nonisolated public static func parseSVNStatus(
        _ output: String,
        includesRemote: Bool
    ) -> (pullCount: Int, dirtyCount: Int) {
        var pullCount = 0
        var dirtyCount = 0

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
            // 跳过树冲突说明续行（前 6 列全为空格且第 7 列为 '>'）
            if chars.count >= 7 && chars[6] == ">" && chars[0..<6].allSatisfy({ $0 == " " }) {
                continue
            }

            let col1 = chars[0]
            let col2 = chars.count > 1 ? chars[1] : " "
            let col7 = chars.count > 6 ? chars[6] : " "
            if svnDirtyCol1.contains(col1) || svnDirtyCol2.contains(col2) || col7 == "C" {
                dirtyCount += 1
            }

            if includesRemote && chars.count >= 9 && chars[8] == "*" {
                pullCount += 1
            }
        }

        return (pullCount, dirtyCount)
    }

    // MARK: - 可执行文件路径解析

    nonisolated public static func resolveExecutable(for kind: VCSKind, fileManager: FileManager = .default) -> String? {
        let candidates: [String]
        switch kind {
        case .git:
            candidates = ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        case .svn:
            candidates = ["/opt/homebrew/bin/svn", "/usr/local/bin/svn", "/usr/bin/svn"]
        }
        return candidates.first { fileManager.isExecutableFile(atPath: $0) }
    }

    // MARK: - 子进程探测

    /// 执行一次单仓库状态探测（无交互 + 超时保护）
    public static func probe(
        atPath path: String,
        kind: VCSKind,
        includeRemote: Bool,
        previousStatus: DirectoryVCSStatus? = nil,
        fileManager: FileManager = .default
    ) async -> DirectoryVCSStatus? {
        await Task.detached(priority: .utility) {
            guard let executable = resolveExecutable(for: kind, fileManager: fileManager) else {
                return nil
            }
            let now = Date()

            switch kind {
            case .git:
                var remoteSucceeded = false
                if includeRemote {
                    let fetchResult = runProcess(
                        executable: executable,
                        arguments: ["-C", path, "fetch", "--no-tags", "--quiet", "--no-recurse-submodules"],
                        timeoutSeconds: 8
                    )
                    remoteSucceeded = (fetchResult?.exitCode == 0)
                }

                guard let statusResult = runProcess(
                    executable: executable,
                    arguments: ["-C", path, "status", "--porcelain=v2", "--branch"],
                    timeoutSeconds: 5
                ), statusResult.exitCode == 0 else {
                    return previousStatus
                }

                let parsed = parseGitPorcelainV2(statusResult.stdout)
                let lastRemote = (includeRemote && remoteSucceeded) ? now : previousStatus?.lastRemoteCheck
                return DirectoryVCSStatus(
                    kind: .git,
                    branch: parsed.branch,
                    pullCount: parsed.pullCount,
                    pushCount: parsed.pushCount,
                    dirtyCount: parsed.dirtyCount,
                    lastLocalCheck: now,
                    lastRemoteCheck: lastRemote
                )

            case .svn:
                if includeRemote {
                    if let remoteResult = runProcess(
                        executable: executable,
                        arguments: ["status", "-u", "--non-interactive", path],
                        timeoutSeconds: 8
                    ), remoteResult.exitCode == 0 {
                        let parsed = parseSVNStatus(remoteResult.stdout, includesRemote: true)
                        return DirectoryVCSStatus(
                            kind: .svn,
                            branch: nil,
                            pullCount: parsed.pullCount,
                            pushCount: 0,
                            dirtyCount: parsed.dirtyCount,
                            lastLocalCheck: now,
                            lastRemoteCheck: now
                        )
                    }
                }

                guard let localResult = runProcess(
                    executable: executable,
                    arguments: ["status", "--non-interactive", path],
                    timeoutSeconds: 5
                ), localResult.exitCode == 0 else {
                    return previousStatus
                }

                let parsed = parseSVNStatus(localResult.stdout, includesRemote: false)
                return DirectoryVCSStatus(
                    kind: .svn,
                    branch: nil,
                    pullCount: previousStatus?.pullCount ?? 0,
                    pushCount: 0,
                    dirtyCount: parsed.dirtyCount,
                    lastLocalCheck: now,
                    lastRemoteCheck: previousStatus?.lastRemoteCheck
                )
            }
        }.value
    }

    /// 运行子进程（无交互 + 超时保护），可选传入 stdin 与工作目录，独立收集 stdout/stderr
    nonisolated public static func runProcess(
        executable: String,
        arguments: [String],
        stdinData: Data? = nil,
        currentDirectory: String? = nil,
        timeoutSeconds: TimeInterval
    ) -> (exitCode: Int32, stdout: String, stderr: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let currentDirectory, !currentDirectory.isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory)
        }

        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GCM_INTERACTIVE"] = "never"
        env["SSH_ASKPASS_REQUIRE"] = "never"
        env["LC_ALL"] = "C"
        let basePath = env["PATH"] ?? ""
        let requiredPath = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PATH"] = basePath.isEmpty ? requiredPath : "\(requiredPath):\(basePath)"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdinPipe: Pipe?
        if stdinData != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            stdinPipe = pipe
        } else {
            process.standardInput = FileHandle.nullDevice
            stdinPipe = nil
        }
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            semaphore.signal()
        }

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let outBox = DataBox()
        let errBox = DataBox()
        let readGroup = DispatchGroup()

        let outHandle = stdoutPipe.fileHandleForReading
        let errHandle = stderrPipe.fileHandleForReading

        do {
            try process.run()
        } catch {
            return nil
        }

        if let stdinData, let stdinPipe {
            DispatchQueue.global(qos: .utility).async {
                stdinPipe.fileHandleForWriting.write(stdinData)
                try? stdinPipe.fileHandleForWriting.close()
            }
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = outHandle.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errHandle.readDataToEndOfFile()
            readGroup.leave()
        }

        let waitResult = semaphore.wait(timeout: .now() + timeoutSeconds)
        if waitResult == .timedOut {
            process.terminate()
            _ = semaphore.wait(timeout: .now() + 0.5)
            return nil
        }

        _ = readGroup.wait(timeout: .now() + 1.0)
        let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
        let stderr = String(data: errBox.data, encoding: .utf8) ?? ""
        return (process.terminationStatus, stdout, stderr)
    }
}

/// 常用目录 Git/SVN 状态调度器：
/// - 本地状态默认每 1 分钟自动刷新
/// - 远端待拉取状态默认每 1 小时自动刷新，点击刷新按钮可立即强制刷新
@MainActor
public final class DirectoryVCSMonitor: ObservableObject {
    public static let shared = DirectoryVCSMonitor()
    public static let localRefreshInterval: TimeInterval = 60
    public static let remoteRefreshInterval: TimeInterval = 3600

    @Published public private(set) var statuses: [String: DirectoryVCSStatus] = [:]
    @Published public private(set) var isRefreshing: Bool = false

    private let fileManager: FileManager
    private var refreshTask: Task<Void, Never>?

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public func status(for path: String) -> DirectoryVCSStatus? {
        statuses[path]
    }

    /// 刷新指定路径列表中的 Git/SVN 状态（渐进写回 `statuses`）
    public func refresh(paths: [String], forceRemote: Bool = false, onlyMissing: Bool = false) {
        var seen = Set<String>()
        var targets: [(path: String, kind: VCSKind)] = []

        for path in paths where seen.insert(path).inserted {
            if let kind = DirectoryVCSProbe.detectVCSKind(atPath: path, fileManager: fileManager) {
                targets.append((path: path, kind: kind))
            } else if !onlyMissing {
                statuses.removeValue(forKey: path)
            }
        }

        if onlyMissing {
            targets = targets.filter { statuses[$0.path] == nil }
        }

        guard !targets.isEmpty else { return }

        if refreshTask != nil {
            if forceRemote {
                refreshTask?.cancel()
                refreshTask = nil
            } else if !onlyMissing {
                return
            }
        }

        let now = Date()
        let snapshots = statuses
        let workItems: [(path: String, kind: VCSKind, includeRemote: Bool, previous: DirectoryVCSStatus?)] = targets.map { target in
            let prev = snapshots[target.path]
            let needRemote: Bool
            if forceRemote {
                needRemote = true
            } else if let lastRemote = prev?.lastRemoteCheck {
                needRemote = now.timeIntervalSince(lastRemote) >= Self.remoteRefreshInterval
            } else {
                needRemote = true
            }
            return (target.path, target.kind, needRemote, prev)
        }

        let maxConcurrency = workItems.contains(where: \.includeRemote) ? 3 : 4
        let fm = fileManager

        if !onlyMissing || forceRemote {
            isRefreshing = true
        }

        let task = Task { @MainActor [weak self] in
            await withTaskGroup(of: (String, DirectoryVCSStatus?).self) { group in
                var index = 0
                let initial = min(maxConcurrency, workItems.count)
                for _ in 0..<initial {
                    let item = workItems[index]
                    index += 1
                    group.addTask {
                        let result = await DirectoryVCSProbe.probe(
                            atPath: item.path,
                            kind: item.kind,
                            includeRemote: item.includeRemote,
                            previousStatus: item.previous,
                            fileManager: fm
                        )
                        return (item.path, result)
                    }
                }

                while let (path, result) = await group.next() {
                    if Task.isCancelled { break }
                    if let result, let self {
                        self.statuses[path] = result
                    }
                    if index < workItems.count && !Task.isCancelled {
                        let item = workItems[index]
                        index += 1
                        group.addTask {
                            let nextResult = await DirectoryVCSProbe.probe(
                                atPath: item.path,
                                kind: item.kind,
                                includeRemote: item.includeRemote,
                                previousStatus: item.previous,
                                fileManager: fm
                            )
                            return (item.path, nextResult)
                        }
                    }
                }
            }

            guard let self else { return }
            if !Task.isCancelled {
                self.refreshTask = nil
                self.isRefreshing = false
            }
        }

        if !onlyMissing || forceRemote {
            refreshTask = task
        }
    }

    /// 单独刷新指定目录（右键菜单触发）
    public func refreshSingle(path: String, forceRemote: Bool = true) {
        guard let kind = DirectoryVCSProbe.detectVCSKind(atPath: path, fileManager: fileManager) else {
            statuses.removeValue(forKey: path)
            return
        }
        let previous = statuses[path]
        let fm = fileManager
        Task { @MainActor [weak self] in
            let result = await DirectoryVCSProbe.probe(
                atPath: path,
                kind: kind,
                includeRemote: forceRemote,
                previousStatus: previous,
                fileManager: fm
            )
            if let result, let self {
                self.statuses[path] = result
            }
        }
    }
}
