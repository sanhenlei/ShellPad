import AppKit
import ShellPadCore
import SwiftUI

/// 文件面板：同时支持本地目录与当前远程 SSH 会话的 SFTP 目录浏览、增删改、拖拽上传与下载
struct FilePanelView: View {
    private let localBackend = LocalFileBackend.shared

    /// 当前激活终端会话标识（用于切换页签时精准刷新与记忆目录）
    private let sessionKey: UUID
    /// 当前激活终端关联的远程主机（nil 表示本地终端）
    private let remoteHost: TunnelHostProfile?
    /// 当前远程终端的 ControlMaster socket 路径（优先复用，免二次认证）
    private let controlSocketPath: String?
    /// 是否由用户手动切回本地浏览
    private let forceLocal: Bool
    /// 切换本地/远程模式回调
    private let onForceLocalChanged: ((Bool) -> Void)?
    /// 本地初始路径（用于本地终端或手动切回本地时）
    private let localInitialPath: String?
    /// 远程初始路径（记忆目录或 OSC 7 / 标题解析路径；nil 时自动探测远端家目录）
    private let remoteInitialPath: String?
    /// 路径变化回调（供宿主在切换页签或停靠位置时保持当前浏览目录）
    private let onPathChanged: ((String, Bool) -> Void)?
    /// 将路径发往当前激活终端执行 cd
    let onOpenInTerminal: (String) -> Void

    @ObservedObject private var settings = ShellPadSettings.shared
    @ObservedObject private var transferManager = FileTransferManager.shared

    @State private var path: String
    @State private var entries: [FileEntry] = []
    @State private var selectedPaths: Set<String> = []
    @State private var searchText = ""
    @State private var showHidden = false
    @State private var isLoading = false
    @State private var loadGeneration = 0
    @State private var notice: String?
    @State private var lastDownloadedURL: URL?
    @State private var errorText: String?
    @State private var editorTarget: FileEntry?
    @State private var renameTarget: FileEntry?
    @State private var newFolderVisible = false
    @State private var newFolderName = "新建文件夹"
    @State private var pendingDelete: [FileEntry] = []
    @State private var deleteDialogVisible = false
    @State private var pendingOverwrite: PendingOverwriteAction?
    @State private var panelWidth: CGFloat = 640
    @State private var activeRemoteBackend: RemoteSFTPBackend?

    private struct PendingOverwriteAction: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let confirmAction: () -> Void
    }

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

    /// 当前面板实际生效的远程主机（手动切回本地时为 nil）
    private var effectiveRemoteHost: TunnelHostProfile? {
        forceLocal ? nil : remoteHost
    }

    private var isRemote: Bool {
        effectiveRemoteHost != nil
    }

    /// 唯一标识当前浏览目标（切换终端页签或手动切换本地/远程时触发重载）
    private var activeSourceKey: String {
        if let host = effectiveRemoteHost {
            return "\(sessionKey.uuidString)|remote|\(host.id.uuidString)"
        }
        return "\(sessionKey.uuidString)|local"
    }

    init(
        sessionKey: UUID = UUID(),
        remoteHost: TunnelHostProfile? = nil,
        controlSocketPath: String? = nil,
        forceLocal: Bool = false,
        onForceLocalChanged: ((Bool) -> Void)? = nil,
        initialPath: String? = nil,
        remoteInitialPath: String? = nil,
        onPathChanged: ((String, Bool) -> Void)? = nil,
        onOpenInTerminal: @escaping (String) -> Void
    ) {
        self.sessionKey = sessionKey
        self.remoteHost = remoteHost
        self.controlSocketPath = controlSocketPath
        self.forceLocal = forceLocal
        self.onForceLocalChanged = onForceLocalChanged
        self.localInitialPath = initialPath
        self.remoteInitialPath = remoteInitialPath
        self.onPathChanged = onPathChanged
        self.onOpenInTerminal = onOpenInTerminal

        if !forceLocal, remoteHost != nil {
            _path = State(initialValue: remoteInitialPath ?? "")
        } else {
            let candidate = initialPath ?? ShellPadSettings.shared.filePanelLastPath
            _path = State(initialValue: Self.resolveInitialPath(candidate))
        }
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
            if let task = transferManager.primaryVisibleTask {
                Divider()
                transferBar(for: task)
            }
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
        .onAppear { handleSourceChanged() }
        .onChange(of: activeSourceKey) { _, _ in
            handleSourceChanged()
        }
        .onChange(of: controlSocketPath) { _, newSocket in
            if let host = effectiveRemoteHost {
                activeRemoteBackend = makeRemoteBackend(for: host, controlPath: newSocket)
            }
        }
        .sheet(item: $editorTarget) { target in
            QuickEditorSheet(
                entry: target,
                remoteBackend: isRemote ? currentRemoteBackend() : nil
            )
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
            Button(isRemote ? "永久删除" : "移入废纸篓", role: .destructive) { performDelete() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(isRemote
                 ? "此操作将从远程服务器永久删除所选项目（目录将递归删除），不可恢复。"
                 : "可在废纸篓中找回。")
        }
        .alert(item: $pendingOverwrite) { action in
            Alert(
                title: Text(action.title),
                message: Text(action.message),
                primaryButton: .destructive(Text("覆盖")) { action.confirmAction() },
                secondaryButton: .cancel(Text("取消"))
            )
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
                    if remoteHost != nil {
                        sourceSwitchMenu
                    }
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
                }
                HStack(spacing: 5) {
                    searchField
                        .frame(maxWidth: .infinity)
                    if isRemote {
                        PadIconButton(icon: "arrow.up.doc", label: "上传文件或文件夹到当前远程目录", size: 24, iconSize: 10) {
                            chooseFilesToUpload()
                        }
                    }
                    bookmarksMenu
                    PadIconButton(icon: showHidden ? "eye" : "eye.slash", label: "显示/隐藏隐藏文件", size: 24, iconSize: 10) {
                        showHidden.toggle()
                        reload()
                    }
                    PadIconButton(icon: "folder.badge.plus", label: "新建文件夹", size: 24, iconSize: 10) {
                        newFolderName = "新建文件夹"
                        newFolderVisible = true
                    }
                    dockPositionMenu
                    closePanelButton
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        } else {
            HStack(spacing: 6) {
                if remoteHost != nil {
                    sourceSwitchMenu
                }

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

                if isRemote {
                    PadIconButton(icon: "arrow.up.doc", label: "上传文件或文件夹到当前远程目录", size: 24, iconSize: 10) {
                        chooseFilesToUpload()
                    }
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
                closePanelButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }

    private var closePanelButton: some View {
        PadIconButton(icon: "xmark", label: "关闭文件面板 (⌘\\)", size: 24, iconSize: 10) {
            settings.filePanelVisible = false
        }
    }

    private var sourceSwitchMenu: some View {
        Menu {
            if let host = remoteHost {
                Button {
                    onForceLocalChanged?(false)
                } label: {
                    if !forceLocal {
                        Label("远程：\(host.name)", systemImage: "checkmark")
                    } else {
                        Label("远程：\(host.name)", systemImage: "server.rack")
                    }
                }
            }
            Button {
                onForceLocalChanged?(true)
            } label: {
                if forceLocal {
                    Label("本地文件", systemImage: "checkmark")
                } else {
                    Label("本地文件", systemImage: "laptopcomputer")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(isRemote ? PadStyle.success : PadStyle.secondary.opacity(0.6))
                    .frame(width: 6, height: 6)
                Text(isRemote ? (effectiveRemoteHost?.name ?? "远程") : "本地")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isRemote ? PadStyle.primary : PadStyle.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: layoutMode == .compact ? 72 : 110)
            }
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isRemote ? PadStyle.success.opacity(0.10) : PadStyle.subtleSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isRemote ? PadStyle.success.opacity(0.35) : PadStyle.border.opacity(0.5), lineWidth: 0.75)
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("切换本地 / 远程 SFTP 文件视图")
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
            Image(systemName: isRemote ? "network" : "folder")
                .font(.system(size: 10))
                .foregroundStyle(isRemote ? PadStyle.accent : PadStyle.secondary)
            TextField(isRemote ? "远程路径（回车跳转）" : "路径（回车跳转）", text: $path)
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

    private var currentBookmarks: [String] {
        if let host = effectiveRemoteHost {
            return settings.filePanelRemoteBookmarks[host.id.uuidString] ?? []
        }
        return settings.filePanelBookmarks
    }

    private func addBookmark(_ targetPath: String) {
        guard !targetPath.isEmpty else { return }
        if let host = effectiveRemoteHost {
            var list = settings.filePanelRemoteBookmarks[host.id.uuidString] ?? []
            if !list.contains(targetPath) {
                list.append(targetPath)
                settings.filePanelRemoteBookmarks[host.id.uuidString] = list
                setNotice("已收藏 \(targetPath)")
            }
        } else {
            if !settings.filePanelBookmarks.contains(targetPath) {
                settings.filePanelBookmarks.append(targetPath)
                setNotice("已收藏 \(targetPath)")
            }
        }
    }

    private func clearBookmarks() {
        if let host = effectiveRemoteHost {
            settings.filePanelRemoteBookmarks.removeValue(forKey: host.id.uuidString)
        } else {
            settings.filePanelBookmarks.removeAll()
        }
    }

    private var bookmarksMenu: some View {
        Menu {
            if currentBookmarks.isEmpty {
                Text("暂无书签")
            }
            ForEach(currentBookmarks, id: \.self) { bookmark in
                Button(bookmarkName(for: bookmark)) {
                    path = bookmark
                    reload()
                }
            }
            Divider()
            Button("收藏当前目录") {
                addBookmark(path)
            }
            if !currentBookmarks.isEmpty {
                Button("清除全部书签", role: .destructive) {
                    clearBookmarks()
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
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: isRemote ? "network" : "folder")
                                .font(.system(size: 24))
                                .foregroundStyle(PadStyle.secondary.opacity(0.5))
                        }
                        Text(isLoading ? (isRemote ? "正在读取远程目录…" : "正在读取目录...") : "空目录或无匹配项")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 28)
                }
                ForEach(filteredEntries) { entry in
                    FileEntryRow(
                        entry: entry,
                        isRemote: isRemote,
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
                        pendingDelete = actionTargets(for: entry)
                        deleteDialogVisible = true
                    } onRevealInFinder: {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: entry.path)
                    } onCopyPath: {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.path, forType: .string)
                        setNotice("已复制路径")
                    } onQuickLook: {
                        editorTarget = entry
                    } onDownloadChooseDir: {
                        downloadEntriesWithPanel(actionTargets(for: entry))
                    } onQuickDownload: {
                        let downloadsURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads", isDirectory: true)
                        startDownload(entries: actionTargets(for: entry), toLocalDirectory: downloadsURL.path, isQuickDownload: true)
                    } onDropInto: { urls in
                        handleDroppedURLs(urls, into: entry)
                    }
                    Divider()
                }
            }
            .padding(.horizontal, 0)
        }
        .dropDestination(for: URL.self) { urls, _ in
            handleDroppedURLs(urls, into: nil)
            return true
        }
    }

    private func transferBar(for task: FileTransferTask) -> some View {
        let extraCount = max(0, transferManager.activeTasks.count - 1)
        return HStack(spacing: 8) {
            Image(systemName: task.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(PadStyle.accent)
            Text("\(task.direction.label) \(task.name)")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(PadStyle.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            ProgressView(value: task.progress)
                .progressViewStyle(.linear)
                .frame(minWidth: 60, maxWidth: 160)
            Text("\(Int((task.progress * 100).rounded()))%")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(PadStyle.secondary)
                .frame(width: 32, alignment: .trailing)
            if let speed = task.speedText, !speed.isEmpty {
                Text(speed)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(PadStyle.secondary)
            }
            if extraCount > 0 {
                Text("+\(extraCount) 个等待中")
                    .font(.system(size: 10))
                    .foregroundStyle(PadStyle.secondary)
            }
            Spacer(minLength: 0)
            Button {
                transferManager.cancel(id: task.id)
                setNotice("已取消\(task.direction.label) \(task.name)")
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(PadStyle.secondary)
            }
            .buttonStyle(.plain)
            .help("取消传输")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(PadStyle.accent.opacity(0.06))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("\(filteredEntries.count) 个项目 · \(isRemote ? "[\(effectiveRemoteHost?.name ?? "远程")] " : "")\(path)")
                .font(.system(size: 10.5))
                .foregroundColor(PadStyle.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let notice {
                Text(notice)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(PadStyle.accent)
                    .lineLimit(1)
            }
            if let downloadedURL = lastDownloadedURL {
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([downloadedURL])
                }
                .buttonStyle(.link)
                .font(.system(size: 10.5))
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

    // MARK: - 后端与状态切换

    private func makeRemoteBackend(for host: TunnelHostProfile, controlPath: String?) -> RemoteSFTPBackend {
        let secret = TunnelSecretStore.shared.secret(for: host.id)
        return RemoteSFTPBackend(host: host, controlSocketPath: controlPath, password: secret)
    }

    private func currentRemoteBackend() -> RemoteSFTPBackend? {
        guard let host = effectiveRemoteHost else { return nil }
        if let existing = activeRemoteBackend, existing.host.id == host.id {
            return existing
        }
        let created = makeRemoteBackend(for: host, controlPath: controlSocketPath)
        activeRemoteBackend = created
        return created
    }

    private func handleSourceChanged() {
        selectedPaths.removeAll()
        searchText = ""
        notice = nil
        lastDownloadedURL = nil
        errorText = nil

        if let host = effectiveRemoteHost {
            activeRemoteBackend = makeRemoteBackend(for: host, controlPath: controlSocketPath)
            path = remoteInitialPath ?? ""
            reload(resolveHomeIfEmpty: true)
        } else {
            activeRemoteBackend = nil
            let candidate = localInitialPath ?? settings.filePanelLastPath
            path = Self.resolveInitialPath(candidate)
            reload(resolveHomeIfEmpty: false)
        }
    }

    private func actionTargets(for entry: FileEntry) -> [FileEntry] {
        if selectedPaths.contains(entry.path), selectedPaths.count > 1 {
            return entries.filter { selectedPaths.contains($0.path) && $0.isModifiableItem }
        }
        return entry.isModifiableItem ? [entry] : []
    }

    private func setNotice(_ text: String, downloadedURL: URL? = nil) {
        notice = text
        lastDownloadedURL = downloadedURL
    }

    // MARK: - 动作

    private func reload(resolveHomeIfEmpty: Bool = false) {
        loadGeneration &+= 1
        let generation = loadGeneration

        if let backend = currentRemoteBackend() {
            isLoading = true
            let requestedPath = path
            let includeHidden = showHidden
            let shouldResolveHome = resolveHomeIfEmpty
                || requestedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || requestedPath.trimmingCharacters(in: .whitespacesAndNewlines) == "~"

            Task {
                do {
                    let targetPath = shouldResolveHome
                        ? try await backend.resolveHomeDirectory()
                        : requestedPath
                    let list = try await backend.listDirectory(atPath: targetPath, includeHidden: includeHidden)
                    guard generation == loadGeneration else { return }
                    path = targetPath
                    entries = list
                    selectedPaths.removeAll()
                    onPathChanged?(targetPath, true)
                } catch {
                    guard generation == loadGeneration else { return }
                    errorText = error.localizedDescription
                    entries = []
                }
                if generation == loadGeneration {
                    isLoading = false
                }
            }
            return
        }

        isLoading = true
        settings.filePanelLastPath = path
        onPathChanged?(path, false)
        do {
            entries = try localBackend.listDirectory(atPath: path, includeHidden: showHidden)
            selectedPaths.removeAll()
        } catch {
            errorText = error.localizedDescription
            entries = []
        }
        isLoading = false
    }

    private func navigateUp() {
        if isRemote {
            path = RemoteSFTPBackend.parentPath(of: path)
            reload()
        } else {
            let url = URL(fileURLWithPath: path, isDirectory: true).deletingLastPathComponent()
            path = url.path
            reload()
        }
    }

    private func bookmarkName(for path: String) -> String {
        URL(fileURLWithPath: path).pathComponents.last ?? path
    }

    /// 让当前激活的终端页签 cd 到面板当前路径
    private func openInTerminal() {
        if isRemote {
            guard !path.isEmpty else { return }
            onOpenInTerminal(path)
            setNotice("已在远程终端执行 cd \(path)")
            return
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            errorText = "路径不存在或不是目录：\(path)"
            return
        }
        onOpenInTerminal(path)
        setNotice("已在终端打开 \(URL(fileURLWithPath: path).lastPathComponent)")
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
        if let backend = currentRemoteBackend() {
            let oldPath = target.path
            let newName = target.name
            Task {
                do {
                    try await backend.renameItem(atPath: oldPath, toName: newName)
                    renameTarget = nil
                    reload()
                } catch {
                    errorText = error.localizedDescription
                }
            }
            return
        }
        do {
            try localBackend.renameItem(atPath: target.path, toName: target.name)
            renameTarget = nil
            reload()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func performCreateFolder() {
        if let backend = currentRemoteBackend() {
            let dir = path
            let name = newFolderName
            Task {
                do {
                    _ = try await backend.createDirectory(in: dir, name: name)
                    newFolderVisible = false
                    reload()
                } catch {
                    errorText = error.localizedDescription
                }
            }
            return
        }
        do {
            _ = try localBackend.createDirectory(in: path, name: newFolderName)
            newFolderVisible = false
            reload()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func performDelete() {
        let targets = pendingDelete.filter(\.isModifiableItem)
        pendingDelete = []
        guard !targets.isEmpty else { return }

        if let backend = currentRemoteBackend() {
            isLoading = true
            Task {
                do {
                    try await backend.deleteItems(targets)
                    setNotice("已永久删除（\(targets.count) 项）")
                    reload()
                } catch {
                    errorText = error.localizedDescription
                    isLoading = false
                }
            }
            return
        }

        do {
            try localBackend.trashItems(atPaths: targets.map(\.path))
            setNotice("已移入废纸篓（\(targets.count) 项）")
            reload()
        } catch {
            errorText = error.localizedDescription
        }
    }

    // MARK: - 上传与下载

    private func chooseFilesToUpload() {
        let panel = NSOpenPanel()
        panel.title = "选择要上传的文件或文件夹"
        panel.prompt = "上传"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        startUpload(urls: panel.urls, toRemoteDirectory: path)
    }

    private func handleDroppedURLs(_ urls: [URL], into entry: FileEntry?) {
        guard !urls.isEmpty else { return }
        if isRemote {
            let targetDir = (entry?.isDirectory == true && entry?.isParentNavigationEntry == false) ? entry!.path : path
            startUpload(urls: urls, toRemoteDirectory: targetDir)
            return
        }
        let targetDir = (entry?.isDirectory == true) ? entry!.path : path
        do {
            try localBackend.copyItems(atPaths: urls.map(\.path), toDirectory: targetDir)
            setNotice("已复制 \(urls.count) 项到 \(URL(fileURLWithPath: targetDir).lastPathComponent)")
            reload()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func startUpload(urls: [URL], toRemoteDirectory remoteDir: String) {
        guard let backend = currentRemoteBackend(), !urls.isEmpty else { return }
        let localPaths = urls.map(\.path)
        let names = urls.map(\.lastPathComponent)

        Task {
            let existing: Set<String>
            if remoteDir == path {
                existing = Set(entries.filter { !$0.isParentNavigationEntry }.map(\.name))
            } else {
                existing = (try? await backend.existingNames(in: remoteDir)) ?? []
            }
            let conflicts = names.filter { existing.contains($0) }
            if !conflicts.isEmpty {
                let sample = conflicts.prefix(3).joined(separator: "、")
                let suffix = conflicts.count > 3 ? " 等 \(conflicts.count) 项" : ""
                pendingOverwrite = PendingOverwriteAction(
                    title: "远程已存在同名项目",
                    message: "目标目录已存在：\(sample)\(suffix)。继续上传将覆盖同名文件，是否继续？"
                ) {
                    enqueueUploads(localPaths: localPaths, toRemoteDirectory: remoteDir, backend: backend)
                }
            } else {
                enqueueUploads(localPaths: localPaths, toRemoteDirectory: remoteDir, backend: backend)
            }
        }
    }

    private func enqueueUploads(localPaths: [String], toRemoteDirectory remoteDir: String, backend: RemoteSFTPBackend) {
        let hostName = backend.host.name
        setNotice("已加入上传队列（\(localPaths.count) 项）")
        for localPath in localPaths {
            let name = URL(fileURLWithPath: localPath).lastPathComponent
            transferManager.enqueue(
                name: name,
                direction: .upload,
                hostName: hostName,
                operation: { taskID, onProgress in
                    try await backend.uploadItem(
                        localPath: localPath,
                        toRemoteDirectory: remoteDir,
                        taskID: taskID,
                        onProgress: onProgress
                    )
                },
                onCancel: { taskID in
                    backend.cancelTransfer(id: taskID)
                }
            ) { result in
                switch result {
                case .success:
                    setNotice("已上传 \(name)")
                    if isRemote && path == remoteDir {
                        reload()
                    }
                case .failure(let error):
                    if (error as? FilePanelError) != .cancelled {
                        errorText = "上传 \(name) 失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func downloadEntriesWithPanel(_ targets: [FileEntry]) {
        guard !targets.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "选择下载保存目录"
        panel.prompt = "下载到此处"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        startDownload(entries: targets, toLocalDirectory: url.path, isQuickDownload: false)
    }

    private func startDownload(entries targets: [FileEntry], toLocalDirectory localDir: String, isQuickDownload: Bool) {
        guard let backend = currentRemoteBackend(), !targets.isEmpty else { return }
        let fm = FileManager.default
        let conflicts = targets.map(\.name).filter { name in
            let targetPath = URL(fileURLWithPath: localDir, isDirectory: true).appendingPathComponent(name).path
            return fm.fileExists(atPath: targetPath)
        }
        if !conflicts.isEmpty {
            let sample = conflicts.prefix(3).joined(separator: "、")
            let suffix = conflicts.count > 3 ? " 等 \(conflicts.count) 项" : ""
            pendingOverwrite = PendingOverwriteAction(
                title: "本地已存在同名项目",
                message: "「\(URL(fileURLWithPath: localDir).lastPathComponent)」中已存在：\(sample)\(suffix)。继续下载将覆盖本地同名文件，是否继续？"
            ) {
                enqueueDownloads(targets: targets, toLocalDirectory: localDir, backend: backend, isQuickDownload: isQuickDownload)
            }
        } else {
            enqueueDownloads(targets: targets, toLocalDirectory: localDir, backend: backend, isQuickDownload: isQuickDownload)
        }
    }

    private func enqueueDownloads(
        targets: [FileEntry],
        toLocalDirectory localDir: String,
        backend: RemoteSFTPBackend,
        isQuickDownload: Bool
    ) {
        let hostName = backend.host.name
        setNotice("已加入下载队列（\(targets.count) 项）")
        for entry in targets {
            let localURL = URL(fileURLWithPath: localDir, isDirectory: true).appendingPathComponent(entry.name)
            transferManager.enqueue(
                name: entry.name,
                direction: .download,
                hostName: hostName,
                localTargetPath: localURL.path,
                operation: { taskID, onProgress in
                    try await backend.downloadItem(
                        remoteEntry: entry,
                        toLocalDirectory: localDir,
                        taskID: taskID,
                        onProgress: onProgress
                    )
                },
                onCancel: { taskID in
                    backend.cancelTransfer(id: taskID)
                }
            ) { result in
                switch result {
                case .success:
                    let destLabel = isQuickDownload ? "下载文件夹" : URL(fileURLWithPath: localDir).lastPathComponent
                    setNotice("已下载 \(entry.name) 到 \(destLabel)", downloadedURL: localURL)
                case .failure(let error):
                    if (error as? FilePanelError) != .cancelled {
                        errorText = "下载 \(entry.name) 失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }
}

// MARK: - 行视图

private struct FileEntryRow: View {
    let entry: FileEntry
    let isRemote: Bool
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
    let onDownloadChooseDir: () -> Void
    let onQuickDownload: () -> Void
    let onDropInto: ([URL]) -> Void

    @State private var hovered = false
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.isDirectory ? "folder.fill" : (entry.isSymlink ? "link" : iconName))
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
                        rowActionButtons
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
                        rowActionButtons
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
        .modifier(ConditionalDraggable(isEnabled: !isRemote && !entry.isParentNavigationEntry, url: entry.url))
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
                if isRemote {
                    Button("下载到…") { onDownloadChooseDir() }
                    Button("快速下载到 Downloads") { onQuickDownload() }
                } else {
                    Button("在 Finder 中显示") { onRevealInFinder() }
                }
                Button("复制路径") { onCopyPath() }
                Divider()
                Button("重命名…") { onRename() }
                Button(isRemote ? "永久删除…" : "删除…", role: .destructive) { onDelete() }
            }
        }
    }

    @ViewBuilder
    private var rowActionButtons: some View {
        HStack(spacing: 4) {
            if !entry.isDirectory {
                PadIconButton(icon: "pencil", label: "快速编辑", size: 20, iconSize: 9) { onQuickLook() }
            }
            if isRemote {
                PadIconButton(icon: "arrow.down.circle", label: "下载到…", size: 20, iconSize: 9) { onDownloadChooseDir() }
            } else {
                PadIconButton(icon: "folder", label: "在 Finder 中显示", size: 20, iconSize: 9) { onRevealInFinder() }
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

/// 仅对可拖拽条目（本地且非 `..`）启用拖出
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
