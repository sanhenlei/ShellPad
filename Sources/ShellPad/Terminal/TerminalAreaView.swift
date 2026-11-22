import ShellPadCore
import SwiftUI

/// 终端区域：单行工具栏（标签页 + 文件面板/监视中心/重开）+ 激活标签的终端视图
struct TerminalAreaView: View {
    @ObservedObject var store: TerminalTabStore
    let onOpenInspector: () -> Void

    @ObservedObject private var settings = ShellPadSettings.shared

    /// 各标签在滚动区坐标系中的帧（用于判断可见性与溢出方向）
    @State private var tabFrames: [UUID: CGRect] = [:]
    /// 滚动区可视宽度
    @State private var viewportWidth: CGFloat = 0
    /// 待消费的“滚动到激活标签”请求（等帧数据上报后执行）
    @State private var pendingAutoScroll = false

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            if let tab = store.activeTab {
                TerminalHostView(tab: tab)
                    .id(tab.controller.sessionID)
            } else {
                Spacer()
            }
        }
    }

    // MARK: - 工具栏（标签页 + 功能按钮）

    private var tabBar: some View {
        HStack(spacing: 6) {
            tabScrollArea

            PadIconButton(icon: "plus", label: "新建终端标签 (⌘T)", size: 24, iconSize: 11) {
                store.newTab()
            }
            .keyboardShortcut("t", modifiers: .command)

            Divider()
                .frame(height: 16)

            filePanelMenu

            PadIconButton(icon: "list.bullet.rectangle.portrait", label: "进程与服务监视中心 (⌘I)", size: 24, iconSize: 11) {
                onOpenInspector()
            }
            .keyboardShortcut("i", modifiers: .command)

            PadIconButton(icon: "arrow.triangle.2.circlepath", label: "重开当前 Shell", size: 24, iconSize: 11) {
                store.activeTab?.controller.restartShell()
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(PadStyle.subtleSurface.opacity(0.5))
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: - 标签滚动区（溢出时左右箭头翻页，激活标签自动滚入可见区）

    private var tabScrollArea: some View {
        ScrollViewReader { proxy in
            GeometryReader { geo in
                HStack(spacing: 4) {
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
                                .id(tab.id)
                                .background(TabFrameReporter(id: tab.id))
                            }
                        }
                        .padding(.leading, 8)
                        .padding(.trailing, 4)
                    }
                    .coordinateSpace(name: "tabbar")
                    .onAppear {
                        viewportWidth = geo.size.width
                        pendingAutoScroll = true
                        consumeAutoScroll(proxy)
                    }
                    .onChange(of: geo.size.width) { _, width in
                        viewportWidth = width
                        consumeAutoScroll(proxy)
                    }
                    .onChange(of: store.activeTabID) { _, _ in
                        pendingAutoScroll = true
                        // 等本轮布局的帧数据上报后再消费
                        DispatchQueue.main.async { consumeAutoScroll(proxy) }
                    }
                    .onPreferenceChange(TabFramePreferenceKey.self) { frames in
                        tabFrames = frames
                        if pendingAutoScroll { consumeAutoScroll(proxy) }
                    }

                    if overflowLeft {
                        PadIconButton(icon: "chevron.left", label: "向左查看标签", size: 20, iconSize: 8) {
                            scrollOverflow(proxy, forward: false)
                        }
                    }
                    if overflowRight {
                        PadIconButton(icon: "chevron.right", label: "向右查看标签", size: 20, iconSize: 8) {
                            scrollOverflow(proxy, forward: true)
                        }
                    }
                }
            }
        }
        .frame(height: 24)
    }

    private var overflowLeft: Bool {
        tabFrames.values.contains { $0.minX < -0.5 }
    }

    private var overflowRight: Bool {
        viewportWidth > 0 && tabFrames.values.contains { $0.maxX > viewportWidth + 0.5 }
    }

    /// 激活标签未完全可见时最小滚动（右溢出贴右缘、左溢出贴左缘），已可见则不动
    private func consumeAutoScroll(_ proxy: ScrollViewProxy) {
        guard pendingAutoScroll, viewportWidth > 0,
              let id = store.activeTabID,
              let frame = tabFrames[id] else { return }
        pendingAutoScroll = false
        if frame.maxX > viewportWidth - 4 {
            withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .trailing) }
        } else if frame.minX < 4 {
            withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .leading) }
        }
    }

    /// 溢出箭头：滚到第一个未完全可见的标签（向前）/最后一个被截断的标签（向后）
    private func scrollOverflow(_ proxy: ScrollViewProxy, forward: Bool) {
        if forward {
            let target = store.tabs.first { tab in
                guard let frame = tabFrames[tab.id] else { return false }
                return frame.maxX > viewportWidth - 0.5
            }
            if let target {
                withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(target.id, anchor: .trailing) }
            }
        } else {
            let target = store.tabs.last { tab in
                guard let frame = tabFrames[tab.id] else { return false }
                return frame.minX < 0.5
            }
            if let target {
                withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(target.id, anchor: .leading) }
            }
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
                .font(.system(size: 11))
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(PadStyle.subtleSurface))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(PadStyle.border.opacity(0.5)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("文件面板")
    }
}

// MARK: - 标签帧上报

/// 汇总各标签在 "tabbar" 坐标系中的帧，供可见性/溢出判断
private struct TabFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

private struct TabFrameReporter: View {
    let id: UUID

    var body: some View {
        GeometryReader { geo in
            Color.clear.preference(
                key: TabFramePreferenceKey.self,
                value: [id: geo.frame(in: .named("tabbar"))]
            )
        }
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
            Text(controller.tabTitle)
                .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 180)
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
