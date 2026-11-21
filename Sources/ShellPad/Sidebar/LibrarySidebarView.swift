import ShellPadCore
import SwiftUI

/// 左侧资料库面板：命令/笔记两个页签切换浏览、搜索、发送到终端
struct LibrarySidebarView: View {
    @ObservedObject var store: LibraryStore
    /// 注入终端回调：(命令文本, 是否立即执行)
    let onInsert: (String, Bool) -> Void

    @State private var section: SidebarSection = .commands
    @State private var searchText = ""
    @State private var editorRoute: EditorRoute?
    @State private var variablePrompt: VariablePrompt?
    @State private var pendingDelete: LibraryFile?
    @State private var showWorkdirSheet = false
    @State private var errorText: String?
    @State private var collapsedGroups: Set<String> = []

    enum SidebarSection: String, CaseIterable, Identifiable {
        case commands = "命令"
        case notes = "笔记"
        var id: String { rawValue }
    }

    enum EditorRoute: Identifiable {
        case command(LibraryFile?)
        case note(LibraryFile?)

        var id: String {
            switch self {
            case .command(let file): return "command:\(file?.url.path ?? "new")"
            case .note(let file): return "note:\(file?.url.path ?? "new")"
            }
        }
    }

    struct VariablePrompt: Identifiable {
        let id = UUID()
        let command: String
        let variables: [String]
        let executeNow: Bool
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

            if store.workdirURL == nil {
                unconfiguredView
            } else {
                searchBar
                Divider()
                fileList
            }

            Divider()
            footerBar
        }
        .sheet(item: $editorRoute) { route in
            switch route {
            case .command(let file):
                CommandEditorSheet(store: store, file: file) { editorRoute = nil }
            case .note(let file):
                NoteEditorSheet(store: store, file: file) { editorRoute = nil }
            }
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
    }

    // MARK: - 头部

    private var headerBar: some View {
        HStack(spacing: 6) {
            Text("资料库")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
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
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("新建命令 / 笔记 / 分组")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// 占位：新建分组经由编辑器里“新建分组”选项完成，这里给一个空快速入口
    private func groupCreatorTrigger() -> LibraryFile? { nil }

    private var sectionPicker: some View {
        Picker("分类", selection: $section) {
            ForEach(SidebarSection.allCases) { section in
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
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 11))
            TextField(section == .commands ? "搜索命令" : "搜索笔记", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - 列表

    private var fileList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(groupedFiles(files: activeFiles, allGroups: activeGroups), id: \.name) { group in
                    DisclosureGroup(isExpanded: binding(for: group.name)) {
                        ForEach(group.files) { file in
                            if activeKind == .command {
                                CommandRow(file: file) { executeNow in
                                    sendCommand(file, executeNow: executeNow)
                                } onEdit: {
                                    editorRoute = .command(file)
                                } onMove: { target in
                                    move(file, toGroup: target)
                                } onDelete: {
                                    pendingDelete = file
                                }
                            } else {
                                NoteRow(file: file) {
                                    editorRoute = .note(file)
                                } onMove: { target in
                                    move(file, toGroup: target)
                                } onDelete: {
                                    pendingDelete = file
                                }
                            }
                        }
                    } label: {
                        Label(group.name ?? "未分组", systemImage: "folder")
                            .font(.system(size: 12, weight: .medium))
                    }
                }

                if activeFiles.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: searchText.isEmpty ? emptyIcon : "magnifyingglass")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary)
                        Text(emptyText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 32)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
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
        return files.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private struct GroupedFiles {
        let name: String?
        let files: [LibraryFile]
    }

    private func groupedFiles(files: [LibraryFile], allGroups: [String]) -> [GroupedFiles] {
        var result: [GroupedFiles] = allGroups
            .filter { group in files.contains { $0.group == group } }
            .map { group in GroupedFiles(name: group, files: files.filter { $0.group == group }) }
        let ungrouped = files.filter { $0.group == nil }
        if !ungrouped.isEmpty {
            result.append(GroupedFiles(name: nil, files: ungrouped))
        }
        return result
    }

    /// 折叠状态按页签隔离（命令与笔记可有同名分组）
    private func binding(for group: String?) -> Binding<Bool> {
        let key = "\(section.rawValue)|\(group ?? "·未分组·")"
        return Binding(
            get: { !collapsedGroups.contains(key) },
            set: { expanded in
                if expanded {
                    collapsedGroups.remove(key)
                } else {
                    collapsedGroups.insert(key)
                }
            }
        )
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

/// 命令行：标题 + 命令预览 + 悬停“填入终端”按钮（⌥点击立即执行）
struct CommandRow: View {
    let file: LibraryFile
    let onSend: (_ executeNow: Bool) -> Void
    let onEdit: () -> Void
    let onMove: (String?) -> Void
    let onDelete: () -> Void

    @State private var hovering = false
    @State private var preview = ""

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "terminal.fill")
                .font(.system(size: 11))
                .foregroundStyle(.tint)
                .opacity(0.8)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if !preview.isEmpty {
                    Text(preview)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            if hovering {
                Button {
                    onSend(NSEvent.modifierFlags.contains(.option))
                } label: {
                    Image(systemName: "arrow.right.to.line")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .help("点击填入终端（不执行）；⌥ 点按立即执行")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onEdit() }
        .onHover { hovering = $0 }
        .onAppear {
            if let raw = try? LibraryStore.shared.read(file) {
                preview = raw.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
            }
        }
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
            let groups = LibraryStore.shared.commandGroups.filter { $0 != file.group }
            ForEach(groups, id: \.self) { group in
                Button(group) { onMove(group) }
            }
        }
    }
}

/// 笔记行：双击打开编辑器
struct NoteRow: View {
    let file: LibraryFile
    let onEdit: () -> Void
    let onMove: (String?) -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .opacity(0.8)
            Text(file.title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            if hovering {
                Image(systemName: "pencil")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onEdit() }
        .onHover { hovering = $0 }
        .contextMenu {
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
            let groups = LibraryStore.shared.noteGroups.filter { $0 != file.group }
            ForEach(groups, id: \.self) { group in
                Button(group) { onMove(group) }
            }
        }
    }
}
