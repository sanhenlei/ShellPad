import ShellPadCore
import SwiftUI

/// 主窗口：左侧资料库面板（命令/笔记）+ 右侧工作区（终端 + 可停靠文件面板）
struct MainWindowView: View {
    @StateObject private var terminal = TerminalController()
    @StateObject private var library = LibraryStore.shared
    @StateObject private var metrics = LocalMetricsCollector()
    @ObservedObject private var settings = ShellPadSettings.shared
    @State private var showInspector = false

    private let commandRunner = LocalCommandRunner()

    var body: some View {
        HSplitView {
            LibrarySidebarView(store: library) { command, executeNow in
                terminal.insertCommand(command, executeNow: executeNow)
            }
            .frame(minWidth: 220, idealWidth: 280)

            workspaceArea
                .frame(minWidth: 480, maxHeight: .infinity)
        }
        .onAppear { metrics.start() }
        .onDisappear { metrics.stop() }
        .sheet(isPresented: $showInspector) {
            ProcessInspectorView(runner: commandRunner, isPresented: $showInspector)
        }
    }

    // MARK: - 工作区（终端 + 可选停靠文件面板）

    @ViewBuilder
    private var workspaceArea: some View {
        let terminalArea = TerminalAreaView(controller: terminal) {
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
        FilePanelView()
    }
}

/// 终端区域：顶部状态条（指标胶囊 + shell 状态 + 文件面板 + 监视中心 + 重开）+ SwiftTerm 视图
struct TerminalAreaView: View {
    @ObservedObject var controller: TerminalController
    let onOpenInspector: () -> Void

    @ObservedObject private var settings = ShellPadSettings.shared
    @EnvironmentObject private var metrics: LocalMetricsCollector

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                MetricCapsuleView(historyStore: metrics.history, onOpenInspector: onOpenInspector)

                Spacer()

                Circle()
                    .fill(controller.shellExited ? Color.red : Color.green)
                    .frame(width: 7, height: 7)
                Text(controller.shellTitle)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                filePanelMenu

                PadIconButton(icon: "list.bullet.rectangle.portrait", label: "进程与服务监视中心 (⌘I)", size: 26, iconSize: 12) {
                    onOpenInspector()
                }
                .keyboardShortcut("i", modifiers: .command)

                PadIconButton(icon: "arrow.triangle.2.circlepath", label: "重开 Shell", size: 26, iconSize: 12) {
                    controller.restartShell()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .overlay(alignment: .bottom) { Divider() }

            TerminalHostView(controller: controller)
                .id(controller.sessionID)
        }
    }

    private var filePanelMenu: some View {
        Menu {
            Button {
                settings.filePanelVisible.toggle()
            } label: {
                if settings.filePanelVisible {
                    Label("隐藏文件面板", systemImage: "checkmark.rectangle")
                } else {
                    Text("显示文件面板")
                }
            }
            Divider()
            Text("停靠位置")
            ForEach([("bottom", "下方"), ("top", "上方"), ("left", "左侧"), ("right", "右侧")], id: \.0) { key, title in
                Button {
                    settings.filePanelPosition = key
                    settings.filePanelVisible = true
                } label: {
                    if settings.filePanelPosition == key {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        } label: {
            Image(systemName: "folder")
                .font(.system(size: 12))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(PadStyle.subtleSurface))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(PadStyle.border.opacity(0.5)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("文件面板")
    }
}
