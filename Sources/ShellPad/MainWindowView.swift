import AppKit
import ShellPadCore
import SwiftUI

/// 主窗口：左侧资料库面板（固定宽度，可拖拽调整）+ 右侧工作区（终端标签 + 可停靠文件面板）
struct MainWindowView: View {
    @StateObject private var tabStore = TerminalTabStore()
    @StateObject private var library = LibraryStore.shared
    @StateObject private var metrics = LocalMetricsCollector()
    @ObservedObject private var settings = ShellPadSettings.shared
    @State private var showInspector = false

    private let commandRunner = LocalCommandRunner()

    var body: some View {
        HStack(spacing: 0) {
            LibrarySidebarView(store: library) { command, executeNow in
                tabStore.activeTab?.controller.insertCommand(command, executeNow: executeNow)
            }
            .frame(width: settings.sidebarWidth)

            SidebarResizeHandle(width: $settings.sidebarWidth)

            workspaceArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { metrics.start() }
        .onDisappear { metrics.stop() }
        .sheet(isPresented: $showInspector) {
            ProcessInspectorView(runner: commandRunner, isPresented: $showInspector)
        }
    }

    // MARK: - 工作区（终端标签 + 可选停靠文件面板）

    @ViewBuilder
    private var workspaceArea: some View {
        let terminalArea = TerminalAreaView(store: tabStore) {
            showInspector = true
        }
        .environmentObject(metrics)

        if settings.filePanelVisible {
            switch settings.filePanelPosition {
            case "top":
                VSplitView {
                    filePanel.frame(minHeight: 160, idealHeight: 240)
                    terminalArea
                }
            case "left":
                HSplitView {
                    filePanel.frame(minWidth: 280, idealWidth: 360)
                    terminalArea
                }
            case "right":
                HSplitView {
                    terminalArea
                    filePanel.frame(minWidth: 280, idealWidth: 360)
                }
            default: // bottom
                VSplitView {
                    terminalArea
                    filePanel.frame(minHeight: 160, idealHeight: 240)
                }
            }
        } else {
            terminalArea
        }
    }

    private var filePanel: some View {
        FilePanelView { path in
            // 当前激活终端页签执行 cd（Ctrl+U 清行由 insertCommand 处理）
            guard let controller = tabStore.activeTab?.controller else { return }
            let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            controller.insertCommand("cd \(quoted)", executeNow: true)
        }
    }
}

/// 侧栏与工作区之间的拖拽调宽手柄（悬停显示左右箭头光标）
struct SidebarResizeHandle: View {
    @Binding var width: Double

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 6)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        width = width + value.translation.width
                    }
            )
            .overlay(alignment: .leading) {
                Divider()
            }
    }
}
