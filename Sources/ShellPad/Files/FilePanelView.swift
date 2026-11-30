import AppKit
import ShellPadCore
import SwiftUI

/// 本地文件面板：目录浏览 / 增删改 / 拖拽（移植自 ApexTerm SFTP 面板，后端换 FileManager）
struct FilePanelView: View {
    private let backend = LocalFileBackend.shared
    /// 路径变化回调（供宿主在切换停靠位置时保持当前浏览目录）
    private let onPathChanged: ((String) -> Void)?
    /// 将路径发往当前激活终端执行 cd
    let onOpenInTerminal: (String) -> Void

    @ObservedObject private var settings = ShellPadSettings.shared

    @State private var path: String
    @State private var entries: [FileEntry] = []
    @State private var selectedPaths: Set<String> = []
    @State private var searchText = ""
    @State private var showHidden = false
    @State private var isLoading = false
    @State private var notice: String?
    @State private var errorText: String?
    @State private var editorTarget: FileEntry?
    @State private var renameTarget: FileEntry?
    @State private var newFolderVisible = false
    @State private var newFolderName = "新建文件夹"
    @State private var pendingDelete: [FileEntry] = []
    @State private var deleteDialogVisible = false
    @State private var panelWidth: CGFloat = 640

    private enum LayoutMode {
        case compact   // < 430pt（左右停靠窄面板）
        case medium    // 430..<600pt
        case wide      // >= 600pt（上下停靠宽面板）
    }

    private var layoutMode: LayoutMode {
        if panelWidth < 430 { return .compact }
        if panelWidth < 600 { return .medium }
        return .wide
    }

    init(
        initialPath: String? = nil,
        onPathChanged: ((String) -> Void)? = nil,
        onOpenInTerminal: @escaping (String) -> Void
    ) {
        self.onPathChanged = onPathChanged
        self.onOpenInTerminal = onOpenInTerminal
        let candidate = initialPath ?? ShellPadSettings.shared.filePanelLastPath
        _path = State(initialValue: Self.resolveInitialPath(candidate))
    }

    /// 解析文件面板初始路径：目标存在且为目录时直接使用，否则回退至家目录
    static func resolveInitialPath(_ preferred: String?, fallback: String = NSHomeDirectory()) -> String {
        if let preferred, !preferred.isEmpty {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: preferred, isDirectory: &isDir), isDir.boolValue {
                return preferred
            }
        }
        return fallback
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            tableHeader
            Divider()
            fileList
            Divider()
            footer
        }
        .background(PadStyle.surface)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { panelWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, newWidth in
                        panelWidth = newWidth
                    }
            }
        )
        .clipped()
        .onAppear { reload() }
        .sheet(item: $editorTarget) { target in
            QuickEditorSheet(entry: target)
        }
        .sheet(item: $renameTarget) { target in
            renameSheet(target)
        }
        .sheet(isPresented: $newFolderVisible) {
            newFolderSheet
        }
        .confirmationDialog(
            pendingDelete.count == 1 ? "删除「\(pendingDelete.first?.name ?? "")」？" : "删除 \(pendingDelete.count) 个项目？",
            isPresented: $deleteDialogVisible,
            titleVisibility: .visible
        ) {
            Button("移入废纸篓", role: .destructive) { performDelete() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("可在废纸篓中找回。")
        }
        .alert("操作失败", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    // MARK: - 工具栏

    @ViewBuilder
    private var toolbar: some View {
        if layoutMode == .compact {
            VStack(spacing: 6) {
                HStack(spacing: 5) {
                    PadIconButton(icon: "chevron.up", label: "上一级", size: 24, iconSize: 10) {
                        navigateUp()
                    }
                    PadIconButton(icon: "arrow.clockwise", label: "刷新", size: 24, iconSize: 10) {
                        reload()
                    }
                    pathField
                    PadIconButton(icon: "terminal", label: "在当前终端页签中打开此路径", size: 24, iconSize: 11) {
                        openInTerminal()
                    }
                    bookmarksMenu
                }
                HStack(spacing: 5) {
                    searchField
                        .frame(maxWidth: .infinity)
                    PadIconButton(icon: showHidden ? "eye" : "eye.slash", label: "显示/隐藏隐藏文件", size: 24, iconSize: 10) {
                        showHidden.toggle()
                        reload()
                    }
                    PadIconButton(icon: "folder.badge.plus", label: "新建文件夹", size: 24, iconSize: 10) {
                        newFolderName = "新建文件夹"
                        newFolderVisible = true
                    }
                    dockPositionMenu
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        } else {
            HStack(spacing: 6) {
                PadIconButton(icon: "chevron.up", label: "上一级", size: 24, iconSize: 10) {
                    navigateUp()
                }
                PadIconButton(icon: "arrow.clockwise", label: "刷新", size: 24, iconSize: 10) {
                    reload()
                }

                pathField

                PadIconButton(icon: "terminal", label: "在当前终端页签中打开此路径", size: 24, iconSize: 11) {
                    openInTerminal()
                }

                bookmarksMenu

                searchField
                    .frame(width: layoutMode == .wide ? 130 : 100)

                PadIconButton(icon: showHidden ? "eye" : "eye.slash", label: "显示/隐藏隐藏文件", size: 24, iconSize: 10) {
                    showHidden.toggle()
                    reload()
                }
                PadIconButton(icon: "folder.badge.plus", label: "新建文件夹", size: 24, iconSize: 10) {
                    newFolderName = "新建文件夹"
                    newFolderVisible = true
                }
                dockPositionMenu
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    private var dockPositionIcon: String {
        switch settings.filePanelPosition {
        case "top": return "rectangle.tophalf.inset.filled"
        case "left": return "rectangle.leadinghalf.inset.filled"
        case "right": return "rectangle.trailinghalf.inset.filled"
        default: return "rectangle.bottomhalf.inset.filled"
        }
    }

    private var dockPositionMenu: some View {
        Menu {
            Text("停靠位置")
            ForEach([
                ("bottom", "下方", "rectangle.bottomhalf.inset.filled"),
                ("top", "上方", "rectangle.tophalf.inset.filled"),
                ("left", "左侧", "rectangle.leadinghalf.inset.filled"),
                ("right", "右侧", "rectangle.trailinghalf.inset.filled"),
            ], id: \.0) { key, title, icon in
                Button {
                    settings.filePanelPosition = key
                } label: {
                    if settings.filePanelPosition == key {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Label(title, systemImage: icon)
                    }
                }
            }
        } label: {
            Image(systemName: dockPositionIcon)
                .font(.system(size: 10.5))
                .foregroundStyle(PadStyle.secondary)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(PadStyle.subtleSurface))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(PadStyle.border.opacity(0.5)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换文件面板停靠位置")
    }

    private var pathField: some View {
        HStack(spacing: 5) {
            Image(systemName: "folder")
                .font(.system(size: 10))
                .foregroundStyle(PadStyle.secondary)
            TextField("路径（回车跳转）", text: $path)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5, design: .monospaced))
                .onSubmit { reload() }
        }
        .frame(minWidth: 60, maxWidth: .infinity)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).stroke(PadStyle.border.opacity(0.6))
        }
    }

    private var searchField: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10))
                .foregroundStyle(PadStyle.secondary)
            TextField("搜索", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 11))
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(PadStyle.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).stroke(PadStyle.border.opacity(0.6))
        }
    }

    private var bookmarksMenu: some View {
        Menu {
            if settings.filePanelBookmarks.isEmpty {
                Text("暂无书签")
            }
            ForEach(settings.filePanelBookmarks, id: \.self) { bookmark in
                Button(bookmarkName(for: bookmark)) {
                    path = bookmark
                    reload()
                }
            }
            Divider()
            Button("收藏当前目录") {
                if !settings.filePanelBookmarks.contains(path) {
                    settings.filePanelBookmarks.append(path)
                    notice = "已收藏 \(path)"
                }
            }
            if !settings.filePanelBookmarks.isEmpty {
                Button("清除全部书签", role: .destructive) {
                    settings.filePanelBookmarks.removeAll()
                }
            }
        } label: {
            Image(systemName: "bookmark")
                .font(.system(size: 11))
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(PadStyle.subtleSurface))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(PadStyle.border.opacity(0.5)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("路径书签")
    }

    // MARK: - 列表

    private var tableHeader: some View {
        HStack(spacing: 8) {
            Text("名称").frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
            if layoutMode != .compact {
                Text("大小").frame(width: 72, alignment: .trailing)
            }
            if layoutMode == .wide {
                Text("权限").frame(width: 92, alignment: .leading)
                Text("修改时间").frame(width: 136, alignment: .leading)
            }
            Text(layoutMode == .compact ? "大小 / 操作" : "操作")
                .frame(width: layoutMode == .compact ? 64 : 52, alignment: .trailing)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundColor(PadStyle.secondary)
        .padding(.horizontal, layoutMode == .compact ? 10 : 12)
        .padding(.vertical, 5)
        .background(PadStyle.subtleSurface.opacity(0.6))
    }

    private var filteredEntries: [FileEntry] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return entries }
        return entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var fileList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if filteredEntries.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "folder")
                            .font(.system(size: 24))
                            .foregroundStyle(PadStyle.secondary.opacity(0.5))
                        Text(isLoading ? "正在读取目录..." : "空目录或无匹配项")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 28)
                }
                ForEach(filteredEntries) { entry in
                    FileEntryRow(
                        entry: entry,
                        isSelected: selectedPaths.contains(entry.path),
                        compact: layoutMode == .compact,
                        showMetadataColumns: layoutMode == .wide
                    ) {
                        handlePrimaryAction(entry)
                    } onSelect: {
                        toggleSelection(entry)
                    } onRename: {
                        renameTarget = entry
                    } onDelete: {
                        pendingDelete = [entry]
                        deleteDialogVisible = true
                    } onRevealInFinder: {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: entry.path)
                    } onCopyPath: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.path, forType: .string)
                        notice = "已复制路径"
                    } onQuickLook: {
                        editorTarget = entry
                    } onDropInto: { urls in
                        copyURLs(urls, into: entry)
                    }
                    Divider()
                }
            }
            .padding(.horizontal, 0)
        }
        .dropDestination(for: URL.self) { urls, _ in
            copyURLs(urls, into: nil)
            return true
        }
    }

    private var footer: some View {
        HStack {
            Text("\(filteredEntries.count) 个项目 · \(path)")
                .font(.system(size: 10.5))
                .foregroundColor(PadStyle.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let notice {
                Text(notice)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(PadStyle.accent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(PadStyle.subtleSurface.opacity(0.5))
    }

    // MARK: - 弹窗

    private func renameSheet(_ target: FileEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("重命名").font(.headline)
            TextField("新名称", text: Binding(
                get: { renameTarget?.name ?? "" },
                set: { if let t = renameTarget { renameTarget = FileEntry(name: $0, path: t.path, isDirectory: t.isDirectory, isSymlink: t.isSymlink, size: t.size, permissions: t.permissions, modificationDate: t.modificationDate) } }
            ))
            .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { renameTarget = nil }
                Button("重命名") { performRename() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private var newFolderSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新建文件夹").font(.headline)
            TextField("名称", text: $newFolderName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { newFolderVisible = false }
                Button("创建") { performCreateFolder() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    // MARK: - 动作

    private func reload() {
        isLoading = true
        settings.filePanelLastPath = path
        onPathChanged?(path)
        do {
            entries = try backend.listDirectory(atPath: path, includeHidden: showHidden)
            selectedPaths.removeAll()
        } catch {
            errorText = error.localizedDescription
            entries = []
        }
        isLoading = false
    }

    private func navigateUp() {
        let url = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
        path = url.path
        reload()
    }

    private func bookmarkName(for path: String) -> String {
        URL(fileURLWithPath: path).pathComponents.last ?? path
    }

    /// 让当前激活的终端页签 cd 到面板当前路径
    private func openInTerminal() {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            errorText = "路径不存在或不是目录：\(path)"
            return
        }
        onOpenInTerminal(path)
        notice = "已在终端打开 \(URL(fileURLWithPath: path).lastPathComponent)"
    }

    private func handlePrimaryAction(_ entry: FileEntry) {
        if entry.isDirectory {
            path = entry.path
            reload()
        } else if entry.isModifiableItem {
            editorTarget = entry
        }
    }

    private func toggleSelection(_ entry: FileEntry) {
        if selectedPaths.contains(entry.path) {
            selectedPaths.remove(entry.path)
        } else {
            selectedPaths.insert(entry.path)
        }
    }

    private func performRename() {
        guard let target = renameTarget else { return }
        do {
            try backend.renameItem(atPath: target.path, toName: target.name)
            renameTarget = nil
            reload()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func performCreateFolder() {
        do {
            _ = try backend.createDirectory(in: path, name: newFolderName)
            newFolderVisible = false
            reload()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func performDelete() {
        let targets = pendingDelete.filter(\.isModifiableItem)
        do {
            try backend.trashItems(atPaths: targets.map(\.path))
            notice = "已移入废纸篓（\(targets.count) 项）"
            reload()
        } catch {
            errorText = error.localizedDescription
        }
        pendingDelete = []
    }

    private func copyURLs(_ urls: [URL], into entry: FileEntry?) {
        let targetDir = (entry?.isDirectory == true) ? entry!.path : path
        guard !urls.isEmpty else { return }
        do {
            try backend.copyItems(atPaths: urls.map(\.path), toDirectory: targetDir)
            notice = "已复制 \(urls.count) 项到 \(URL(fileURLWithPath: targetDir).lastPathComponent)"
            reload()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 行视图

private struct FileEntryRow: View {
    let entry: FileEntry
    let isSelected: Bool
    let compact: Bool
    let showMetadataColumns: Bool
    let onOpen: () -> Void
    let onSelect: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    let onRevealInFinder: () -> Void
    let onCopyPath: () -> Void
    let onQuickLook: () -> Void
    let onDropInto: ([URL]) -> Void

    @State private var hovered = false
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.isDirectory ? "folder.fill" : iconName)
                .font(.system(size: 12))
                .foregroundStyle(entry.isDirectory ? PadStyle.accent : iconColor)
                .frame(width: 18)

            Text(entry.name)
                .font(.system(size: 11.5, weight: entry.isDirectory ? .semibold : .regular))
                .foregroundColor(entry.isParentNavigationEntry ? PadStyle.secondary : PadStyle.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 60, maxWidth: .infinity, alignment: .leading)

            if !compact {
                Text(entry.formattedSize)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(PadStyle.secondary)
                    .frame(width: 72, alignment: .trailing)
            }

            if showMetadataColumns {
                Text(entry.permissionString)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(PadStyle.secondary)
                    .frame(width: 92, alignment: .leading)

                Text(entry.modificationDate.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(PadStyle.secondary)
                    .lineLimit(1)
                    .frame(width: 136, alignment: .leading)
            }

            if compact {
                ZStack(alignment: .trailing) {
                    if hovered && !entry.isParentNavigationEntry {
                        HStack(spacing: 4) {
                            PadIconButton(icon: "pencil", label: "快速编辑", size: 20, iconSize: 9) { onQuickLook() }
                            PadIconButton(icon: "folder", label: "在 Finder 中显示", size: 20, iconSize: 9) { onRevealInFinder() }
                        }
                    } else {
                        Text(entry.formattedSize)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(PadStyle.secondary)
                    }
                }
                .frame(width: 64, alignment: .trailing)
            } else {
                HStack(spacing: 4) {
                    if hovered && !entry.isParentNavigationEntry {
                        PadIconButton(icon: "pencil", label: "快速编辑", size: 20, iconSize: 9) { onQuickLook() }
                        PadIconButton(icon: "folder", label: "在 Finder 中显示", size: 20, iconSize: 9) { onRevealInFinder() }
                    }
                }
                .frame(width: 52, alignment: .trailing)
            }
        }
        .padding(.horizontal, compact ? 10 : 12)
        .padding(.vertical, 4)
        .background(
            dropTargeted
                ? PadStyle.accent.opacity(0.12)
                : (isSelected ? PadStyle.selection.opacity(0.15) : (hovered ? PadStyle.primary.opacity(0.04) : Color.clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onOpen() }
        .onTapGesture { onSelect() }
        .onHover { hovered = $0 }
        .modifier(ConditionalDraggable(isEnabled: !entry.isParentNavigationEntry, url: entry.url))
        .dropDestination(for: URL.self) { urls, _ in
            guard entry.isDirectory, !entry.isParentNavigationEntry else { return false }
            onDropInto(urls)
            return true
        } isTargeted: { dropTargeted = $0 }
        .contextMenu {
            if entry.isParentNavigationEntry {
                Button("打开上一级") { onOpen() }
            } else {
                Button(entry.isDirectory ? "打开" : "快速编辑…") { onOpen() }
                Button("在 Finder 中显示") { onRevealInFinder() }
                Button("复制路径") { onCopyPath() }
                Divider()
                Button("重命名…") { onRename() }
                Button("删除…", role: .destructive) { onDelete() }
            }
        }
    }

    private var iconName: String {
        switch entry.pathExtension.lowercased() {
        case "md", "markdown": return "doc.richtext"
        case "sh", "zsh", "bash": return "terminal"
        case "json", "yaml", "yml", "toml", "xml": return "curlybraces"
        case "png", "jpg", "jpeg", "gif", "webp", "svg": return "photo"
        case "zip", "tar", "gz", "dmg": return "doc.zipper"
        default: return "doc"
        }
    }

    private var iconColor: Color {
        switch entry.pathExtension.lowercased() {
        case "md", "markdown": return .orange
        case "sh", "zsh", "bash": return .green
        case "json", "yaml", "yml", "toml", "xml": return .purple
        default: return PadStyle.secondary
        }
    }
}

/// 仅对可拖拽条目（非 `..`）启用拖出
private struct ConditionalDraggable: ViewModifier {
    let isEnabled: Bool
    let url: URL

    func body(content: Content) -> some View {
        if isEnabled {
            content.draggable(url)
        } else {
            content
        }
    }
}

private extension FileEntry {
    var pathExtension: String {
        URL(fileURLWithPath: name).pathExtension
    }
}
