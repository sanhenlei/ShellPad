import AppKit
import ShellPadCore
import SwiftUI

/// 主窗口：左侧资料库面板（固定宽度，可拖拽调整）+ 右侧工作区（终端标签 + 可停靠文件面板）
struct MainWindowView: View {
    @ObservedObject var tabStore: TerminalTabStore
    @StateObject private var library = LibraryStore.shared
    @ObservedObject private var tunnelManager = SSHTunnelManager.shared
    @ObservedObject private var updater = AppUpdater.shared
    @ObservedObject private var settings = ShellPadSettings.shared
    @State private var showInspector = false
    @State private var showTunnels = false
    @State private var previewingNote: LibraryFile?
    /// 本次文件面板开启期间各终端会话正在浏览的目录（按 sessionID 隔离，切页签与切停靠位置均保留，关闭面板后清空）
    @State private var filePanelLocalPaths: [UUID: String] = [:]
    @State private var filePanelRemotePaths: [UUID: String] = [:]
    /// 记录在面板开启期间手动切回本地浏览的远程会话
    @State private var filePanelForceLocalSessions: Set<UUID> = []

    private let commandRunner = LocalCommandRunner()

    init(tabStore: TerminalTabStore) {
        self.tabStore = tabStore
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarContainer
                .frame(width: settings.sidebarWidth)

            SidebarResizeHandle(width: $settings.sidebarWidth)

            workspaceArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $showInspector) {
            ProcessInspectorView(runner: commandRunner, isPresented: $showInspector)
        }
        .sheet(isPresented: $showTunnels) {
            TunnelManagerSheet(isPresented: $showTunnels)
        }
        .sheet(isPresented: $updater.isSheetPresented) {
            UpdateSheet()
        }
        .onAppear {
            AppUpdater.shared.checkOnLaunchIfNeeded()
        }
        .onChange(of: settings.filePanelVisible) { _, visible in
            if !visible {
                filePanelLocalPaths.removeAll()
                filePanelRemotePaths.removeAll()
                filePanelForceLocalSessions.removeAll()
            }
        }
        .onChange(of: library.notes) { _, notes in
            if let current = previewingNote,
               !notes.contains(where: { $0.url == current.url }),
               !FileManager.default.fileExists(atPath: current.url.path) {
                previewingNote = nil
            }
        }
        .alert("退出 ShellPad？", isPresented: $tabStore.showQuitConfirmation) {
            Button("退出程序", role: .destructive) {
                SSHTunnelManager.shared.stopAll()
                for tab in tabStore.tabs {
                    tab.shutdownAllSessions()
                }
                NSApp.terminate(nil)
            }
            Button("取消", role: .cancel) {
                tabStore.showQuitConfirmation = false
            }
        } message: {
            Text("当前仅剩最后一个终端页签，是否要退出程序？")
        }
    }

    // MARK: - 左侧资料库容器（监听当前焦点终端是否为远程 SSH，自动控制「路径」页签显隐）

    @ViewBuilder
    private var sidebarContainer: some View {
        if let activeTab = tabStore.activeTab {
            ActiveLibrarySidebarBridge(
                tab: activeTab,
                library: library,
                previewingNote: $previewingNote,
                onOpenDirectoryInNewTab: { path in
                    tabStore.newTab(initialWorkingDirectory: path)
                }
            )
        } else {
            LibrarySidebarView(
                store: library,
                isRemoteSession: false,
                previewingNoteURL: previewingNote?.url,
                onPreviewNote: { togglePreviewNote($0) },
                onNoteSaved: { original, saved in
                    if previewingNote?.url == original.url {
                        previewingNote = saved
                    }
                },
                onOpenDirectoryInNewTab: { path in
                    tabStore.newTab(initialWorkingDirectory: path)
                }
            ) { command, executeNow in
                tabStore.activeTab?.controller.insertCommand(command, executeNow: executeNow)
            }
        }
    }

    private func togglePreviewNote(_ file: LibraryFile) {
        if previewingNote?.url == file.url {
            previewingNote = nil
        } else {
            previewingNote = file
        }
    }

    // MARK: - 工作区（终端标签 + 可选停靠文件面板）

    @ViewBuilder
    private var workspaceArea: some View {
        let terminalArea = TerminalAreaView(
            store: tabStore,
            remoteHosts: tunnelManager.hosts,
            activeTunnelCount: tunnelManager.runningTunnelCount,
            onOpenTunnels: { showTunnels = true },
            onOpenInspector: { showInspector = true }
        )

        let terminalWithPreview = HStack(spacing: 0) {
            terminalArea
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            if let note = previewingNote {
                SidebarResizeHandle(width: $settings.notePreviewWidth, inverted: true)
                NotePreviewPanelView(
                    store: library,
                    file: note,
                    onEdit: { target in
                        EditorWindow.present(title: "编辑笔记", minSize: CGSize(width: 780, height: 520)) {
                            NoteEditorSheet(
                                store: library,
                                file: target,
                                onDone: {},
                                onSaved: { saved in
                                    if previewingNote?.url == target.url {
                                        previewingNote = saved
                                    }
                                }
                            )
                        }
                    },
                    onClose: {
                        previewingNote = nil
                    }
                )
                .frame(width: settings.notePreviewWidth)
            }
        }

        if settings.filePanelVisible {
            switch settings.filePanelPosition {
            case "top":
                VSplitView {
                    filePanel.frame(minHeight: 160, idealHeight: 240)
                    terminalWithPreview
                }
            case "left":
                HSplitView {
                    filePanel.frame(minWidth: 280, idealWidth: 360)
                    terminalWithPreview
                }
            case "right":
                HSplitView {
                    terminalWithPreview
                    filePanel.frame(minWidth: 280, idealWidth: 360)
                }
            default: // bottom
                VSplitView {
                    terminalWithPreview
                    filePanel.frame(minHeight: 160, idealHeight: 240)
                }
            }
        } else {
            terminalWithPreview
        }
    }

    private var filePanel: some View {
        Group {
            if let activeTab = tabStore.activeTab {
                ActiveFilePanelBridge(
                    tab: activeTab,
                    filePanelLocalPaths: $filePanelLocalPaths,
                    filePanelRemotePaths: $filePanelRemotePaths,
                    filePanelForceLocalSessions: $filePanelForceLocalSessions
                )
            } else {
                FilePanelView(onOpenInTerminal: { _ in })
            }
        }
    }
}

/// 监听当前激活页签及其分屏焦点窗格，将远程会话状态实时同步给左侧资料库
private struct ActiveLibrarySidebarBridge: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject var library: LibraryStore
    @Binding var previewingNote: LibraryFile?
    let onOpenDirectoryInNewTab: (String) -> Void

    var body: some View {
        let controller = tab.controller
        LibrarySidebarView(
            store: library,
            isRemoteSession: controller.isRemote,
            previewingNoteURL: previewingNote?.url,
            onPreviewNote: { file in
                if previewingNote?.url == file.url {
                    previewingNote = nil
                } else {
                    previewingNote = file
                }
            },
            onNoteSaved: { original, saved in
                if previewingNote?.url == original.url {
                    previewingNote = saved
                }
            },
            onOpenDirectoryInTerminal: { path in
                guard !controller.isRemote else { return }
                controller.insertCommand(FavoriteDirectoriesStore.cdCommand(for: path), executeNow: true)
            },
            onOpenDirectoryInNewTab: onOpenDirectoryInNewTab
        ) { command, executeNow in
            controller.insertCommand(command, executeNow: executeNow)
        }
    }
}

/// 监听当前激活页签及其焦点窗格控制器，确保分屏切焦点或 SSH socket 就绪时文件面板即时同步
private struct ActiveFilePanelBridge: View {
    @ObservedObject var tab: TerminalTab
    @Binding var filePanelLocalPaths: [UUID: String]
    @Binding var filePanelRemotePaths: [UUID: String]
    @Binding var filePanelForceLocalSessions: Set<UUID>

    var body: some View {
        ActiveControllerFilePanelBridge(
            controller: tab.controller,
            filePanelLocalPaths: $filePanelLocalPaths,
            filePanelRemotePaths: $filePanelRemotePaths,
            filePanelForceLocalSessions: $filePanelForceLocalSessions
        )
    }
}

private struct ActiveControllerFilePanelBridge: View {
    @ObservedObject var controller: TerminalController
    @ObservedObject private var settings = ShellPadSettings.shared
    @Binding var filePanelLocalPaths: [UUID: String]
    @Binding var filePanelRemotePaths: [UUID: String]
    @Binding var filePanelForceLocalSessions: Set<UUID>

    var body: some View {
        let sessionKey = controller.sessionID
        let remoteHost = controller.remoteHost
        let isForceLocal = filePanelForceLocalSessions.contains(sessionKey)
        let localInitial = filePanelLocalPaths[sessionKey]
            ?? (remoteHost == nil ? controller.resolvedWorkingDirectory : settings.filePanelLastPath)
        let remoteInitial = filePanelRemotePaths[sessionKey] ?? controller.resolvedRemoteWorkingDirectory

        FilePanelView(
            sessionKey: sessionKey,
            remoteHost: remoteHost,
            controlSocketPath: controller.controlSocketPath,
            forceLocal: isForceLocal,
            onForceLocalChanged: { useLocal in
                if useLocal {
                    filePanelForceLocalSessions.insert(sessionKey)
                } else {
                    filePanelForceLocalSessions.remove(sessionKey)
                }
            },
            initialPath: localInitial,
            remoteInitialPath: remoteInitial,
            onPathChanged: { newPath, isRemotePath in
                if isRemotePath {
                    filePanelRemotePaths[sessionKey] = newPath
                } else {
                    filePanelLocalPaths[sessionKey] = newPath
                }
            }
        ) { path in
            let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            controller.insertCommand("cd \(quoted)", executeNow: true)
        }
    }
}

/// 侧栏/右侧面板与工作区之间的拖拽调宽手柄（悬停显示左右箭头光标与高亮分割线）
struct SidebarResizeHandle: View {
    @Binding var width: Double
    var inverted: Bool = false
    @State private var dragStartWidth: Double?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 6)
            .contentShape(Rectangle())
            .onHover { isHovering in
                hovering = isHovering
                if isHovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if dragStartWidth == nil {
                            dragStartWidth = width
                        }
                        if let start = dragStartWidth {
                            width = inverted
                                ? start - value.translation.width
                                : start + value.translation.width
                        }
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                    }
            )
            .overlay(alignment: inverted ? .trailing : .leading) {
                Rectangle()
                    .fill(hovering || dragStartWidth != nil ? PadStyle.accent.opacity(0.6) : PadStyle.border)
                    .frame(width: hovering || dragStartWidth != nil ? 1.5 : 1)
            }
    }
}
