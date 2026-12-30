import ShellPadCore
import SwiftUI

/// 左侧资料库面板：路径（仅本地终端可见，默认激活）/ 命令 / 笔记切换浏览、搜索、发送到终端
struct LibrarySidebarView: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject private var favoriteStore = FavoriteDirectoriesStore.shared
    var isRemoteSession: Bool = false
    var previewingNoteURL: URL? = nil
    var onPreviewNote: ((LibraryFile) -> Void)? = nil
    var onNoteSaved: ((LibraryFile, LibraryFile) -> Void)? = nil
    var onOpenDirectoryInTerminal: ((String) -> Void)? = nil
    var onOpenDirectoryInNewTab: ((String) -> Void)? = nil
    /// 注入终端回调：(命令文本, 是否立即执行)
    let onInsert: (String, Bool) -> Void

    @State private var section: SidebarSection = .paths
    @State private var restorePathsOnLocal = false
    @State private var pathNotice: String?
    @State private var searchText = ""
    @State private var editorRoute: EditorRoute?
    @State private var variablePrompt: VariablePrompt?
    @State private var pendingDelete: LibraryFile?
    @State private var pendingGroupDelete: GroupDeleteRequest?
    @State private var renameGroupSheet: GroupRenameRequest?
    @State private var showWorkdirSheet = false
    @State private var errorText: String?
    @State private var collapsedGroups: Set<String> = []

    enum SidebarSection: String, CaseIterable, Identifiable {
        case paths = "路径"
        case commands = "命令"
        case notes = "笔记"
        var id: String { rawValue }
    }

    private var visibleSections: [SidebarSection] {
        isRemoteSession ? [.commands, .notes] : [.paths, .commands, .notes]
    }

    enum EditorRoute: Identifiable, Equatable {
        case command(LibraryFile?, initialGroup: String? = nil)
        case note(LibraryFile?, initialGroup: String? = nil)

        var id: String {
            switch self {
            case .command(let file, let group):
                return "command:\(file?.url.path ?? "new"):\(group ?? "")"
            case .note(let file, let group):
                return "note:\(file?.url.path ?? "new"):\(group ?? "")"
            }
        }
    }

    struct VariablePrompt: Identifiable {
        let id = UUID()
        let command: String
        let variables: [String]
        let executeNow: Bool
    }

    struct GroupRenameRequest: Identifiable {
        let id = UUID()
        let kind: LibraryFileKind
        let name: String
    }

    struct GroupDeleteRequest: Identifiable {
        let id = UUID()
        let kind: LibraryFileKind
        let name: String
        let fileCount: Int
    }

    private var activeKind: LibraryFileKind {
        section == .commands ? .command : .note
    }

    private var activeFiles: [LibraryFile] {
        filtered(section == .commands ? store.commands : store.notes)
    }

    private var activeGroups: [String] {
        section == .commands ? store.commandGroups : store.noteGroups
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            sectionPicker
            Divider()

            if section == .paths && !isRemoteSession {
                FavoriteDirectoriesContentView(
                    store: favoriteStore,
                    notice: $pathNotice,
                    onAddDirectories: { addFavoriteDirectories() },
                    onOpenInTerminal: { path in
                        if let handler = onOpenDirectoryInTerminal {
                            handler(path)
                        } else {
                            onInsert(FavoriteDirectoriesStore.cdCommand(for: path), true)
                        }
                    },
                    onOpenInNewTab: { path in
                        onOpenDirectoryInNewTab?(path)
                    }
                )
            } else if store.workdirURL == nil {
                unconfiguredView
            } else {
                searchBar
                Divider()
                fileList
            }

            Divider()
            footerBar
        }
        .background(PadStyle.sidebarSurface)
        .onAppear {
            syncSectionForRemoteState(isRemoteSession)
        }
        .onChange(of: isRemoteSession) { _, remote in
            syncSectionForRemoteState(remote)
        }
        .onChange(of: editorRoute) { _, route in
            guard let route else { return }
            switch route {
            case .command(let file, let initialGroup):
                EditorWindow.present(title: file == nil ? "新建命令" : "编辑命令", minSize: CGSize(width: 560, height: 380)) {
                    CommandEditorSheet(store: store, file: file, initialGroup: initialGroup) { editorRoute = nil }
                }
            case .note(let file, let initialGroup):
                EditorWindow.present(title: file == nil ? "新建笔记" : "编辑笔记", minSize: CGSize(width: 780, height: 520)) {
                    NoteEditorSheet(
                        store: store,
                        file: file,
                        initialGroup: initialGroup,
                        onDone: { editorRoute = nil },
                        onSaved: { saved in
                            if let file {
                                onNoteSaved?(file, saved)
                            }
                        }
                    )
                }
            }
            editorRoute = nil
        }
        .sheet(item: $variablePrompt) { prompt in
            VariableInputSheet(prompt: prompt) { resolved in
                variablePrompt = nil
                onInsert(resolved, prompt.executeNow)
            } onCancel: {
                variablePrompt = nil
            }
        }
        .sheet(isPresented: $showWorkdirSheet) {
            WorkdirSheet(store: store)
        }
        .alert("操作失败", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
        .confirmationDialog(
            "删除「\(pendingDelete?.title ?? "")」？",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除（移入废纸篓）", role: .destructive) {
                if let file = pendingDelete {
                    do { try store.delete(file) } catch { errorText = error.localizedDescription }
                }
                pendingDelete = nil
            }
        } message: {
            Text("该操作可在废纸篓中找回。")
        }
        .confirmationDialog(
            "删除分组「\(pendingGroupDelete?.name ?? "")」？",
            isPresented: Binding(get: { pendingGroupDelete != nil }, set: { if !$0 { pendingGroupDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除分组（含 \(pendingGroupDelete?.fileCount ?? 0) 个文件，移入废纸篓）", role: .destructive) {
                if let request = pendingGroupDelete {
                    deleteGroupNow(kind: request.kind, name: request.name, includingFiles: true)
                }
                pendingGroupDelete = nil
            }
            Button("取消", role: .cancel) { pendingGroupDelete = nil }
        } message: {
            Text("分组内的文件将一并移入废纸篓，可在废纸篓中找回。")
        }
        .sheet(item: $renameGroupSheet) { request in
            GroupRenameSheet(store: store, kind: request.kind, oldName: request.name) {
                renameGroupSheet = nil
            }
        }
    }

    // MARK: - 头部

    private var headerBadgeCount: Int {
        if section == .paths && !isRemoteSession {
            return favoriteStore.groups.reduce(0) { $0 + $1.children.count }
        }
        return activeFiles.count
    }

    private func syncSectionForRemoteState(_ remote: Bool) {
        if remote {
            if section == .paths {
                restorePathsOnLocal = true
                section = .commands
            }
        } else if restorePathsOnLocal {
            restorePathsOnLocal = false
            section = .paths
        }
    }

    private func addFavoriteDirectories() {
        FavoriteDirectoriesContentView.presentDirectoryPicker(for: favoriteStore) { text in
            pathNotice = text
            let expected = text
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                if pathNotice == expected {
                    pathNotice = nil
                }
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "books.vertical.fill")
                .font(.system(size: 12))
                .foregroundStyle(PadStyle.accent)
            Text("资料库")
                .font(.system(size: 13, weight: .semibold))
            Text("\(headerBadgeCount)")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(PadStyle.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(PadStyle.subtleSurface, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(PadStyle.border.opacity(0.45), lineWidth: 0.6)
                )
            Spacer()
            if section == .paths && !isRemoteSession {
                PadIconButton(icon: "plus", label: "添加常用路径目录（支持多选）", size: 22, iconSize: 11) {
                    addFavoriteDirectories()
                }
            } else {
                Menu {
                    Button("新建命令") { editorRoute = .command(nil) }
                    Button("新建笔记") { editorRoute = .note(nil) }
                    Divider()
                    if section == .commands {
                        Button("新建命令分组…") { editorRoute = .command(groupCreatorTrigger()) }
                    } else {
                        Button("新建笔记分组…") { editorRoute = .note(groupCreatorTrigger()) }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(PadStyle.border.opacity(0.45), lineWidth: 0.75)
                        )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("新建命令 / 笔记 / 分组")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    /// 占位：新建分组经由编辑器里“新建分组”选项完成，这里给一个空快速入口
    private func groupCreatorTrigger() -> LibraryFile? { nil }

    private var sectionPicker: some View {
        Picker("分类", selection: $section) {
            ForEach(visibleSections) { section in
                Text(section.rawValue).tag(section)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            PadIconButton(
                icon: allGroupsExpanded ? "chevron.up.2" : "chevron.down.2",
                label: allGroupsExpanded ? "全部折叠" : "全部展开",
                size: 22,
                iconSize: 9.5
            ) {
                withAnimation(PadStyle.springSnappy) {
                    setAllGroups(expanded: !allGroupsExpanded)
                }
            }

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 10.5))
                TextField(section == .commands ? "搜索命令…" : "搜索笔记…", text: $searchText)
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
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    /// 当前页签可见分组的折叠键（含未分组）
    private var activeExpandKeys: [String] {
        groupedFiles(files: activeFiles, allGroups: activeGroups).map { expandKey($0.name) }
    }

    /// 当前页签是否所有分组均已展开
    private var allGroupsExpanded: Bool {
        activeExpandKeys.allSatisfy { !collapsedGroups.contains($0) }
    }

    /// 全部展开/折叠（含未分组，仅作用于当前页签）
    private func setAllGroups(expanded: Bool) {
        if expanded {
            collapsedGroups.subtract(activeExpandKeys)
        } else {
            collapsedGroups.formUnion(activeExpandKeys)
        }
    }

    // MARK: - 列表

    private var fileList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(groupedFiles(files: activeFiles, allGroups: activeGroups), id: \.name) { group in
                    let expanded = !collapsedGroups.contains(expandKey(group.name))
                    VStack(alignment: .leading, spacing: 3) {
                        GroupHeaderRow(
                            name: group.name,
                            count: group.files.count,
                            expanded: expanded,
                            showActions: group.name != nil,
                            accentColor: activeKind == .command ? PadStyle.accent : .orange,
                            createItemTitle: activeKind == .command ? "新建命令…" : "新建笔记…",
                            onToggle: {
                                withAnimation(PadStyle.springSnappy) {
                                    toggleExpanded(group.name)
                                }
                            },
                            onCreateItem: {
                                if activeKind == .command {
                                    editorRoute = .command(nil, initialGroup: group.name)
                                } else {
                                    editorRoute = .note(nil, initialGroup: group.name)
                                }
                            },
                            onRename: {
                                if let name = group.name {
                                    renameGroupSheet = GroupRenameRequest(kind: activeKind, name: name)
                                }
                            },
                            onDelete: {
                                if let name = group.name {
                                    requestDeleteGroup(kind: activeKind, name: name)
                                }
                            }
                        )
                        if expanded {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(group.files) { file in
                                    if activeKind == .command {
                                        CommandRow(
                                            file: file,
                                            previewText: store.previewText(for: file),
                                            availableGroups: store.commandGroups
                                        ) { executeNow in
                                            sendCommand(file, executeNow: executeNow)
                                        } onEdit: {
                                            editorRoute = .command(file)
                                        } onMove: { target in
                                            move(file, toGroup: target)
                                        } onDelete: {
                                            pendingDelete = file
                                        }
                                    } else {
                                        NoteRow(
                                            file: file,
                                            previewText: store.previewText(for: file),
                                            availableGroups: store.noteGroups,
                                            isPreviewing: previewingNoteURL == file.url,
                                            onPreview: {
                                                onPreviewNote?(file)
                                            },
                                            onEdit: {
                                                editorRoute = .note(file)
                                            },
                                            onMove: { target in
                                                move(file, toGroup: target)
                                            },
                                            onDelete: {
                                                pendingDelete = file
                                            }
                                        )
                                    }
                                }
                            }
                            .padding(.leading, 14)
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(PadStyle.border.opacity(0.45))
                                    .frame(width: 1)
                                    .padding(.leading, 9)
                                    .padding(.vertical, 3)
                            }
                        }
                    }
                }

                if activeFiles.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: searchText.isEmpty ? emptyIcon : "magnifyingglass")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary.opacity(0.6))
                        Text(emptyText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 36)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
    }

    private var emptyIcon: String {
        section == .commands ? "terminal" : "doc.text"
    }

    private var emptyText: String {
        if !searchText.isEmpty { return "没有匹配的结果" }
        return section == .commands ? "还没有命令，点右上角 + 新建" : "还没有笔记，点右上角 + 新建"
    }

    // MARK: - 底部

    private var footerBar: some View {
        Group {
            if section == .paths && !isRemoteSession {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    if let pathNotice {
                        Text(pathNotice)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(PadStyle.accent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        let totalChildren = favoriteStore.groups.reduce(0) { $0 + $1.children.count }
                        Text("\(favoriteStore.groups.count) 个目录 · \(totalChildren) 个子项")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("添加") {
                        addFavoriteDirectories()
                    }
                    .controlSize(.small)
                    .buttonStyle(.link)
                    .font(.system(size: 10))
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "externaldrive")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text(store.workdirURL?.path ?? "未配置工作目录")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(store.workdirURL == nil ? "配置" : "更换") {
                        showWorkdirSheet = true
                    }
                    .controlSize(.small)
                    .buttonStyle(.link)
                    .font(.system(size: 10))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(PadStyle.subtleSurface.opacity(0.4))
    }

    private var unconfiguredView: some View {
        VStack(spacing: 14) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("配置资料库工作目录")
                .font(.headline)
            Text("目录下的 commands/ 与 notes/ 作为命令与笔记来源\n与 ApexTerm 资料库工作台格式互通，可共用同一目录")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 8) {
                Button("使用默认目录 ~/Documents/AetherTerm") {
                    configure(URL(fileURLWithPath: ShellPadSettings.defaultLibraryWorkdirPath, isDirectory: true))
                }
                Button("选择目录…") { showWorkdirSheet = true }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    // MARK: - 数据处理

    private func filtered(_ files: [LibraryFile]) -> [LibraryFile] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return files }
        return files.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || store.previewText(for: $0).localizedCaseInsensitiveContains(query)
        }
    }

    private struct GroupedFiles {
        let name: String?
        let files: [LibraryFile]
    }

    private func groupedFiles(files: [LibraryFile], allGroups: [String]) -> [GroupedFiles] {
        var result: [GroupedFiles] = []
        // 未分组固定显示在顶部（新建命令默认落在未分组，最常用）
        let ungrouped = files.filter { $0.group == nil }
        if !ungrouped.isEmpty {
            result.append(GroupedFiles(name: nil, files: ungrouped))
        }
        result.append(contentsOf: allGroups
            .filter { group in files.contains { $0.group == group } }
            .map { group in GroupedFiles(name: group, files: files.filter { $0.group == group }) })
        return result
    }

    /// 折叠状态按页签隔离（命令与笔记可有同名分组）
    private func expandKey(_ group: String?) -> String {
        "\(section.rawValue)|\(group ?? "·未分组·")"
    }

    private func toggleExpanded(_ group: String?) {
        let key = expandKey(group)
        if collapsedGroups.contains(key) {
            collapsedGroups.remove(key)
        } else {
            collapsedGroups.insert(key)
        }
    }

    // MARK: - 分组操作

    private func requestDeleteGroup(kind: LibraryFileKind, name: String) {
        let count = (kind == .command ? store.commands : store.notes)
            .filter { $0.group == name }.count
        if count == 0 {
            deleteGroupNow(kind: kind, name: name, includingFiles: false)
        } else {
            pendingGroupDelete = GroupDeleteRequest(kind: kind, name: name, fileCount: count)
        }
    }

    private func deleteGroupNow(kind: LibraryFileKind, name: String, includingFiles: Bool) {
        do {
            _ = try store.deleteGroup(name, kind: kind, includingFiles: includingFiles)
        } catch {
            errorText = error.localizedDescription
        }
    }

    // MARK: - 动作

    private func configure(_ url: URL) {
        do {
            try store.configure(workdir: url)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func sendCommand(_ file: LibraryFile, executeNow: Bool) {
        guard let raw = try? store.read(file) else {
            errorText = "读取「\(file.title)」失败"
            return
        }
        let unresolved = CommandTemplate.unresolvedVariables(in: raw)
        if unresolved.isEmpty {
            onInsert(CommandTemplate.resolved(command: raw, context: [:]), executeNow)
        } else {
            variablePrompt = VariablePrompt(command: raw, variables: unresolved, executeNow: executeNow)
        }
    }

    private func move(_ file: LibraryFile, toGroup group: String?) {
        do {
            _ = try store.move(file, toGroup: group)
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 行视图

/// 分组头行：树形折叠头（箭头 + 文件夹图标 + 分组名 + 节点数胶囊），悬停右侧出现 ⋯ 操作菜单
private struct GroupHeaderRow: View {
    let name: String?
    let count: Int
    let expanded: Bool
    let showActions: Bool
    let accentColor: Color
    let createItemTitle: String
    let onToggle: () -> Void
    let onCreateItem: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    private var folderIcon: String {
        if name == nil {
            return expanded ? "tray.full.fill" : "tray.fill"
        }
        return expanded ? "folder.fill" : "folder"
    }

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(PadStyle.tertiary)
                    .frame(width: 10)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Image(systemName: folderIcon)
                    .font(.system(size: 11))
                    .foregroundStyle(name == nil ? PadStyle.secondary : accentColor.opacity(0.85))
                Text(name ?? "未分组")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(PadStyle.primary.opacity(0.88))
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .onTapGesture { onToggle() }

            if hovering {
                Menu {
                    Button(createItemTitle) { onCreateItem() }
                    if showActions {
                        Divider()
                        Button("重命名…") { onRename() }
                        Button("删除分组…", role: .destructive) { onDelete() }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PadStyle.secondary)
                        .frame(width: 20, height: 18)
                        .background(PadStyle.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("分组操作")
            } else {
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(PadStyle.secondary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1)
                    .background(PadStyle.subtleSurface, in: Capsule())
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? PadStyle.primary.opacity(0.05) : Color.clear)
        )
        .onHover { hovering in
            withAnimation(PadStyle.hoverTransition) { self.hovering = hovering }
        }
    }
}

/// 分组重命名弹窗
struct GroupRenameSheet: View {
    @ObservedObject var store: LibraryStore
    let kind: LibraryFileKind
    let oldName: String
    let onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("重命名分组").font(.headline)
            TextField("新名称", text: $newName)
                .textFieldStyle(.roundedBorder)
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("重命名") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { newName = oldName }
    }

    private func save() {
        do {
            _ = try store.renameGroup(oldName, to: newName, kind: kind)
            onDone()
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

/// 命令行：双击触发输入到终端（⌥ 双击立即执行），右侧悬停按钮触发编辑
struct CommandRow: View {
    let file: LibraryFile
    let previewText: String
    let availableGroups: [String]
    let onSend: (_ executeNow: Bool) -> Void
    let onEdit: () -> Void
    let onMove: (String?) -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "terminal")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(PadStyle.accent)
                .frame(width: 18, height: 18)
                .background(PadStyle.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            Text(file.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(PadStyle.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if hovering {
                Button {
                    onEdit()
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(PadStyle.secondary)
                        .frame(width: 20, height: 20)
                        .background(PadStyle.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                }
                .buttonStyle(.borderless)
                .help("编辑命令")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering ? PadStyle.primary.opacity(0.06) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(hovering ? PadStyle.border.opacity(0.45) : Color.clear, lineWidth: 0.6)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onSend(NSEvent.modifierFlags.contains(.option))
        }
        .onHover { hovering in
            withAnimation(PadStyle.hoverTransition) { self.hovering = hovering }
        }
        .help("\(previewText)\n（双击填入终端；按住 ⌥ 双击立即执行）")
        .contextMenu {
            Button("输入到终端（不执行）") { onSend(false) }
            Button("立即执行") { onSend(true) }
            Divider()
            Button("编辑…") { onEdit() }
            moveMenu
            Divider()
            Button("删除…", role: .destructive) { onDelete() }
        }
    }

    @ViewBuilder
    private var moveMenu: some View {
        Menu("移动到分组") {
            Button("未分组") { onMove(nil) }
            let groups = availableGroups.filter { $0 != file.group }
            ForEach(groups, id: \.self) { group in
                Button(group) { onMove(group) }
            }
        }
    }
}

/// 笔记行：双击在右侧预览查看，右侧悬停显示预览与编辑按钮
struct NoteRow: View {
    let file: LibraryFile
    let previewText: String
    let availableGroups: [String]
    var isPreviewing: Bool = false
    var onPreview: () -> Void = {}
    let onEdit: () -> Void
    let onMove: (String?) -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "doc.text")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.orange)
                .frame(width: 18, height: 18)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            Text(file.title)
                .font(.system(size: 12, weight: isPreviewing ? .semibold : .medium))
                .foregroundStyle(PadStyle.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if hovering || isPreviewing {
                HStack(spacing: 4) {
                    Button {
                        onPreview()
                    } label: {
                        Image(systemName: isPreviewing ? "eye.fill" : "eye")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(isPreviewing ? PadStyle.accent : PadStyle.secondary)
                            .frame(width: 20, height: 20)
                            .background(
                                isPreviewing ? PadStyle.accent.opacity(0.14) : PadStyle.primary.opacity(0.07),
                                in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            )
                    }
                    .buttonStyle(.borderless)
                    .help(isPreviewing ? "关闭预览" : "在右侧预览笔记")

                    if hovering {
                        Button {
                            onEdit()
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(PadStyle.secondary)
                                .frame(width: 20, height: 20)
                                .background(PadStyle.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                        }
                        .buttonStyle(.borderless)
                        .help("编辑笔记")
                    }
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isPreviewing ? PadStyle.accent.opacity(0.09) : (hovering ? PadStyle.primary.opacity(0.06) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(
                    isPreviewing ? PadStyle.accent.opacity(0.45) : (hovering ? PadStyle.border.opacity(0.45) : Color.clear),
                    lineWidth: 0.6
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onPreview() }
        .onHover { hovering in
            withAnimation(PadStyle.hoverTransition) { self.hovering = hovering }
        }
        .help(previewText)
        .contextMenu {
            Button(isPreviewing ? "关闭预览" : "在右侧预览") { onPreview() }
            Button("编辑…") { onEdit() }
            moveMenu
            Divider()
            Button("删除…", role: .destructive) { onDelete() }
        }
    }

    @ViewBuilder
    private var moveMenu: some View {
        Menu("移动到分组") {
            Button("未分组") { onMove(nil) }
            let groups = availableGroups.filter { $0 != file.group }
            ForEach(groups, id: \.self) { group in
                Button(group) { onMove(group) }
            }
        }
    }
}
