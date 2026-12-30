import Darwin
import Foundation
import os

/// 基于系统 `/usr/bin/sftp` 的远程文件面板后端：
/// - 优先复用终端已建好的 OpenSSH `ControlMaster` 通道（免二次认证、跳板机与 2FA 无感复用）；
/// - socket 不可用或服务器禁用多路复用时自动降级为独立 `/usr/bin/sftp` 连接；
/// - 文件传输全程由原生 `sftp` 进程流式搬运，不占 ShellPad 主进程内存。
public final class RemoteSFTPBackend: Sendable {
    public let host: TunnelHostProfile
    public let controlSocketPath: String?
    private let password: String?

    /// 正在运行的传输子进程（按任务 ID 管理，用于取消）
    private let activeProcesses = OSAllocatedUnfairLock<[UUID: Process]>(initialState: [:])
    private let cancelledIDs = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])

    public init(host: TunnelHostProfile, controlSocketPath: String?, password: String? = nil) {
        self.host = host
        self.controlSocketPath = controlSocketPath
        self.password = password
    }

    // MARK: - 路径与转义（纯函数）

    /// 将路径转义为 `sftp` 命令安全的双引号参数
    public static func escapeSFTPPath(_ raw: String) -> String {
        let escaped = raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    /// 拼接远程 POSIX 路径
    public static func joinPath(_ directory: String, name: String) -> String {
        let cleanDir = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanName.hasPrefix("/") { return cleanName }
        if cleanDir.isEmpty || cleanDir == "/" {
            return "/\(cleanName)"
        }
        let base = cleanDir.hasSuffix("/") ? String(cleanDir.dropLast()) : cleanDir
        return "\(base)/\(cleanName)"
    }

    /// 计算远程 POSIX 父目录路径
    public static func parentPath(of path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/" else { return "/" }
        var normalized = trimmed
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        guard normalized != "/" else { return "/" }
        if let slash = normalized.lastIndex(of: "/") {
            let parent = String(normalized[..<slash])
            return parent.isEmpty ? "/" : parent
        }
        return "/"
    }

    /// 清洗新建/重命名输入
    public static func sanitizedName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\0", with: "")
    }

    // MARK: - 解析器（纯函数）

    /// 解析 `sftp` `ls -la` 的权限字符串（如 `drwxr-xr-x`、`lrwxrwxrwx`、`-rwsr-x--T`）
    public static func parsePermissions(_ mode: String) -> (permissions: UInt32, isDirectory: Bool, isSymlink: Bool) {
        let chars = Array(mode)
        guard chars.count >= 10 else {
            return (0o644, false, false)
        }
        let isDirectory = chars[0] == "d"
        let isSymlink = chars[0] == "l"
        var perms: UInt32 = 0

        if chars[1] == "r" { perms |= 0o400 }
        if chars[2] == "w" { perms |= 0o200 }
        switch chars[3] {
        case "x": perms |= 0o100
        case "s": perms |= 0o4100
        case "S": perms |= 0o4000
        default: break
        }

        if chars[4] == "r" { perms |= 0o040 }
        if chars[5] == "w" { perms |= 0o020 }
        switch chars[6] {
        case "x": perms |= 0o010
        case "s": perms |= 0o2010
        case "S": perms |= 0o2000
        default: break
        }

        if chars[7] == "r" { perms |= 0o004 }
        if chars[8] == "w" { perms |= 0o002 }
        switch chars[9] {
        case "x": perms |= 0o001
        case "t": perms |= 0o1001
        case "T": perms |= 0o1000
        default: break
        }

        return (perms, isDirectory, isSymlink)
    }

    /// 解析 `sftp` 的 `pwd` 输出：`Remote working directory: /home/ops`
    public static func parseWorkingDirectory(_ output: String) -> String? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("Remote working directory:") {
                let path = line.dropFirst("Remote working directory:".count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if path.hasPrefix("/") {
                    return path
                }
            }
        }
        return nil
    }

    /// 解析 `sftp` `ls -la` 输出为 `FileEntry` 数组（目录优先、Finder 风格排序、非根目录含 `..`）
    public static func parseLSOutput(
        _ output: String,
        directory: String,
        includeHidden: Bool = false,
        referenceDate: Date = Date()
    ) -> [FileEntry] {
        let normalizedDir = directory.isEmpty ? "/" : directory
        var entries: [FileEntry] = []

        // 匹配 POSIX `ls -la` 行：兼容 OpenSSH sftp 的 `?` 链接计数及英文/ISO/中文月份日期格式
        let englishPattern = #"^([dlcbps-][rwxstST-]{9}[+@.]?)\s+(?:\d+|\?)\s+\S+\s+\S+\s+(\d+)\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{2}:\d{2}|\d{4})\s+(.+)$"#
        let isoPattern = #"^([dlcbps-][rwxstST-]{9}[+@.]?)\s+(?:\d+|\?)\s+\S+\s+\S+\s+(\d+)\s+(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2})\s+(.+)$"#
        let cnPattern = #"^([dlcbps-][rwxstST-]{9}[+@.]?)\s+(?:\d+|\?)\s+\S+\s+\S+\s+(\d+)\s+(\d{1,2})月\s+(\d{1,2})\s+(\d{2}:\d{2}|\d{4})\s+(.+)$"#
        guard let englishRegex = try? NSRegularExpression(pattern: englishPattern),
              let isoRegex = try? NSRegularExpression(pattern: isoPattern),
              let cnRegex = try? NSRegularExpression(pattern: cnPattern) else { return [] }

        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty
                || line.hasPrefix("sftp>")
                || line.hasPrefix("Connected to ")
                || line.hasPrefix("Changing to:")
                || line.hasPrefix("Remote working directory:")
                || line.hasPrefix("total ") {
                continue
            }

            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)

            let modeStr: String
            let sizeStr: String
            let modDate: Date
            var name: String

            if let match = englishRegex.firstMatch(in: line, range: range), match.numberOfRanges >= 7 {
                modeStr = nsLine.substring(with: match.range(at: 1))
                sizeStr = nsLine.substring(with: match.range(at: 2))
                let monthStr = nsLine.substring(with: match.range(at: 3))
                let dayStr = nsLine.substring(with: match.range(at: 4))
                let timeOrYearStr = nsLine.substring(with: match.range(at: 5))
                name = nsLine.substring(with: match.range(at: 6))
                modDate = parseLSDate(month: monthStr, day: dayStr, timeOrYear: timeOrYearStr, referenceDate: referenceDate)
            } else if let match = isoRegex.firstMatch(in: line, range: range), match.numberOfRanges >= 6 {
                modeStr = nsLine.substring(with: match.range(at: 1))
                sizeStr = nsLine.substring(with: match.range(at: 2))
                let datePart = nsLine.substring(with: match.range(at: 3))
                let timePart = nsLine.substring(with: match.range(at: 4))
                name = nsLine.substring(with: match.range(at: 5))
                modDate = parseISODate(datePart: datePart, timePart: timePart, referenceDate: referenceDate)
            } else if let match = cnRegex.firstMatch(in: line, range: range), match.numberOfRanges >= 7 {
                modeStr = nsLine.substring(with: match.range(at: 1))
                sizeStr = nsLine.substring(with: match.range(at: 2))
                let monthNum = Int(nsLine.substring(with: match.range(at: 3))) ?? 1
                let dayStr = nsLine.substring(with: match.range(at: 4))
                let timeOrYearStr = nsLine.substring(with: match.range(at: 5))
                name = nsLine.substring(with: match.range(at: 6))
                modDate = parseNumericMonthDate(month: monthNum, day: dayStr, timeOrYear: timeOrYearStr, referenceDate: referenceDate)
            } else {
                continue
            }

            let (perms, isDir, isSymlink) = parsePermissions(modeStr)
            if isSymlink, let arrow = name.range(of: " -> ") {
                name = String(name[..<arrow.lowerBound])
            }
            if name == "." || name == ".." {
                continue
            }
            if !includeHidden && name.hasPrefix(".") {
                continue
            }

            let size = UInt64(sizeStr) ?? 0
            let fullPath = joinPath(normalizedDir, name: name)

            entries.append(FileEntry(
                name: name,
                path: fullPath,
                isDirectory: isDir,
                isSymlink: isSymlink,
                size: size,
                permissions: perms,
                modificationDate: modDate
            ))
        }

        entries.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }

        if normalizedDir != "/" {
            entries.insert(
                FileEntry(name: "..", path: parentPath(of: normalizedDir), isDirectory: true),
                at: 0
            )
        }
        return entries
    }

    private static func parseLSDate(month: String, day: String, timeOrYear: String, referenceDate: Date) -> Date {
        let months: [String: Int] = [
            "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
            "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
        ]
        guard let monthNum = months[month.lowercased()] else {
            return referenceDate
        }
        return parseNumericMonthDate(month: monthNum, day: day, timeOrYear: timeOrYear, referenceDate: referenceDate)
    }

    private static func parseNumericMonthDate(month: Int, day: String, timeOrYear: String, referenceDate: Date) -> Date {
        guard let dayNum = Int(day) else { return referenceDate }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let refYear = cal.component(.year, from: referenceDate)

        var comps = DateComponents()
        comps.month = month
        comps.day = dayNum

        if timeOrYear.contains(":") {
            let parts = timeOrYear.split(separator: ":")
            comps.year = refYear
            comps.hour = parts.count > 0 ? Int(parts[0]) : 0
            comps.minute = parts.count > 1 ? Int(parts[1]) : 0
            if let candidate = cal.date(from: comps) {
                // 若按当年解析比当前时间晚超过 1 天，说明是去年文件
                if candidate > referenceDate.addingTimeInterval(86_400) {
                    comps.year = refYear - 1
                    return cal.date(from: comps) ?? candidate
                }
                return candidate
            }
        } else if let yearNum = Int(timeOrYear) {
            comps.year = yearNum
            comps.hour = 0
            comps.minute = 0
            return cal.date(from: comps) ?? referenceDate
        }
        return referenceDate
    }

    private static func parseISODate(datePart: String, timePart: String, referenceDate: Date) -> Date {
        let datePieces = datePart.split(separator: "-")
        let timePieces = timePart.split(separator: ":")
        guard datePieces.count == 3,
              let year = Int(datePieces[0]),
              let month = Int(datePieces[1]),
              let day = Int(datePieces[2]) else {
            return referenceDate
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = timePieces.count > 0 ? Int(timePieces[0]) : 0
        comps.minute = timePieces.count > 1 ? Int(timePieces[1]) : 0
        return cal.date(from: comps) ?? referenceDate
    }

    /// 解析 `sftp` PTY 进度输出（如 `archive.tar.gz   42%   42MB  14.2MB/s   00:04`）
    public static func parseTransferProgress(_ chunk: String) -> TransferProgressUpdate? {
        // 用 \r 和 \n 切分，取最后一条包含百分比的片段
        let parts = chunk.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        let pattern = #"(\d{1,3})%\s+([0-9.]+[A-Za-z]+)\s+([0-9.]+[A-Za-z]+/s|--?\.-+[A-Za-z]+/s)(?:\s+([0-9:]+|--:--)(?:\s+ETA)?)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }

        for part in parts.reversed() {
            let clean = part.trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty else { continue }
            let ns = clean as NSString
            let range = NSRange(location: 0, length: ns.length)
            guard let match = regex.firstMatch(in: clean, range: range), match.numberOfRanges >= 4 else {
                continue
            }
            let percent = Double(ns.substring(with: match.range(at: 1))) ?? 0
            let transferred = ns.substring(with: match.range(at: 2))
            let speed = ns.substring(with: match.range(at: 3))
            let eta: String? = (match.numberOfRanges >= 5 && match.range(at: 4).location != NSNotFound)
                ? ns.substring(with: match.range(at: 4))
                : nil
            return TransferProgressUpdate(
                percent: percent,
                transferredText: transferred,
                speedText: speed.contains("-.-") ? nil : speed,
                etaText: (eta == "--:--") ? nil : eta
            )
        }
        return nil
    }

    /// 从 `sftp` 的 stdout/stderr 中提取可读错误文本（忽略 `Connected to ...`、警告横幅与 `ls -la` 目录条目行）
    public static func extractErrorMessage(stdout: String, stderr: String, exitCode: Int32 = 0) -> String? {
        let ignoredPrefixes = [
            "sftp>",
            "Connected to ",
            "Warning: Permanently added ",
            "Authenticated to ",
            "Changing to:",
            "Remote working directory:",
            "Fetching ",
            "Uploading ",
        ]
        let errorKeywords = [
            "No such file",
            "Permission denied",
            "Couldn't",
            "Can't ",
            "Unable to",
            "Connection closed",
            "Connection refused",
            "Connection timed out",
            "Could not resolve hostname",
            "Host key verification failed",
            "subsystem request failed",
            "Broken pipe",
            "File already exists",
            "Directory not empty",
            "Failure",
            "not found",
        ]
        let lsLineRegex = try? NSRegularExpression(pattern: #"^[dlcbps-][rwxstST-]{9}"#)
        var fallbackStderrLines: [String] = []

        for (index, source) in [stderr, stdout].enumerated() {
            let isStderr = (index == 0)
            for rawLine in source.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }
                if ignoredPrefixes.contains(where: { line.hasPrefix($0) }) {
                    continue
                }
                if let lsLineRegex {
                    let ns = line as NSString
                    if lsLineRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil {
                        continue
                    }
                }
                if line.hasPrefix("remote ") || line.hasPrefix("stat remote:") || line.hasPrefix("Couldn't ") || line.hasPrefix("ssh:") {
                    return line
                }
                if errorKeywords.contains(where: { line.localizedCaseInsensitiveContains($0) }) {
                    return line
                }
                if isStderr && !line.hasPrefix("Warning:") {
                    fallbackStderrLines.append(line)
                }
            }
        }
        if exitCode != 0, let firstFallback = fallbackStderrLines.first {
            return firstFallback
        }
        return nil
    }

    // MARK: - 高层异步文件操作

    /// 获取远程家目录绝对路径（例如 `/root`、`/home/ops`）
    public func resolveHomeDirectory() async throws -> String {
        let result = try await runSFTP(commands: ["pwd"])
        if let dir = Self.parseWorkingDirectory(result.stdout) {
            return dir
        }
        if let err = Self.extractErrorMessage(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode) {
            throw FilePanelError.remoteError(err)
        }
        throw FilePanelError.remoteError("无法获取远程家目录（exit \(result.exitCode)）")
    }

    /// 列出指定远程目录内容
    public func listDirectory(atPath path: String, includeHidden: Bool = false) async throws -> [FileEntry] {
        let target = path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "." : path
        let commands = [
            "cd \(Self.escapeSFTPPath(target))",
            "pwd",
            "ls -la",
        ]
        let result = try await runSFTP(commands: commands)
        let resolvedDir = Self.parseWorkingDirectory(result.stdout) ?? target

        if let err = Self.extractErrorMessage(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode) {
            throw FilePanelError.remoteError(err)
        }

        if result.exitCode != 0 && Self.parseWorkingDirectory(result.stdout) == nil {
            throw FilePanelError.remoteError("读取远程目录失败（exit \(result.exitCode)）")
        }

        return Self.parseLSOutput(result.stdout, directory: resolvedDir, includeHidden: includeHidden)
    }

    /// 获取远程目录当前已有文件名集合（用于上传重名检测）
    public func existingNames(in directory: String) async throws -> Set<String> {
        let entries = try await listDirectory(atPath: directory, includeHidden: true)
        return Set(entries.filter { !$0.isParentNavigationEntry }.map(\.name))
    }

    /// 在远程目录新建文件夹
    @discardableResult
    public func createDirectory(in directory: String, name rawName: String) async throws -> String {
        let name = Self.sanitizedName(rawName)
        guard !name.isEmpty else { throw FilePanelError.invalidName(rawName) }
        let fullPath = Self.joinPath(directory, name: name)
        let result = try await runSFTP(commands: ["mkdir \(Self.escapeSFTPPath(fullPath))"])
        if let err = Self.extractErrorMessage(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode) {
            throw FilePanelError.remoteError(err)
        }
        if result.exitCode != 0 {
            throw FilePanelError.remoteError("新建远程文件夹失败（exit \(result.exitCode)）")
        }
        return fullPath
    }

    /// 重命名远程文件或目录
    public func renameItem(atPath path: String, toName rawName: String) async throws {
        let name = Self.sanitizedName(rawName)
        guard !name.isEmpty else { throw FilePanelError.invalidName(rawName) }
        let target = Self.joinPath(Self.parentPath(of: path), name: name)
        guard target != path else { return }
        let result = try await runSFTP(commands: [
            "rename \(Self.escapeSFTPPath(path)) \(Self.escapeSFTPPath(target))"
        ])
        if let err = Self.extractErrorMessage(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode) {
            throw FilePanelError.remoteError(err)
        }
        if result.exitCode != 0 {
            throw FilePanelError.remoteError("重命名失败（exit \(result.exitCode)）")
        }
    }

    /// 永久删除远程文件或目录（目录自动递归展开，符号链接仅删除链接本身）
    public func deleteItems(_ entries: [FileEntry]) async throws {
        let targets = entries.filter(\.isModifiableItem)
        guard !targets.isEmpty else { return }

        var commands: [String] = []
        for entry in targets {
            if entry.isDirectory && !entry.isSymlink {
                let subCommands = try await collectRecursiveDeleteCommands(for: entry.path)
                commands.append(contentsOf: subCommands)
            } else {
                commands.append("rm \(Self.escapeSFTPPath(entry.path))")
            }
        }

        let result = try await runSFTP(commands: commands)
        if let err = Self.extractErrorMessage(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode) {
            throw FilePanelError.remoteError(err)
        }
        if result.exitCode != 0 {
            throw FilePanelError.remoteError("删除远程项目失败（exit \(result.exitCode)）")
        }
    }

    private func collectRecursiveDeleteCommands(for directory: String, depth: Int = 0) async throws -> [String] {
        guard depth <= 16 else {
            throw FilePanelError.remoteError("目录层级过深（超过 16 层），已中止递归删除")
        }
        let children = try await listDirectory(atPath: directory, includeHidden: true)
            .filter { !$0.isParentNavigationEntry }
        var commands: [String] = []
        for child in children {
            if child.isDirectory && !child.isSymlink {
                commands.append(contentsOf: try await collectRecursiveDeleteCommands(for: child.path, depth: depth + 1))
            } else {
                commands.append("rm \(Self.escapeSFTPPath(child.path))")
            }
        }
        commands.append("rmdir \(Self.escapeSFTPPath(directory))")
        return commands
    }

    /// 拉取远程小文本文件（≤ 2MB 且非二进制）
    public func readTextFile(atPath path: String, maxBytes: Int = 2 * 1024 * 1024) async throws -> String {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shellpad-sftp-edit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let result = try await runSFTP(commands: [
            "get \(Self.escapeSFTPPath(path)) \(Self.escapeSFTPPath(tempURL.path))"
        ])
        if let err = Self.extractErrorMessage(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode) {
            throw FilePanelError.remoteError(err)
        }
        guard FileManager.default.fileExists(atPath: tempURL.path) else {
            throw FilePanelError.remoteError("无法拉取远程文件（exit \(result.exitCode)）")
        }
        let size = (try? tempURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxBytes else {
            throw FilePanelError.binaryOrTooLarge
        }
        let data = try Data(contentsOf: tempURL)
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
            throw FilePanelError.binaryOrTooLarge
        }
        return text
    }

    /// 将编辑后的文本写回远程文件
    public func writeTextFile(_ content: String, toPath path: String) async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("shellpad-sftp-save-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        try Data(content.utf8).write(to: tempURL, options: .atomic)
        let result = try await runSFTP(commands: [
            "put \(Self.escapeSFTPPath(tempURL.path)) \(Self.escapeSFTPPath(path))"
        ])
        if let err = Self.extractErrorMessage(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode) {
            throw FilePanelError.remoteError(err)
        }
        if result.exitCode != 0 {
            throw FilePanelError.remoteError("保存远程文件失败（exit \(result.exitCode)）")
        }
    }

    /// 上传本地文件或目录到指定远程目录（流式、支持进度与取消）
    public func uploadItem(
        localPath: String,
        toRemoteDirectory remoteDir: String,
        taskID: UUID,
        onProgress: @escaping @Sendable (TransferProgressUpdate) -> Void
    ) async throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: localPath, isDirectory: &isDir) else {
            throw FilePanelError.notFound(localPath)
        }
        let name = URL(fileURLWithPath: localPath).lastPathComponent
        let targetPath = Self.joinPath(remoteDir, name: name)
        let putCmd = isDir.boolValue
            ? "put -r \(Self.escapeSFTPPath(localPath)) \(Self.escapeSFTPPath(remoteDir))"
            : "put \(Self.escapeSFTPPath(localPath)) \(Self.escapeSFTPPath(targetPath))"

        let result = try await runSFTPWithProgress(commands: [putCmd], taskID: taskID, onProgress: onProgress)
        if isCancelled(taskID) {
            throw FilePanelError.cancelled
        }
        if result.exitCode != 0 {
            let msg = Self.extractErrorMessage(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode)
                ?? "上传失败（exit \(result.exitCode)）"
            throw FilePanelError.remoteError(msg)
        }
    }

    /// 下载远程文件或目录到本地指定目录（流式、支持进度与取消）
    public func downloadItem(
        remoteEntry: FileEntry,
        toLocalDirectory localDir: String,
        taskID: UUID,
        onProgress: @escaping @Sendable (TransferProgressUpdate) -> Void
    ) async throws {
        let localTarget = URL(fileURLWithPath: localDir, isDirectory: true)
            .appendingPathComponent(remoteEntry.name).path
        let getCmd = remoteEntry.isDirectory
            ? "get -r \(Self.escapeSFTPPath(remoteEntry.path)) \(Self.escapeSFTPPath(localDir))"
            : "get \(Self.escapeSFTPPath(remoteEntry.path)) \(Self.escapeSFTPPath(localTarget))"

        let result = try await runSFTPWithProgress(commands: [getCmd], taskID: taskID, onProgress: onProgress)
        if isCancelled(taskID) {
            throw FilePanelError.cancelled
        }
        if result.exitCode != 0 {
            let msg = Self.extractErrorMessage(stdout: result.stdout, stderr: result.stderr, exitCode: result.exitCode)
                ?? "下载失败（exit \(result.exitCode)）"
            throw FilePanelError.remoteError(msg)
        }
    }

    /// 取消正在执行的上传/下载子进程
    public func cancelTransfer(id: UUID) {
        cancelledIDs.withLock { _ = $0.insert(id) }
        let proc = activeProcesses.withLock { $0.removeValue(forKey: id) }
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    private func isCancelled(_ id: UUID) -> Bool {
        cancelledIDs.withLock { $0.contains(id) }
    }

    // MARK: - 底层 `/usr/bin/sftp` 调用（ControlMaster 优先 + 独立连接降级）

    private struct SFTPResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private func hasLiveControlSocket() -> Bool {
        guard let controlSocketPath, !controlSocketPath.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: controlSocketPath)
    }

    private func shouldFallbackToStandalone(result: SFTPResult) -> Bool {
        guard result.exitCode != 0 else { return false }
        let combined = result.stderr + "\n" + result.stdout
        return combined.localizedCaseInsensitiveContains("ControlSocket")
            || combined.localizedCaseInsensitiveContains("mux_")
            || combined.localizedCaseInsensitiveContains("Connection closed")
    }

    private func runSFTP(commands: [String]) async throws -> SFTPResult {
        if hasLiveControlSocket(), let controlSocketPath {
            let pooled = try await executeSFTP(commands: commands, controlPath: controlSocketPath, taskID: nil, usePTY: false, onProgress: nil)
            if !shouldFallbackToStandalone(result: pooled) {
                return pooled
            }
        }
        return try await executeSFTP(commands: commands, controlPath: nil, taskID: nil, usePTY: false, onProgress: nil)
    }

    private func runSFTPWithProgress(
        commands: [String],
        taskID: UUID,
        onProgress: @escaping @Sendable (TransferProgressUpdate) -> Void
    ) async throws -> SFTPResult {
        defer {
            cancelledIDs.withLock { _ = $0.remove(taskID) }
        }
        if hasLiveControlSocket(), let controlSocketPath {
            let pooled = try await executeSFTP(commands: commands, controlPath: controlSocketPath, taskID: taskID, usePTY: true, onProgress: onProgress)
            if isCancelled(taskID) || !shouldFallbackToStandalone(result: pooled) {
                return pooled
            }
        }
        if isCancelled(taskID) {
            throw FilePanelError.cancelled
        }
        return try await executeSFTP(commands: commands, controlPath: nil, taskID: taskID, usePTY: true, onProgress: onProgress)
    }

    private func executeSFTP(
        commands: [String],
        controlPath: String?,
        taskID: UUID?,
        usePTY: Bool,
        onProgress: (@Sendable (TransferProgressUpdate) -> Void)?
    ) async throws -> SFTPResult {
        let host = self.host
        let password = self.password
        let activeProcesses = self.activeProcesses
        let cancelledIDs = self.cancelledIDs

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    if let taskID, cancelledIDs.withLock({ $0.contains(taskID) }) {
                        throw FilePanelError.cancelled
                    }

                    var env = ProcessInfo.processInfo.environment
                    env["LC_ALL"] = "C"
                    env["LANG"] = "C"

                    var askPassPath: String?
                    var useAskPass = false
                    if controlPath == nil, host.authMethod == .password, let password, !password.isEmpty {
                        let scriptURL = FileManager.default.temporaryDirectory
                            .appendingPathComponent("shellpad-sftp-askpass-\(UUID().uuidString).sh")
                        let scriptBody = "#!/bin/sh\nprintf '%s\\n' \"$SHELLPAD_SSH_SECRET\"\n"
                        if (try? Data(scriptBody.utf8).write(to: scriptURL, options: .atomic)) != nil {
                            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
                            askPassPath = scriptURL.path
                            env["SSH_ASKPASS"] = scriptURL.path
                            env["SSH_ASKPASS_REQUIRE"] = "force"
                            env["DISPLAY"] = env["DISPLAY"] ?? "shellpad:0"
                            env["SHELLPAD_SSH_SECRET"] = password
                            useAskPass = true
                        }
                    }
                    defer {
                        if let askPassPath {
                            unlink(askPassPath)
                        }
                    }

                    let args = SSHTunnelManager.buildSFTPArguments(
                        for: host,
                        controlPath: controlPath,
                        useAskPass: useAskPass
                    )

                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
                    process.arguments = args
                    process.environment = env

                    let stdinPipe = Pipe()
                    let stderrPipe = Pipe()
                    process.standardInput = stdinPipe
                    process.standardError = stderrPipe

                    var stdoutPipe: Pipe?
                    var ptyMasterFd: Int32 = -1
                    var ptySlaveFd: Int32 = -1
                    var slaveHandle: FileHandle?

                    if usePTY, openpty(&ptyMasterFd, &ptySlaveFd, nil, nil, nil) == 0 {
                        // 设置宽列数避免进度行被强制换行截断
                        var ws = winsize(ws_row: 24, ws_col: 200, ws_xpixel: 0, ws_ypixel: 0)
                        _ = ioctl(ptySlaveFd, TIOCSWINSZ, &ws)
                        slaveHandle = FileHandle(fileDescriptor: ptySlaveFd, closeOnDealloc: false)
                        process.standardOutput = slaveHandle
                    } else {
                        let pipe = Pipe()
                        stdoutPipe = pipe
                        process.standardOutput = pipe
                    }

                    let stdoutLock = OSAllocatedUnfairLock<Data>(initialState: Data())
                    let stderrLock = OSAllocatedUnfairLock<Data>(initialState: Data())
                    let readGroup = DispatchGroup()

                    readGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        defer { readGroup.leave() }
                        let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        stderrLock.withLock { $0.append(data) }
                    }

                    readGroup.enter()
                    let masterToRead = ptyMasterFd
                    let pipeToRead = stdoutPipe
                    DispatchQueue.global(qos: .utility).async {
                        defer { readGroup.leave() }
                        if masterToRead >= 0 {
                            var buf = [UInt8](repeating: 0, count: 4096)
                            var lastReportedPercent = -1.0
                            var lastReportTime = Date.distantPast
                            while true {
                                let count = read(masterToRead, &buf, buf.count)
                                if count <= 0 { break }
                                let chunk = Data(buf[0..<count])
                                stdoutLock.withLock { $0.append(chunk) }
                                if let onProgress, let text = String(data: chunk, encoding: .utf8),
                                   let update = Self.parseTransferProgress(text) {
                                    let now = Date()
                                    if update.percent >= 100 || abs(update.percent - lastReportedPercent) >= 1 || now.timeIntervalSince(lastReportTime) >= 0.15 {
                                        lastReportedPercent = update.percent
                                        lastReportTime = now
                                        onProgress(update)
                                    }
                                }
                            }
                            close(masterToRead)
                        } else if let pipeToRead {
                            let data = pipeToRead.fileHandleForReading.readDataToEndOfFile()
                            stdoutLock.withLock { $0.append(data) }
                        }
                    }

                    if let taskID {
                        activeProcesses.withLock { $0[taskID] = process }
                    }
                    defer {
                        if let taskID {
                            activeProcesses.withLock { _ = $0.removeValue(forKey: taskID) }
                        }
                    }

                    do {
                        try process.run()
                    } catch {
                        if ptySlaveFd >= 0 { close(ptySlaveFd) }
                        if ptyMasterFd >= 0 { close(ptyMasterFd) }
                        throw FilePanelError.remoteError("启动 sftp 失败：\(error.localizedDescription)")
                    }

                    // 子进程继承 slave fd 后父进程立即关闭 slave 副本，否则 master read 不会收到 EOF
                    if ptySlaveFd >= 0 {
                        close(ptySlaveFd)
                    }

                    let script = (commands + ["bye"]).joined(separator: "\n") + "\n"
                    let writeFd = stdinPipe.fileHandleForWriting.fileDescriptor
                    if writeFd >= 0 {
                        _ = fcntl(writeFd, F_SETNOSIGPIPE, 1)
                    }
                    if let data = script.data(using: .utf8) {
                        try? stdinPipe.fileHandleForWriting.write(contentsOf: data)
                    }
                    try? stdinPipe.fileHandleForWriting.close()

                    process.waitUntilExit()
                    readGroup.wait()

                    let stdoutText = String(data: stdoutLock.withLock { $0 }, encoding: .utf8) ?? ""
                    let stderrText = String(data: stderrLock.withLock { $0 }, encoding: .utf8) ?? ""
                    continuation.resume(returning: SFTPResult(exitCode: process.terminationStatus, stdout: stdoutText, stderr: stderrText))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
