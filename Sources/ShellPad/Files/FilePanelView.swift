import AppKit
import ShellPadCore
import SwiftUI

/// 本地文件面板：目录浏览 / 增删改 / 拖拽（移植自 ApexTerm SFTP 面板，后端换 FileManager）
struct FilePanelView: View {
    private let backend = LocalFileBackend.shared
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

    init(onOpenInTerminal: @escaping (String) -> Void) {
        self.onOpenInTerminal = onOpenInTerminal
        // 记住上次浏览路径，回退家目录
        let last = ShellPadSettings.shared.filePanelLastPath
        let home = NSHomeDirectory()
        _path = State(initialValue: FileManager.default.fileExists(atPath: last) ? last : home)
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

    private var toolbar: some View {
        HStack(spacing: 6) {
            PadIconButton(icon: "chevron.up", label: "上一级", size: 24, iconSize: 10) {
                navigateUp()
            }
            PadIconButton(icon: "arrow.clockwise", label: "刷新", size: 24, iconSize: 10) {
                reload()
            }

            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 10))
                    .foregroundStyle(PadStyle.secondary)
                TextField("路径（回车跳转，⌘L 聚焦）", text: $path)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, design: .monospaced))
                    .onSubmit { reload() }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).stroke(PadStyle.border.opacity(0.6))
            }

            PadIconButton(icon: "terminal", label: "在当前终端页签中打开此路径", size: 24, iconSize: 11) {
                openInTerminal()
            }

            bookmarksMenu

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10))
                    .foregroundStyle(PadStyle.secondary)
                TextField("搜索", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .frame(width: 110)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).stroke(PadStyle.border.opacity(0.6))
            }

            PadIconButton(icon: showHidden ? "eye" : "eye.slash", label: "显示/隐藏隐藏文件", size: 24, iconSize: 10) {
                showHidden.toggle()
                reload()
            }
            PadIconButton(icon: "folder.badge.plus", label: "新建文件夹", size: 24, iconSize: 10) {
                newFolderName = "新建文件夹"
                newFolderVisible = true
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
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
            Text("名称").frame(maxWidth: .infinity, alignment: .leading)
            Text("大小").frame(width: 80, alignment: .trailing)
            Text("权限").frame(width: 100, alignment: .leading)
            Text("修改时间").frame(width: 140, alignment: .leading)
            Text("操作").frame(width: 120, alignment: .trailing)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundColor(PadStyle.secondary)
        .padding(.horizontal, 12)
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
                        isSelected: selectedPaths.contains(entry.path)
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
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(entry.formattedSize)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(PadStyle.secondary)
                .frame(width: 80, alignment: .trailing)

            Text(entry.permissionString)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(PadStyle.secondary)
                .frame(width: 100, alignment: .leading)

            Text(entry.modificationDate.formatted(date: .abbreviated, time: .shortened))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(PadStyle.secondary)
                .lineLimit(1)
                .frame(width: 140, alignment: .leading)

            HStack(spacing: 4) {
                if hovered && !entry.isParentNavigationEntry {
                    PadIconButton(icon: "pencil", label: "快速编辑", size: 20, iconSize: 9) { onQuickLook() }
                    PadIconButton(icon: "folder", label: "在 Finder 中显示", size: 20, iconSize: 9) { onRevealInFinder() }
                }
            }
            .frame(width: 120, alignment: .trailing)
        }
        .padding(.horizontal, 12)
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
