import ShellPadCore
import SwiftUI

/// 终端区域：单行工具栏（标签页 + 文件面板/端口转发/监视中心/重开）+ 激活标签的终端视图（支持单窗格与四向分屏）
struct TerminalAreaView: View {
    @ObservedObject var store: TerminalTabStore
    var remoteHosts: [TunnelHostProfile] = []
    var activeTunnelCount: Int = 0
    var onOpenTunnels: () -> Void = {}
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
                TerminalTabContentView(tab: tab)
                    .id(tab.id)
            } else {
                Spacer()
            }
        }
        .background(PadStyle.surface)
    }

    // MARK: - 工具栏（标签页 + 功能按钮）

    private var tabBar: some View {
        HStack(spacing: 6) {
            tabScrollArea

            newTabMenu

            Divider()
                .frame(height: 16)

            splitToolbarMenu

            filePanelMenu

            tunnelToolbarButton

            PadIconButton(icon: "list.bullet.rectangle.portrait", label: "进程与服务监视中心 (⌘I)", size: 24, iconSize: 11) {
                onOpenInspector()
            }
            .keyboardShortcut("i", modifiers: .command)

            PadIconButton(icon: "arrow.triangle.2.circlepath", label: "重开当前激活终端 Shell", size: 24, iconSize: 11) {
                store.activeTab?.controller.restartShell()
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(PadStyle.elevatedSurface)
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: - 标签滚动区（溢出时左右箭头翻页，激活标签自动滚入可见区）

    private var tabScrollArea: some View {
        ScrollViewReader { proxy in
            GeometryReader { geo in
                HStack(spacing: 4) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(store.tabs) { tab in
                                TerminalTabButton(
                                    tab: tab,
                                    isActive: tab.id == store.activeTabID,
                                    canCloseOthers: store.tabs.count > 1,
                                    onSelect: {
                                        store.select(tab.id)
                                    },
                                    onDuplicate: {
                                        store.duplicate(tab)
                                    },
                                    onSplit: { direction in
                                        store.split(tab, direction: direction)
                                    },
                                    onClose: {
                                        if store.tabs.count == 1 {
                                            store.handleCloseCommand()
                                        } else {
                                            store.close(tab)
                                        }
                                    },
                                    onCloseOthers: {
                                        store.closeOthers(keeping: tab)
                                    }
                                )
                                .id(tab.id)
                                .background(TabFrameReporter(id: tab.id))
                            }
                        }
                        .padding(.leading, 4)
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
        .frame(height: 26)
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

    private var newTabMenu: some View {
        Menu {
            Button {
                store.newTab()
            } label: {
                Label("本机终端", systemImage: "terminal")
            }

            Divider()

            if remoteHosts.isEmpty {
                Button {
                    onOpenTunnels()
                } label: {
                    Label("添加远程服务器…", systemImage: "plus.circle")
                }
            } else {
                Text("远程服务器")
                ForEach(remoteHosts) { host in
                    Button {
                        store.newRemoteTab(host: host)
                    } label: {
                        Label(
                            "\(host.name) (\(host.displayEndpoint))",
                            systemImage: host.source == .sshConfig ? "doc.text" : "server.rack"
                        )
                    }
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PadStyle.secondary)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(PadStyle.subtleSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(PadStyle.border.opacity(0.45), lineWidth: 0.75)
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("新建终端标签（本机终端 / 远程服务器）")
    }

    private var splitToolbarMenu: some View {
        Menu {
            ForEach(TerminalSplitDirection.allCases) { direction in
                Button {
                    if let tab = store.activeTab {
                        store.split(tab, direction: direction)
                    }
                } label: {
                    Label("向\(direction.rawValue)拆分", systemImage: direction.iconName)
                }
            }
            if let tab = store.activeTab, tab.isSplit {
                Divider()
                Button(role: .destructive) {
                    tab.closeSecondaryPane()
                } label: {
                    Label("取消拆分（关闭副窗格）", systemImage: "rectangle")
                }
            }
        } label: {
            Image(systemName: (store.activeTab?.isSplit == true) ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                .font(.system(size: 11))
                .foregroundStyle((store.activeTab?.isSplit == true) ? PadStyle.accent : PadStyle.secondary)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill((store.activeTab?.isSplit == true) ? PadStyle.accent.opacity(0.14) : PadStyle.subtleSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke((store.activeTab?.isSplit == true) ? PadStyle.accent.opacity(0.45) : PadStyle.border.opacity(0.45), lineWidth: 0.75)
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("拆分当前终端窗口")
    }

    private var filePanelMenu: some View {
        PadIconButton(
            icon: settings.filePanelVisible ? "folder.fill" : "folder",
            label: settings.filePanelVisible ? "隐藏文件面板 (⌘\\)" : "显示文件面板 (⌘\\)",
            size: 24,
            iconSize: 11,
            isActive: settings.filePanelVisible
        ) {
            settings.filePanelVisible.toggle()
        }
    }

    private var tunnelToolbarButton: some View {
        PadIconButton(
            icon: "arrow.triangle.swap",
            label: activeTunnelCount > 0 ? "SSH 端口转发（\(activeTunnelCount) 条运行中 · ⇧⌘F）" : "SSH 端口转发 (⇧⌘F)",
            size: 24,
            iconSize: 11,
            isActive: activeTunnelCount > 0
        ) {
            onOpenTunnels()
        }
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .overlay(alignment: .topTrailing) {
            if activeTunnelCount > 0 {
                Text("\(activeTunnelCount)")
                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3.5)
                    .padding(.vertical, 0.5)
                    .background(PadStyle.success, in: Capsule())
                    .offset(x: 4, y: -4)
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - 标签页内容视图（支持单窗格与四向分屏）

private struct TerminalTabContentView: View {
    @ObservedObject var tab: TerminalTab

    var body: some View {
        if let direction = tab.splitDirection, let secondary = tab.secondaryController {
            if direction.isHorizontal {
                HSplitView {
                    if direction.placesSecondaryFirst {
                        paneView(controller: secondary, isFocused: !tab.isPrimaryFocused, isPrimary: false)
                        paneView(controller: tab.primaryController, isFocused: tab.isPrimaryFocused, isPrimary: true)
                    } else {
                        paneView(controller: tab.primaryController, isFocused: tab.isPrimaryFocused, isPrimary: true)
                        paneView(controller: secondary, isFocused: !tab.isPrimaryFocused, isPrimary: false)
                    }
                }
            } else {
                VSplitView {
                    if direction.placesSecondaryFirst {
                        paneView(controller: secondary, isFocused: !tab.isPrimaryFocused, isPrimary: false)
                        paneView(controller: tab.primaryController, isFocused: tab.isPrimaryFocused, isPrimary: true)
                    } else {
                        paneView(controller: tab.primaryController, isFocused: tab.isPrimaryFocused, isPrimary: true)
                        paneView(controller: secondary, isFocused: !tab.isPrimaryFocused, isPrimary: false)
                    }
                }
            }
        } else {
            TerminalPaneContent(controller: tab.primaryController)
        }
    }

    private func paneView(controller: TerminalController, isFocused: Bool, isPrimary: Bool) -> some View {
        VStack(spacing: 0) {
            SplitPaneHeaderBar(
                controller: controller,
                isFocused: isFocused,
                onActivate: {
                    tab.isPrimaryFocused = isPrimary
                },
                onClosePane: {
                    tab.closeSplitPane(isPrimary: isPrimary)
                }
            )
            TerminalPaneContent(controller: controller)
        }
        .frame(minWidth: 160, minHeight: 100)
        .overlay {
            RoundedRectangle(cornerRadius: 0)
                .stroke(isFocused ? PadStyle.accent.opacity(0.55) : Color.clear, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }
}

/// 单个终端窗格内容：在远程 SSH 断连或重连倒计时期间，于顶部展示操作提示条；支持右上角悬浮查找栏
private struct TerminalPaneContent: View {
    @ObservedObject var controller: TerminalController

    var body: some View {
        VStack(spacing: 0) {
            if controller.isRemote {
                RemoteDisconnectBannerView(controller: controller)
            }
            ZStack(alignment: .topTrailing) {
                TerminalHostView(controller: controller)
                    .id(controller.sessionID)
                if controller.isSearchPresented {
                    TerminalSearchBarView(controller: controller)
                        .padding(.top, 8)
                        .padding(.trailing, 14)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }
}

private struct RemoteDisconnectBannerView: View {
    @ObservedObject var controller: TerminalController

    var body: some View {
        switch controller.remoteConnectionState {
        case .connected, .dismissed:
            EmptyView()

        case .reconnecting(let attempt, let maxAttempts, let secondsRemaining, let exitCode):
            bannerContainer(accent: PadStyle.warning) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                Text(reconnectingMessage(attempt: attempt, maxAttempts: maxAttempts, seconds: secondsRemaining, exitCode: exitCode))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PadStyle.primary)
                    .lineLimit(1)
                Spacer()
                Button("立即重连") {
                    controller.reconnectNow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("取消") {
                    controller.cancelReconnect()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

        case .disconnected(let exitCode, let exhausted):
            bannerContainer(accent: (exitCode == 0) ? PadStyle.secondary : PadStyle.error) {
                Image(systemName: (exitCode == 0) ? "info.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle((exitCode == 0) ? PadStyle.secondary : PadStyle.error)
                Text(disconnectedMessage(exitCode: exitCode, exhausted: exhausted))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PadStyle.primary)
                    .lineLimit(1)
                Spacer()
                Button("重新连接") {
                    controller.reconnectNow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("关闭") {
                    controller.dismissDisconnectBanner()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private func bannerContainer<Content: View>(accent: Color, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            content()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(accent.opacity(0.10))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func reconnectingMessage(attempt: Int, maxAttempts: Int, seconds: Int, exitCode: Int32?) -> String {
        let reason = exitCode.map { "连接已断开 (exit \($0))" } ?? "连接已断开"
        return "\(reason)，\(seconds) 秒后自动重连（第 \(attempt)/\(maxAttempts) 次）…"
    }

    private func disconnectedMessage(exitCode: Int32?, exhausted: Bool) -> String {
        if exitCode == 0 {
            return "远程 SSH 会话已正常退出"
        }
        if exhausted {
            return "自动重连已达上限（\(TerminalController.maxAutoReconnectAttempts) 次），请检查网络或认证配置"
        }
        if let exitCode {
            return "远程 SSH 连接已断开 (exit \(exitCode))"
        }
        return "远程 SSH 连接已断开"
    }
}

/// 分屏模式下的轻量窗格标题栏（指示当前焦点窗格、路径并提供单窗格关闭按钮）
private struct SplitPaneHeaderBar: View {
    @ObservedObject var controller: TerminalController
    let isFocused: Bool
    let onActivate: () -> Void
    let onClosePane: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isFocused ? PadStyle.accent : PadStyle.secondary.opacity(0.4))
                .frame(width: 6, height: 6)
            Text(controller.tabTitle)
                .font(.system(size: 10.5, weight: isFocused ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(isFocused ? PadStyle.primary : PadStyle.secondary)
                .lineLimit(1)
            if isFocused {
                Text("当前焦点")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(PadStyle.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(PadStyle.accent.opacity(0.12), in: Capsule())
            }
            Spacer()
            Button {
                onClosePane()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(PadStyle.secondary)
                    .frame(width: 18, height: 18)
                    .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("关闭此分屏窗格")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(isFocused ? PadStyle.accent.opacity(0.06) : PadStyle.subtleSurface.opacity(0.6))
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(Rectangle())
        .onTapGesture { onActivate() }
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
    @ObservedObject var tab: TerminalTab
    @ObservedObject private var activeController: TerminalController
    let isActive: Bool
    let canCloseOthers: Bool
    let onSelect: () -> Void
    let onDuplicate: () -> Void
    let onSplit: (TerminalSplitDirection) -> Void
    let onClose: () -> Void
    let onCloseOthers: () -> Void

    @State private var hovering = false

    init(
        tab: TerminalTab,
        isActive: Bool,
        canCloseOthers: Bool,
        onSelect: @escaping () -> Void,
        onDuplicate: @escaping () -> Void,
        onSplit: @escaping (TerminalSplitDirection) -> Void,
        onClose: @escaping () -> Void,
        onCloseOthers: @escaping () -> Void
    ) {
        self.tab = tab
        self.activeController = tab.controller
        self.isActive = isActive
        self.canCloseOthers = canCloseOthers
        self.onSelect = onSelect
        self.onDuplicate = onDuplicate
        self.onSplit = onSplit
        self.onClose = onClose
        self.onCloseOthers = onCloseOthers
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(activeController.shellExited ? PadStyle.error : PadStyle.success)
                .frame(width: 6, height: 6)
            if activeController.isRemote {
                Image(systemName: "server.rack")
                    .font(.system(size: 9))
                    .foregroundStyle(isActive ? PadStyle.accent : PadStyle.secondary)
            }
            if tab.isSplit {
                Image(systemName: "rectangle.split.2x1.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(isActive ? PadStyle.accent : PadStyle.secondary)
            }
            Text(activeController.tabTitle)
                .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? PadStyle.primary : PadStyle.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 185)
            if hovering || isActive {
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(PadStyle.secondary)
                        .frame(width: 14, height: 14)
                        .background(PadStyle.primary.opacity(hovering ? 0.08 : 0.0), in: Circle())
                }
                .buttonStyle(.plain)
                .help("关闭标签页 (⌘W)")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    isActive
                        ? PadStyle.accent.opacity(0.14)
                        : (hovering ? PadStyle.primary.opacity(0.06) : PadStyle.subtleSurface.opacity(0.6))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(
                    isActive ? PadStyle.accent.opacity(0.55) : PadStyle.border.opacity(hovering ? 0.6 : 0.35),
                    lineWidth: isActive ? 1.0 : 0.75
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .onHover { hovering in
            withAnimation(PadStyle.hoverTransition) { self.hovering = hovering }
        }
        .contextMenu {
            Button {
                onDuplicate()
            } label: {
                Label("复制会话", systemImage: "plus.square.on.square")
            }

            Menu("拆分窗口") {
                ForEach(TerminalSplitDirection.allCases) { direction in
                    Button {
                        onSplit(direction)
                    } label: {
                        Label("向\(direction.rawValue)拆分", systemImage: direction.iconName)
                    }
                }
                if tab.isSplit {
                    Divider()
                    Button(role: .destructive) {
                        tab.closeSecondaryPane()
                    } label: {
                        Label("取消拆分", systemImage: "rectangle")
                    }
                }
            }

            Divider()

            Button(role: .destructive) {
                onClose()
            } label: {
                Label("关闭当前页签", systemImage: "xmark")
            }

            Button(role: .destructive) {
                onCloseOthers()
            } label: {
                Label("关闭其他页签", systemImage: "xmark.square")
            }
            .disabled(!canCloseOthers)
        }
    }
}
