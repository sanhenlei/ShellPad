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
    /// 本次文件面板开启期间正在浏览的目录（切换停靠位置时保留，关闭面板后清空以便下次按当前终端目录打开）
    @State private var filePanelSessionPath: String?

    private let commandRunner = LocalCommandRunner()

    init(tabStore: TerminalTabStore) {
        self.tabStore = tabStore
    }

    var body: some View {
        HStack(spacing: 0) {
            LibrarySidebarView(
                store: library,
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
                }
            ) { command, executeNow in
                tabStore.activeTab?.controller.insertCommand(command, executeNow: executeNow)
            }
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
                filePanelSessionPath = nil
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
        let terminalPath = tabStore.activeTab?.controller.resolvedWorkingDirectory ?? NSHomeDirectory()
        return FilePanelView(
            initialPath: filePanelSessionPath ?? terminalPath,
            onPathChanged: { newPath in
                filePanelSessionPath = newPath
            }
        ) { path in
            // 当前激活终端页签（或当前激活分屏窗格）执行 cd（Ctrl+U 清行由 insertCommand 处理）
            guard let controller = tabStore.activeTab?.controller else { return }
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
