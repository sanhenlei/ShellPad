import Combine
import Darwin
import Foundation

/// 常用目录子条目：支持二级（一级根目录直接子文件夹）与三级（二级目录下直接子文件夹）
public struct FavoriteDirectoryChild: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let children: [FavoriteDirectoryChild]

    public init(name: String, path: String, children: [FavoriteDirectoryChild] = []) {
        self.name = name
        self.path = path
        self.children = children
    }
}

/// 常用目录一级分组：用户手动添加的根目录及其直接子文件夹列表
public struct FavoriteDirectoryGroup: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public let path: String
    public let displayName: String
    public let exists: Bool
    public let children: [FavoriteDirectoryChild]

    public init(path: String, displayName: String, exists: Bool, children: [FavoriteDirectoryChild]) {
        self.path = path
        self.displayName = displayName
        self.exists = exists
        self.children = children
    }
}

/// 本地常用目录存储与文件系统监听：
/// - 管理三级目录树（一级为用户添加的根目录，支持增删、折叠与拖拽排序；二级、三级为实时扫描的直接子文件夹）
/// - 持久化委托至 `ShellPadSettings`（本机独立，不进入云盘同步目录）
@MainActor
public final class FavoriteDirectoriesStore: ObservableObject {
    public static let shared = FavoriteDirectoriesStore()

    @Published public private(set) var groups: [FavoriteDirectoryGroup] = []
    @Published public private(set) var collapsedPaths: Set<String> = []
    @Published public private(set) var collapsedChildPaths: Set<String> = []

    private let settings: ShellPadSettings
    private let fileManager: FileManager
    nonisolated(unsafe) private var watchers: [String: DispatchSourceFileSystemObject] = [:]
    nonisolated(unsafe) private var debounceTask: Task<Void, Never>?

    public init(settings: ShellPadSettings? = nil, fileManager: FileManager = .default) {
        let resolvedSettings = settings ?? .shared
        self.settings = resolvedSettings
        self.fileManager = fileManager
        self.collapsedPaths = Set(resolvedSettings.favoriteDirectoriesCollapsed)
        reloadAll()
    }

    deinit {
        debounceTask?.cancel()
        for (_, source) in watchers {
            source.cancel()
        }
    }

    // MARK: - 增删改查

    /// 添加一个或多个一级目录（自动标准化、校验为已存在目录、按顺序去重）
    @discardableResult
    public func addDirectories(_ rawPaths: [String]) -> Int {
        var current = settings.favoriteDirectoryPaths
        var existing = Set(current)
        var added = 0

        for raw in rawPaths {
            let normalized = Self.normalizePath(raw)
            guard !normalized.isEmpty, !existing.contains(normalized) else { continue }
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            current.append(normalized)
            existing.insert(normalized)
            added += 1
        }

        guard added > 0 else { return 0 }
        settings.favoriteDirectoryPaths = current
        reloadAll()
        return added
    }

    /// 移出一个一级目录（仅移出列表，不删除磁盘文件）
    public func removeDirectory(_ path: String) {
        let normalized = Self.normalizePath(path)
        let updated = settings.favoriteDirectoryPaths.filter { $0 != normalized }
        guard updated.count != settings.favoriteDirectoryPaths.count else { return }
        settings.favoriteDirectoryPaths = updated
        if collapsedPaths.remove(normalized) != nil {
            settings.favoriteDirectoriesCollapsed = Array(collapsedPaths).sorted()
        }
        reloadAll()
    }

    /// 拖拽重排：将 `sourcePath` 移动到 `targetPath` 的位置
    public func moveDirectory(from sourcePath: String, to targetPath: String) {
        let reordered = Self.reorder(settings.favoriteDirectoryPaths, moving: sourcePath, to: targetPath)
        guard reordered != settings.favoriteDirectoryPaths else { return }
        settings.favoriteDirectoryPaths = reordered
        let byPath = Dictionary(uniqueKeysWithValues: groups.map { ($0.path, $0) })
        groups = reordered.compactMap { path in
            guard let existing = byPath[path] else { return nil }
            return FavoriteDirectoryGroup(
                path: existing.path,
                displayName: Self.displayName(for: existing.path, among: reordered),
                exists: existing.exists,
                children: existing.children
            )
        }
    }

    /// 切换指定一级目录的折叠状态
    public func toggleCollapsed(_ path: String) {
        if collapsedPaths.contains(path) {
            collapsedPaths.remove(path)
        } else {
            collapsedPaths.insert(path)
        }
        settings.favoriteDirectoriesCollapsed = Array(collapsedPaths).sorted()
    }

    /// 全部展开或全部折叠一级与二级目录
    public func setAllCollapsed(_ collapsed: Bool) {
        if collapsed {
            collapsedPaths = Set(groups.map(\.path))
            collapsedChildPaths = Set(groups.flatMap {
                $0.children.filter { !$0.children.isEmpty }.map(\.path)
            })
        } else {
            collapsedPaths.removeAll()
            collapsedChildPaths.removeAll()
        }
        syncWatchers()
        settings.favoriteDirectoriesCollapsed = Array(collapsedPaths).sorted()
    }

    public var allExpanded: Bool {
        groups.allSatisfy { !collapsedPaths.contains($0.path) }
            && groups.flatMap(\.children)
                .filter { !$0.children.isEmpty }
                .allSatisfy { !collapsedChildPaths.contains($0.path) }
    }

    public func isCollapsed(_ path: String) -> Bool {
        collapsedPaths.contains(path)
    }

    public func isChildExpanded(_ path: String) -> Bool {
        !collapsedChildPaths.contains(path)
    }

    /// 切换指定二级目录的折叠状态（并同步文件系统监听）
    public func toggleChildExpanded(_ path: String) {
        if collapsedChildPaths.contains(path) {
            collapsedChildPaths.remove(path)
        } else {
            collapsedChildPaths.insert(path)
        }
        syncWatchers()
    }

    /// 刷新全部一级目录的子文件夹（最多扫描两层：二级与三级）并同步文件系统监听
    public func reloadAll() {
        let paths = settings.favoriteDirectoryPaths
        groups = paths.map { path in
            let scan = Self.listSubdirectories(atPath: path, maxDepth: 2, fileManager: fileManager)
            return FavoriteDirectoryGroup(
                path: path,
                displayName: Self.displayName(for: path, among: paths),
                exists: scan.exists,
                children: scan.children
            )
        }
        let validChildPaths = Set(groups.flatMap { $0.children.map(\.path) })
        collapsedChildPaths.formIntersection(validChildPaths)
        syncWatchers()
    }

    // MARK: - 文件系统监听

    private func syncWatchers() {
        let expandedWatchable = groups.flatMap { group in
            group.children
                .filter { !$0.children.isEmpty && !collapsedChildPaths.contains($0.path) }
                .map(\.path)
        }.prefix(128)
        let targetSet = Set(settings.favoriteDirectoryPaths).union(expandedWatchable)
        for (watchedPath, source) in watchers where !targetSet.contains(watchedPath) {
            source.cancel()
            watchers.removeValue(forKey: watchedPath)
        }

        for path in targetSet where watchers[path] == nil {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .revoke],
                queue: DispatchQueue.global(qos: .utility)
            )
            source.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.scheduleReload()
                }
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            watchers[path] = source
        }
    }

    private func scheduleReload() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.reloadAll()
        }
    }

    // MARK: - 纯逻辑函数（可单测）

    /// 标准化路径：展开 `~`，去除多余尾斜杠（根目录 `/` 除外）
    nonisolated public static func normalizePath(_ raw: String, homeDirectory: String = NSHomeDirectory()) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded: String
        if trimmed == "~" {
            expanded = homeDirectory
        } else if trimmed.hasPrefix("~/") {
            expanded = homeDirectory + String(trimmed.dropFirst(1))
        } else {
            expanded = trimmed
        }
        var standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
        while standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    /// 展示用缩写路径：将家目录前缀替换为 `~`
    nonisolated public static func abbreviatePath(_ path: String, homeDirectory: String = NSHomeDirectory()) -> String {
        let cleanHome = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if path == cleanHome { return "~" }
        if path.hasPrefix(cleanHome + "/") {
            return "~" + path.dropFirst(cleanHome.count)
        }
        return path
    }

    /// 生成一级目录短名称：优先末级目录名，若与其他一级目录重名则附带父目录消歧
    nonisolated public static func displayName(for path: String, among allPaths: [String], homeDirectory: String = NSHomeDirectory()) -> String {
        if path == "/" { return "/" }
        let url = URL(fileURLWithPath: path)
        let last = url.lastPathComponent
        let sameLastCount = allPaths.filter { URL(fileURLWithPath: $0).lastPathComponent == last }.count
        if sameLastCount <= 1 {
            return last
        }
        let parent = url.deletingLastPathComponent().lastPathComponent
        let twoLevel = (parent.isEmpty || parent == "/") ? "/\(last)" : "\(parent)/\(last)"
        let sameTwoLevelCount = allPaths.filter { candidate in
            let cURL = URL(fileURLWithPath: candidate)
            let cLast = cURL.lastPathComponent
            let cParent = cURL.deletingLastPathComponent().lastPathComponent
            let cTwo = (cParent.isEmpty || cParent == "/") ? "/\(cLast)" : "\(cParent)/\(cLast)"
            return cTwo == twoLevel
        }.count
        if sameTwoLevelCount <= 1 {
            return twoLevel
        }
        return abbreviatePath(path, homeDirectory: homeDirectory)
    }

    /// 扫描指定目录下的子文件夹（过滤普通文件及 `.` 开头隐藏目录，包含指向目录的符号链接）
    /// - Parameter maxDepth: 扫描深度，`1` 仅扫描直接子目录，`2` 同时扫描到孙目录
    nonisolated public static func listSubdirectories(
        atPath path: String,
        maxDepth: Int = 1,
        fileManager: FileManager = .default
    ) -> (exists: Bool, children: [FavoriteDirectoryChild]) {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return (false, [])
        }
        guard maxDepth > 0 else {
            return (true, [])
        }

        let dirURL = URL(fileURLWithPath: path, isDirectory: true)
        guard let items = try? fileManager.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (true, [])
        }

        var children: [FavoriteDirectoryChild] = []
        for item in items {
            let name = item.lastPathComponent
            if name.hasPrefix(".") { continue }
            var childIsDir: ObjCBool = false
            // fileExists(atPath:isDirectory:) 会穿透符号链接，指向目录的软链也能正确识别
            guard fileManager.fileExists(atPath: item.path, isDirectory: &childIsDir), childIsDir.boolValue else {
                continue
            }
            let childPath = item.standardizedFileURL.path
            let nested = maxDepth > 1
                ? listSubdirectories(atPath: childPath, maxDepth: maxDepth - 1, fileManager: fileManager).children
                : []
            children.append(FavoriteDirectoryChild(name: name, path: childPath, children: nested))
        }

        children.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (true, children)
    }

    /// 拖拽重排纯函数：将 `sourcePath` 移动到 `targetPath` 当前所在的下标
    nonisolated public static func reorder(_ paths: [String], moving sourcePath: String, to targetPath: String) -> [String] {
        guard sourcePath != targetPath,
              let fromIndex = paths.firstIndex(of: sourcePath),
              let toIndex = paths.firstIndex(of: targetPath) else {
            return paths
        }
        var copy = paths
        let item = copy.remove(at: fromIndex)
        copy.insert(item, at: toIndex)
        return copy
    }

    /// 关键字过滤：匹配一级目录名时展示全部分组；匹配二级目录名时保留该二级及其全部三级；匹配三级时精准保留命中的路径
    nonisolated public static func filter(_ groups: [FavoriteDirectoryGroup], query: String) -> [FavoriteDirectoryGroup] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return groups }

        var result: [FavoriteDirectoryGroup] = []
        for group in groups {
            if group.displayName.localizedCaseInsensitiveContains(trimmed)
                || group.path.localizedCaseInsensitiveContains(trimmed) {
                result.append(group)
                continue
            }
            var matchedChildren: [FavoriteDirectoryChild] = []
            for child in group.children {
                if child.name.localizedCaseInsensitiveContains(trimmed) {
                    matchedChildren.append(child)
                    continue
                }
                let matchedGrandchildren = child.children.filter {
                    $0.name.localizedCaseInsensitiveContains(trimmed)
                }
                if !matchedGrandchildren.isEmpty {
                    matchedChildren.append(FavoriteDirectoryChild(
                        name: child.name,
                        path: child.path,
                        children: matchedGrandchildren
                    ))
                }
            }
            if !matchedChildren.isEmpty {
                result.append(FavoriteDirectoryGroup(
                    path: group.path,
                    displayName: group.displayName,
                    exists: group.exists,
                    children: matchedChildren
                ))
            }
        }
        return result
    }

    /// 仅保留自身或后代存在 Git/SVN 变更（待拉取/待推送/未提交）的节点及其祖先路径
    nonisolated public static func filterByVCSChanges(
        _ groups: [FavoriteDirectoryGroup],
        hasChanges: (String) -> Bool
    ) -> [FavoriteDirectoryGroup] {
        var result: [FavoriteDirectoryGroup] = []
        for group in groups {
            var matchedChildren: [FavoriteDirectoryChild] = []
            for child in group.children {
                let matchedGrandchildren = child.children.filter { hasChanges($0.path) }
                if hasChanges(child.path) || !matchedGrandchildren.isEmpty {
                    matchedChildren.append(FavoriteDirectoryChild(
                        name: child.name,
                        path: child.path,
                        children: matchedGrandchildren
                    ))
                }
            }
            if hasChanges(group.path) || !matchedChildren.isEmpty {
                result.append(FavoriteDirectoryGroup(
                    path: group.path,
                    displayName: group.displayName,
                    exists: group.exists,
                    children: matchedChildren
                ))
            }
        }
        return result
    }

    /// 生成可安全注入 shell 的 `cd` 命令（POSIX 单引号转义）
    nonisolated public static func cdCommand(for path: String) -> String {
        let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "cd \(quoted)"
    }
}
