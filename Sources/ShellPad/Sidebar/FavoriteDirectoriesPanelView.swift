import AppKit
import ShellPadCore
import SwiftUI
import UniformTypeIdentifiers

/// 资料库「路径」页签主体视图：三级树形显示常用目录（一级可增删/折叠/拖拽排序，二级可展开显示三级子目录，双击在当前本地终端进入）
struct FavoriteDirectoriesContentView: View {
    @ObservedObject var store: FavoriteDirectoriesStore
    @ObservedObject private var vcsMonitor = DirectoryVCSMonitor.shared
    @Binding var notice: String?

    /// 外部点击 + 触发选择目录的入口回调（通过静态方法共用）
    let onAddDirectories: () -> Void
    /// 双击在当前激活本地终端进入目录
    let onOpenInTerminal: (String) -> Void
    /// 右键在新终端标签页打开目录
    let onOpenInNewTab: (String) -> Void

    private struct VCSActionRequest: Identifiable {
        let id = UUID()
        let path: String
        let name: String
        let status: DirectoryVCSStatus
        let tab: VCSActionTab
    }

    @State private var searchText = ""
    @State private var onlyVCSChanges = false
    @State private var selectedPath: String?
    @State private var draggingGroupPath: String?
    @State private var vcsActionRequest: VCSActionRequest?

    private var filteredGroups: [FavoriteDirectoryGroup] {
        let base = FavoriteDirectoriesStore.filter(store.groups, query: searchText)
        guard onlyVCSChanges else { return base }
        return FavoriteDirectoriesStore.filterByVCSChanges(base) { path in
            vcsMonitor.status(for: path)?.hasChanges == true
        }
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 全部已存在的目录路径（用于开启仅展示变更过滤时补齐扫描）
    private var allDirectoryPaths: [String] {
        var paths: [String] = []
        for group in store.groups where group.exists {
            paths.append(group.path)
            for child in group.children {
                paths.append(child.path)
                paths.append(contentsOf: child.children.map(\.path))
            }
        }
        return paths
    }

    /// 当前在树中实际展开可见的目录路径（仅监控可见项以控制负荷）
    private var visibleDirectoryPaths: [String] {
        var paths: [String] = []
        for group in store.groups where group.exists {
            paths.append(group.path)
            guard !store.isCollapsed(group.path) else { continue }
            for child in group.children {
                paths.append(child.path)
                if store.isChildExpanded(child.path) {
                    paths.append(contentsOf: child.children.map(\.path))
                }
            }
        }
        return paths
    }

    var body: some View {
        VStack(spacing: 0) {
            if !store.groups.isEmpty {
                searchBar
                Divider()
            }
            contentArea
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleFinderFolderDrop(providers: providers)
        }
        .task {
            vcsMonitor.refresh(paths: visibleDirectoryPaths, forceRemote: false)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(DirectoryVCSMonitor.localRefreshInterval))
                guard !Task.isCancelled else { break }
                let windowVisible = AppDelegate.mainWindow.map { $0.isVisible && !$0.isMiniaturized } ?? NSApp.isActive
                if windowVisible {
                    vcsMonitor.refresh(paths: visibleDirectoryPaths, forceRemote: false)
                }
            }
        }
        .onChange(of: store.collapsedChildPaths) { _, _ in
            vcsMonitor.refresh(paths: visibleDirectoryPaths, forceRemote: false, onlyMissing: true)
        }
        .onChange(of: store.collapsedPaths) { _, _ in
            vcsMonitor.refresh(paths: visibleDirectoryPaths, forceRemote: false, onlyMissing: true)
        }
        .onChange(of: store.groups) { _, _ in
            vcsMonitor.refresh(paths: visibleDirectoryPaths, forceRemote: false, onlyMissing: true)
        }
        .sheet(item: $vcsActionRequest) { request in
            VCSActionSheet(
                repoPath: request.path,
                repoName: request.name,
                initialTab: request.tab,
                status: request.status,
                onDidExecuteAction: {
                    vcsMonitor.refreshSingle(path: request.path, forceRemote: true)
                },
                onDismiss: {
                    vcsActionRequest = nil
                }
            )
        }
    }

    /// 弹出系统文件夹选择框（支持多选）并添加到指定 store
    @MainActor
    static func presentDirectoryPicker(for store: FavoriteDirectoriesStore, onNotice: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "选择要添加到常用路径的文件夹"
        panel.prompt = "添加"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let added = store.addDirectories(panel.urls.map(\.path))
        if added > 0 {
            onNotice("已添加 \(added) 个目录")
        } else {
            onNotice("所选目录已存在")
        }
    }

    // MARK: - 搜索栏（与命令/笔记页签视觉对齐）

    private var searchBar: some View {
        HStack(spacing: 6) {
            PadIconButton(
                icon: store.allExpanded ? "chevron.up.2" : "chevron.down.2",
                label: store.allExpanded ? "全部折叠" : "全部展开",
                size: 22,
                iconSize: 9.5
            ) {
                withAnimation(PadStyle.springSnappy) {
                    store.setAllCollapsed(store.allExpanded)
                }
            }

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 10.5))
                TextField("筛选项目目录…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(PadStyle.border.opacity(0.45), lineWidth: 0.75)
            )

            PadIconButton(
                icon: onlyVCSChanges ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                label: onlyVCSChanges ? "显示全部目录（当前仅展示有拉取/未提交/推送的节点）" : "仅展示有拉取、未提交或推送的节点",
                size: 22,
                iconSize: 10,
                isActive: onlyVCSChanges
            ) {
                withAnimation(PadStyle.springSnappy) {
                    onlyVCSChanges.toggle()
                }
                if onlyVCSChanges {
                    vcsMonitor.refresh(paths: allDirectoryPaths, forceRemote: false, onlyMissing: true)
                }
            }

            if vcsMonitor.isRefreshing {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 22, height: 22)
                    .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(PadStyle.border.opacity(0.45), lineWidth: 0.75)
                    )
                    .help("正在刷新目录与 Git/SVN 状态…")
            } else {
                PadIconButton(icon: "arrow.clockwise", label: "刷新目录列表与 Git/SVN 状态", size: 22, iconSize: 9.5) {
                    store.reloadAll()
                    vcsMonitor.refresh(paths: onlyVCSChanges ? allDirectoryPaths : visibleDirectoryPaths, forceRemote: true)
                    showNotice("正在刷新目录与 Git/SVN 状态…")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - 树形列表

    @ViewBuilder
    private var contentArea: some View {
        if store.groups.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 28))
                    .foregroundStyle(PadStyle.secondary.opacity(0.55))
                Text("暂无常用路径")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(PadStyle.primary)
                Text("添加项目根目录后，自动列出其子文件夹\n双击即可在当前本地终端进入")
                    .font(.system(size: 11))
                    .foregroundStyle(PadStyle.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                Button {
                    onAddDirectories()
                } label: {
                    Label("添加目录…", systemImage: "plus")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredGroups.isEmpty {
            VStack(spacing: 8) {
                if onlyVCSChanges && !isSearching {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 22))
                        .foregroundStyle(PadStyle.secondary.opacity(0.5))
                    Text("暂无待拉取、未提交或推送的目录")
                        .font(.system(size: 11.5))
                        .foregroundStyle(PadStyle.secondary)
                    Button("显示全部目录") {
                        withAnimation(PadStyle.springSnappy) {
                            onlyVCSChanges = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 22))
                        .foregroundStyle(PadStyle.secondary.opacity(0.5))
                    Text("没有匹配的目录")
                        .font(.system(size: 11.5))
                        .foregroundStyle(PadStyle.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(filteredGroups) { group in
                        let expanded = isSearching || onlyVCSChanges || !store.isCollapsed(group.path)
                        VStack(alignment: .leading, spacing: 2) {
                            FavoriteDirectoryGroupRow(
                                group: group,
                                isExpanded: expanded,
                                isSelected: selectedPath == group.path,
                                isDragging: draggingGroupPath == group.path,
                                vcsStatus: vcsMonitor.status(for: group.path),
                                onToggleExpand: {
                                    withAnimation(PadStyle.springSnappy) {
                                        store.toggleCollapsed(group.path)
                                    }
                                },
                                onSelect: {
                                    selectedPath = group.path
                                },
                                onOpenInTerminal: {
                                    enterDirectory(group.path, label: group.displayName)
                                },
                                onOpenInNewTab: {
                                    onOpenInNewTab(group.path)
                                },
                                onRevealInFinder: {
                                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: group.path)
                                },
                                onCopyPath: {
                                    copyPath(group.path)
                                },
                                onRefreshVCS: {
                                    vcsMonitor.refreshSingle(path: group.path, forceRemote: true)
                                    showNotice("正在刷新 \(group.displayName) 状态…")
                                },
                                onSelectVCSBadge: { tab in
                                    if let status = vcsMonitor.status(for: group.path) {
                                        vcsActionRequest = VCSActionRequest(
                                            path: group.path,
                                            name: group.displayName,
                                            status: status,
                                            tab: tab
                                        )
                                    }
                                },
                                onRemove: {
                                    store.removeDirectory(group.path)
                                }
                            )
                            .onDrag {
                                draggingGroupPath = group.path
                                return NSItemProvider(object: group.path as NSString)
                            }
                            .onDrop(
                                of: [.plainText],
                                delegate: FavoriteDirectoryReorderDropDelegate(
                                    targetPath: group.path,
                                    draggingPath: $draggingGroupPath,
                                    onMove: { source, target in
                                        withAnimation(PadStyle.springSnappy) {
                                            store.moveDirectory(from: source, to: target)
                                        }
                                    }
                                )
                            )

                            if expanded {
                                if !group.exists {
                                    Text("目录不存在或已移动")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(PadStyle.error)
                                        .padding(.leading, 28)
                                        .padding(.vertical, 3)
                                } else if group.children.isEmpty {
                                    Text("无子文件夹")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(PadStyle.tertiary)
                                        .padding(.leading, 28)
                                        .padding(.vertical, 3)
                                } else {
                                    ForEach(group.children) { child in
                                        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                                        let childHasMatchedGrandchild = !trimmedQuery.isEmpty && child.children.contains {
                                            $0.name.localizedCaseInsensitiveContains(trimmedQuery)
                                        }
                                        let childExpanded = !child.children.isEmpty && (store.isChildExpanded(child.path) || childHasMatchedGrandchild || onlyVCSChanges)

                                        FavoriteDirectoryChildRow(
                                            child: child,
                                            depth: 2,
                                            hasChildren: !child.children.isEmpty,
                                            isExpanded: childExpanded,
                                            childCount: child.children.count,
                                            isSelected: selectedPath == child.path,
                                            vcsStatus: vcsMonitor.status(for: child.path),
                                            onToggleExpand: child.children.isEmpty ? nil : {
                                                withAnimation(PadStyle.springSnappy) {
                                                    store.toggleChildExpanded(child.path)
                                                }
                                            },
                                            onSelect: {
                                                selectedPath = child.path
                                            },
                                            onDoubleClick: {
                                                enterDirectory(child.path, label: child.name)
                                            },
                                            onOpenInNewTab: {
                                                onOpenInNewTab(child.path)
                                            },
                                            onRevealInFinder: {
                                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: child.path)
                                            },
                                            onCopyPath: {
                                                copyPath(child.path)
                                            },
                                            onRefreshVCS: {
                                                vcsMonitor.refreshSingle(path: child.path, forceRemote: true)
                                                showNotice("正在刷新 \(child.name) 状态…")
                                            },
                                            onSelectVCSBadge: { tab in
                                                if let status = vcsMonitor.status(for: child.path) {
                                                    vcsActionRequest = VCSActionRequest(
                                                        path: child.path,
                                                        name: child.name,
                                                        status: status,
                                                        tab: tab
                                                    )
                                                }
                                            }
                                        )

                                        if childExpanded {
                                            ForEach(child.children) { grandchild in
                                                FavoriteDirectoryChildRow(
                                                    child: grandchild,
                                                    depth: 3,
                                                    hasChildren: false,
                                                    isExpanded: false,
                                                    childCount: 0,
                                                    isSelected: selectedPath == grandchild.path,
                                                    vcsStatus: vcsMonitor.status(for: grandchild.path),
                                                    onToggleExpand: nil,
                                                    onSelect: {
                                                        selectedPath = grandchild.path
                                                    },
                                                    onDoubleClick: {
                                                        enterDirectory(grandchild.path, label: grandchild.name)
                                                    },
                                                    onOpenInNewTab: {
                                                        onOpenInNewTab(grandchild.path)
                                                    },
                                                    onRevealInFinder: {
                                                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: grandchild.path)
                                                    },
                                                    onCopyPath: {
                                                        copyPath(grandchild.path)
                                                    },
                                                    onRefreshVCS: {
                                                        vcsMonitor.refreshSingle(path: grandchild.path, forceRemote: true)
                                                        showNotice("正在刷新 \(grandchild.name) 状态…")
                                                    },
                                                    onSelectVCSBadge: { tab in
                                                        if let status = vcsMonitor.status(for: grandchild.path) {
                                                            vcsActionRequest = VCSActionRequest(
                                                                path: grandchild.path,
                                                                name: grandchild.name,
                                                                status: status,
                                                                tab: tab
                                                            )
                                                        }
                                                    }
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
        }
    }

    // MARK: - 动作

    private func handleFinderFolderDrop(providers: [NSItemProvider]) -> Bool {
        guard draggingGroupPath == nil else { return false }
        var handled = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            handled = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                guard let path = url?.path else { return }
                Task { @MainActor in
                    let added = store.addDirectories([path])
                    if added > 0 {
                        showNotice("已添加 \(URL(fileURLWithPath: path).lastPathComponent)")
                    }
                }
            }
        }
        return handled
    }

    private func enterDirectory(_ path: String, label: String) {
        selectedPath = path
        onOpenInTerminal(path)
        showNotice("已进入 \(label)")
    }

    private func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        showNotice("已复制路径")
    }

    private func showNotice(_ text: String) {
        notice = text
        let expected = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if notice == expected {
                notice = nil
            }
        }
    }
}

// MARK: - Git/SVN 状态紧凑徽章

private struct DirectoryVCSBadgesView: View {
    let status: DirectoryVCSStatus?
    let onSelectBadge: (VCSActionTab) -> Void

    var body: some View {
        if let status, status.hasChanges {
            HStack(spacing: 3) {
                if status.pullCount > 0 {
                    badge("↓\(status.pullCount)", color: PadStyle.accent, help: "点击查看待拉取详情并执行拉取") {
                        onSelectBadge(.pull)
                    }
                }
                if status.pushCount > 0 {
                    badge("↑\(status.pushCount)", color: PadStyle.success, help: "点击查看待推送提交并执行推送") {
                        onSelectBadge(.push)
                    }
                }
                if status.dirtyCount > 0 {
                    badge("●\(status.dirtyCount)", color: Color(nsColor: .systemOrange), help: "点击查看未提交改动并执行提交") {
                        onSelectBadge(.commit)
                    }
                }
            }
            .fixedSize()
        }
    }

    private func badge(_ text: String, color: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
                .padding(.horizontal, 3.5)
                .padding(.vertical, 1)
                .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - 一级目录行

private struct FavoriteDirectoryGroupRow: View {
    let group: FavoriteDirectoryGroup
    let isExpanded: Bool
    let isSelected: Bool
    let isDragging: Bool
    let vcsStatus: DirectoryVCSStatus?
    let onToggleExpand: () -> Void
    let onSelect: () -> Void
    let onOpenInTerminal: () -> Void
    let onOpenInNewTab: () -> Void
    let onRevealInFinder: () -> Void
    let onCopyPath: () -> Void
    let onRefreshVCS: () -> Void
    let onSelectVCSBadge: (VCSActionTab) -> Void
    let onRemove: () -> Void

    @State private var hovered = false

    private var abbreviatedPath: String {
        FavoriteDirectoriesStore.abbreviatePath(group.path)
    }

    private var helpText: String {
        if let vcsStatus {
            return "\(abbreviatedPath)\n\(vcsStatus.summaryText)\n（单击展开/折叠 · 双击进入目录 · 拖拽调整顺序）"
        }
        return "\(abbreviatedPath)\n（单击展开/折叠 · 双击进入目录 · 拖拽调整顺序）"
    }

    var body: some View {
        HStack(spacing: 5) {
            Button {
                onToggleExpand()
            } label: {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(PadStyle.secondary)
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Image(systemName: group.exists ? (isExpanded ? "folder.fill" : "folder") : "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(group.exists ? PadStyle.accent : PadStyle.error)

            Text(group.displayName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(group.exists ? PadStyle.primary : PadStyle.error)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            DirectoryVCSBadgesView(status: vcsStatus, onSelectBadge: onSelectVCSBadge)

            if hovered {
                Button {
                    onRemove()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 9.5))
                        .foregroundStyle(PadStyle.secondary)
                        .frame(width: 18, height: 18)
                        .background(PadStyle.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("移出常用路径（不删除磁盘文件）")
            } else if group.exists {
                Text("\(group.children.count)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(PadStyle.tertiary)
                    .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(
                    isSelected
                        ? PadStyle.selection.opacity(0.14)
                        : (hovered ? PadStyle.primary.opacity(0.06) : Color.clear)
                )
        )
        .opacity(isDragging ? 0.45 : 1.0)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if group.exists {
                onOpenInTerminal()
            }
        }
        .onTapGesture(count: 1) {
            onSelect()
            onToggleExpand()
        }
        .onHover { hovered = $0 }
        .help(helpText)
        .contextMenu {
            if group.exists {
                Button("在当前终端进入") { onOpenInTerminal() }
                Button("在新终端标签页打开") { onOpenInNewTab() }
                Button("在 Finder 中显示") { onRevealInFinder() }
                if vcsStatus != nil {
                    Button("刷新 Git/SVN 状态") { onRefreshVCS() }
                }
            }
            Button("复制路径") { onCopyPath() }
            Divider()
            Button("移出常用路径", role: .destructive) { onRemove() }
        }
    }
}

// MARK: - 二级 / 三级子目录行

private struct FavoriteDirectoryChildRow: View {
    let child: FavoriteDirectoryChild
    let depth: Int
    let hasChildren: Bool
    let isExpanded: Bool
    let childCount: Int
    let isSelected: Bool
    let vcsStatus: DirectoryVCSStatus?
    let onToggleExpand: (() -> Void)?
    let onSelect: () -> Void
    let onDoubleClick: () -> Void
    let onOpenInNewTab: () -> Void
    let onRevealInFinder: () -> Void
    let onCopyPath: () -> Void
    let onRefreshVCS: () -> Void
    let onSelectVCSBadge: (VCSActionTab) -> Void

    @State private var hovered = false

    private var abbreviatedPath: String {
        FavoriteDirectoriesStore.abbreviatePath(child.path)
    }

    private var helpText: String {
        let hint = hasChildren ? "（单击展开/折叠 · 双击在当前终端进入目录）" : "（双击在当前终端进入目录）"
        if let vcsStatus {
            return "\(abbreviatedPath)\n\(vcsStatus.summaryText)\n\(hint)"
        }
        return "\(abbreviatedPath)\n\(hint)"
    }

    var body: some View {
        HStack(spacing: depth == 3 ? 5 : 4) {
            Rectangle()
                .fill(PadStyle.border.opacity(0.55))
                .frame(width: 1, height: depth == 3 ? 13 : 14)
                .padding(.leading, depth == 3 ? 25 : 11)

            if depth == 2 {
                if hasChildren {
                    Button {
                        onToggleExpand?()
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(PadStyle.secondary)
                            .frame(width: 12, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer()
                        .frame(width: 12)
                }
            }

            Image(systemName: (hasChildren && isExpanded) ? "folder.fill" : "folder")
                .font(.system(size: depth == 3 ? 10 : 10.5))
                .foregroundStyle(isSelected ? PadStyle.accent : PadStyle.secondary)

            Text(child.name)
                .font(.system(size: depth == 3 ? 11 : 11.5))
                .foregroundStyle(PadStyle.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            DirectoryVCSBadgesView(status: vcsStatus, onSelectBadge: onSelectVCSBadge)

            if hasChildren {
                Text("\(childCount)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(PadStyle.tertiary)
                    .padding(.horizontal, 4)
            }
        }
        .padding(.trailing, 8)
        .padding(.vertical, depth == 3 ? 3 : 3.5)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(
                    isSelected
                        ? PadStyle.selection.opacity(0.16)
                        : (hovered ? PadStyle.primary.opacity(0.05) : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onDoubleClick()
        }
        .onTapGesture(count: 1) {
            onSelect()
            if hasChildren {
                onToggleExpand?()
            }
        }
        .onHover { hovered = $0 }
        .help(helpText)
        .contextMenu {
            Button("在当前终端进入") { onDoubleClick() }
            Button("在新终端标签页打开") { onOpenInNewTab() }
            Button("在 Finder 中显示") { onRevealInFinder() }
            if vcsStatus != nil {
                Button("刷新 Git/SVN 状态") { onRefreshVCS() }
            }
            Button("复制路径") { onCopyPath() }
        }
    }
}

// MARK: - 一级目录拖拽重排委托

private struct FavoriteDirectoryReorderDropDelegate: DropDelegate {
    let targetPath: String
    @Binding var draggingPath: String?
    let onMove: (String, String) -> Void

    func dropEntered(info: DropInfo) {
        guard let source = draggingPath, source != targetPath else { return }
        onMove(source, targetPath)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingPath = nil
        return true
    }

    func dropExited(info: DropInfo) {}
}
