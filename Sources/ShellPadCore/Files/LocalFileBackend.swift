import Foundation

/// 本地文件面板后端：FileManager 驱动的目录浏览与文件操作
/// （参考 ApexTerm LocalTerminalSession 的 FileManager SFTP 实现，Finder 语义：拖入=复制、删除=废纸篓）
public final class LocalFileBackend {
    public static let shared = LocalFileBackend()

    private let fm = FileManager.default

    public init() {}

    // MARK: - 浏览

    /// 列出目录内容（目录优先，Finder 风格排序），非根目录自动附加 `..` 虚拟父级条目
    public func listDirectory(atPath path: String, includeHidden: Bool = false) throws -> [FileEntry] {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard fm.fileExists(atPath: url.path) else {
            throw FilePanelError.notFound(path)
        }

        var entries: [FileEntry] = []
        let children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            .contentModificationDateKey,
        ])

        for child in children {
            let name = child.lastPathComponent
            if !includeHidden && name.hasPrefix(".") { continue }
            entries.append(try entry(for: child, name: name))
        }

        entries.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }

        if url.path != "/" {
            let parent = url.deletingLastPathComponent()
            entries.insert(
                FileEntry(name: "..", path: parent.path, isDirectory: true),
                at: 0
            )
        }
        return entries
    }

    private func entry(for child: URL, name: String) throws -> FileEntry {
        let values = try child.resourceValues(forKeys: [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            .contentModificationDateKey,
        ])
        // POSIX 权限无 URLResourceKey，走 attributesOfItem
        let attrs = try? fm.attributesOfItem(atPath: child.path)
        let permissions = (attrs?[.posixPermissions] as? Int).map { UInt32($0) & 0o7777 } ?? 0o644
        return FileEntry(
            name: name,
            path: child.standardizedFileURL.path,
            isDirectory: values.isDirectory ?? false,
            isSymlink: values.isSymbolicLink ?? false,
            size: UInt64(values.fileSize ?? 0),
            permissions: permissions,
            modificationDate: values.contentModificationDate ?? Date()
        )
    }

    // MARK: - 增删改

    /// 在 `directory` 内创建无冲突的新目录名（"新建文件夹", "新建文件夹 2"...）
    @discardableResult
    public func createDirectory(in directory: String, name rawName: String = "新建文件夹") throws -> String {
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        let name = sanitized(rawName)
        let target = dirURL.appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: target.path) {
            throw FilePanelError.targetExists(target.lastPathComponent)
        }
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        return target.path
    }

    /// 在 `directory` 内创建空文件（同名冲突时抛错）
    @discardableResult
    public func createFile(in directory: String, name rawName: String) throws -> String {
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        let name = sanitized(rawName)
        let target = dirURL.appendingPathComponent(name)
        guard !name.isEmpty else { throw FilePanelError.invalidName(rawName) }
        if fm.fileExists(atPath: target.path) {
            throw FilePanelError.targetExists(name)
        }
        try Data().write(to: target, options: .atomic)
        return target.path
    }

    /// 重命名（保持所在目录不变）
    public func renameItem(atPath path: String, toName rawName: String) throws {
        let url = URL(fileURLWithPath: path)
        let name = sanitized(rawName)
        guard !name.isEmpty else { throw FilePanelError.invalidName(rawName) }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        guard target != url else { return }
        if fm.fileExists(atPath: target.path) {
            throw FilePanelError.targetExists(name)
        }
        try fm.moveItem(at: url, to: target)
    }

    /// 复制到目标目录，同名自动追加 "副本"/"副本 2" 后缀（Finder 语义）
    public func copyItems(atPaths paths: [String], toDirectory directory: String) throws {
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        let existing = Set((try? fm.contentsOfDirectory(atPath: dirURL.path)) ?? [])
        for path in paths {
            let url = URL(fileURLWithPath: path)
            let target = dirURL.appendingPathComponent(
                uniqueName(for: url.lastPathComponent, existingNames: existing)
            )
            try fm.copyItem(at: url, to: target)
        }
    }

    /// 移动到目标目录，同名自动追加后缀
    public func moveItems(atPaths paths: [String], toDirectory directory: String) throws {
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        let existing = Set((try? fm.contentsOfDirectory(atPath: dirURL.path)) ?? [])
        for path in paths {
            let url = URL(fileURLWithPath: path)
            guard url.deletingLastPathComponent().path != dirURL.path else { continue }
            let target = dirURL.appendingPathComponent(
                uniqueName(for: url.lastPathComponent, existingNames: existing)
            )
            try fm.moveItem(at: url, to: target)
        }
    }

    /// 移入废纸篓，不可用时直接删除
    public func trashItems(atPaths paths: [String]) throws {
        for path in paths {
            let url = URL(fileURLWithPath: path)
            do {
                try fm.trashItem(at: url, resultingItemURL: nil)
            } catch {
                try fm.removeItem(at: url)
            }
        }
    }

    /// 修改 POSIX 权限（八进制，如 0o644）
    public func setPermissions(_ permissions: Int, atPath path: String) throws {
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
    }

    public func isTextFile(atPath path: String, maxBytes: Int = 2 * 1024 * 1024) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard
            let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size <= maxBytes
        else { return false }
        guard let data = try? Data(contentsOf: url) else { return false }
        // 简易文本探测：可整体 UTF-8 解码且不含 NUL
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return !text.contains("\0")
    }

    // MARK: - 命名

    private func sanitized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
    }

    private func uniqueName(for name: String, existingNames: Set<String>) -> String {
        guard existingNames.contains(name) else { return name }
        let (stem, ext) = splitStemAndExtension(name)
        var index = 1
        while true {
            let suffix = index == 1 ? " 副本" : " 副本 \(index)"
            let candidate = ext.isEmpty ? "\(stem)\(suffix)" : "\(stem)\(suffix).\(ext)"
            if !existingNames.contains(candidate) {
                return candidate
            }
            index += 1
        }
    }

    private func splitStemAndExtension(_ name: String) -> (String, String) {
        guard !name.hasPrefix(".") else { return (name, "") }
        if let dot = name.lastIndex(of: "."), dot > name.startIndex {
            return (String(name[..<dot]), String(name[name.index(after: dot)...]))
        }
        return (name, "")
    }
}

/// 文件面板错误
public enum FilePanelError: LocalizedError, Equatable {
    case notFound(String)
    case targetExists(String)
    case invalidName(String)
    case remoteError(String)
    case binaryOrTooLarge
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .notFound(let path): return "路径不存在：\(path)"
        case .targetExists(let name): return "已存在同名项目：\(name)"
        case .invalidName(let name): return "无效的名称：\(name)"
        case .remoteError(let msg): return msg
        case .binaryOrTooLarge: return "二进制文件或超过 2MB，无法直接在线编辑"
        case .cancelled: return "操作已取消"
        }
    }
}
