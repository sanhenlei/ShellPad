import ShellPadCore
import SwiftUI

/// 终端区域：标签页栏 + 状态栏 + 激活标签的终端视图
struct TerminalAreaView: View {
    @ObservedObject var store: TerminalTabStore
    let onOpenInspector: () -> Void

    @ObservedObject private var settings = ShellPadSettings.shared
    @EnvironmentObject private var metrics: LocalMetricsCollector

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            statusBar
            if let tab = store.activeTab {
                TerminalHostView(tab: tab)
                    .id(tab.controller.sessionID)
            } else {
                Spacer()
            }
        }
    }

    // MARK: - 标签页栏

    private var tabBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(store.tabs) { tab in
                        TerminalTabButton(
                            controller: tab.controller,
                            isActive: tab.id == store.activeTabID
                        ) {
                            store.select(tab.id)
                        } onClose: {
                            store.close(tab)
                        }
                    }
                }
                .padding(.horizontal, 8)
            }

            PadIconButton(icon: "plus", label: "新建终端标签 (⌘T)", size: 22, iconSize: 10) {
                store.newTab()
            }
            .keyboardShortcut("t", modifiers: .command)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .background(PadStyle.subtleSurface.opacity(0.5))
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: - 状态栏

    private var statusBar: some View {
        HStack(spacing: 10) {
            MetricCapsuleView(historyStore: metrics.history, onOpenInspector: onOpenInspector)

            Spacer()

            if let controller = store.activeTab?.controller {
                ActiveShellStatus(controller: controller)
            }

            filePanelMenu

            PadIconButton(icon: "list.bullet.rectangle.portrait", label: "进程与服务监视中心 (⌘I)", size: 26, iconSize: 12) {
                onOpenInspector()
            }
            .keyboardShortcut("i", modifiers: .command)

            PadIconButton(icon: "arrow.triangle.2.circlepath", label: "重开当前 Shell", size: 26, iconSize: 12) {
                store.activeTab?.controller.restartShell()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Divider() }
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

// MARK: - 标签按钮

private struct TerminalTabButton: View {
    @ObservedObject var controller: TerminalController
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(controller.shellExited ? Color.red : Color.green)
                .frame(width: 6, height: 6)
            Text(controller.shellTitle)
                .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 120)
            if hovering || isActive {
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(PadStyle.secondary)
                }
                .buttonStyle(.plain)
                .help("关闭标签页")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isActive ? PadStyle.primary.opacity(0.10) : (hovering ? PadStyle.primary.opacity(0.05) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isActive ? PadStyle.accent.opacity(0.45) : PadStyle.border.opacity(0.4), lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("关闭标签页", role: .destructive) { onClose() }
        }
    }
}

// MARK: - 激活 shell 状态

private struct ActiveShellStatus: View {
    @ObservedObject var controller: TerminalController

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(controller.shellExited ? Color.red : Color.green)
                .frame(width: 7, height: 7)
            Text(controller.shellTitle)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}
