import AppKit
import ShellPadCore
import SwiftUI

/// SSH 端口转发与远程服务器管理弹窗
struct TunnelManagerSheet: View {
    @Binding var isPresented: Bool
    @ObservedObject private var tunnelManager = SSHTunnelManager.shared

    @State private var activeTab: ManagerTab = .hosts
    @State private var tunnelSheetMode: TunnelSheetMode?
    @State private var hostSheetMode: HostSheetMode?
    @State private var diagnosticTunnel: SSHTunnel?
    @State private var logViewerTunnel: SSHTunnel?
    @State private var passwordPromptTarget: PasswordPromptTarget?
    @State private var pendingForceDeleteHost: (host: TunnelHostProfile, linkedCount: Int)?

    @State private var sshConfigHosts: [SSHConfigHost] = []
    @State private var hostTestResults: [UUID: HostTestStatus] = [:]
    @State private var errorMessage: String?
    @State private var statusFeedback: String?

    enum TunnelSheetMode: Identifiable {
        case add
        case edit(SSHTunnel)

        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let tunnel): return "edit:\(tunnel.id.uuidString)"
            }
        }
    }

    enum HostSheetMode: Identifiable {
        case add
        case edit(TunnelHostProfile)

        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let host): return "edit:\(host.id.uuidString)"
            }
        }
    }

    enum ManagerTab: String, CaseIterable, Identifiable {
        case hosts = "远程服务器"
        case tunnels = "隧道列表"
        var id: String { rawValue }
    }

    struct PasswordPromptTarget: Identifiable {
        let tunnel: SSHTunnel
        let host: TunnelHostProfile
        var id: UUID { tunnel.id }
    }

    enum HostTestStatus {
        case testing
        case success(String)
        case failure(String)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            toolbarRow
            Divider()

            if let errorMessage {
                errorBanner(errorMessage)
                Divider()
            }

            Group {
                switch activeTab {
                case .tunnels:
                    tunnelsContent
                case .hosts:
                    hostsContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footerBar
        }
        .frame(minWidth: 760, idealWidth: 840, maxWidth: .infinity, minHeight: 500, idealHeight: 560, maxHeight: .infinity)
        .background(PadStyle.surface)
        .onAppear {
            refreshSSHConfig()
        }
        .sheet(item: $tunnelSheetMode) { mode in
            let existing: SSHTunnel? = {
                if case .edit(let t) = mode { return t }
                return nil
            }()
            AddOrEditTunnelSheet(
                existingTunnel: existing,
                sshConfigHosts: sshConfigHosts,
                onSaved: {
                    tunnelSheetMode = nil
                    errorMessage = nil
                },
                onCancel: {
                    tunnelSheetMode = nil
                }
            )
        }
        .sheet(item: $hostSheetMode) { mode in
            let existing: TunnelHostProfile? = {
                if case .edit(let h) = mode { return h }
                return nil
            }()
            AddOrEditHostSheet(
                existingHost: existing,
                sshConfigHosts: sshConfigHosts,
                onSaved: { _ in
                    hostSheetMode = nil
                    errorMessage = nil
                },
                onCancel: {
                    hostSheetMode = nil
                }
            )
        }
        .sheet(item: $diagnosticTunnel) { tunnel in
            TunnelDiagnosticsSheet(
                tunnel: tunnel,
                host: tunnelManager.host(for: tunnel.hostId),
                tunnelManager: tunnelManager
            )
        }
        .sheet(item: $logViewerTunnel) { tunnel in
            TunnelLogViewerSheet(
                tunnel: tunnel,
                tunnelManager: tunnelManager
            )
        }
        .sheet(item: $passwordPromptTarget) { target in
            TunnelPasswordPromptSheet(
                tunnel: target.tunnel,
                host: target.host,
                initialPersist: tunnelManager.hasPersistedPassword(for: target.host.id),
                onSubmit: { password, persist in
                    passwordPromptTarget = nil
                    do {
                        try tunnelManager.startTunnel(
                            id: target.tunnel.id,
                            password: password,
                            persistPassword: persist
                        )
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                },
                onCancel: {
                    passwordPromptTarget = nil
                }
            )
        }
        .alert(
            "删除服务器「\(pendingForceDeleteHost?.host.name ?? "")」？",
            isPresented: Binding(
                get: { pendingForceDeleteHost != nil },
                set: { if !$0 { pendingForceDeleteHost = nil } }
            )
        ) {
            Button("连同 \(pendingForceDeleteHost?.linkedCount ?? 0) 条隧道一起删除", role: .destructive) {
                if let target = pendingForceDeleteHost {
                    try? tunnelManager.deleteHost(id: target.host.id, force: true)
                }
                pendingForceDeleteHost = nil
            }
            Button("取消", role: .cancel) {
                pendingForceDeleteHost = nil
            }
        } message: {
            Text("该服务器正被端口转发规则引用，删除后相关隧道也将一并移除并停止运行。")
        }
    }

    // MARK: - 顶部标题与导航栏

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.swap")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(PadStyle.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text("SSH 端口转发与隧道管理")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(PadStyle.primary)
                Text("支持本地转发 (-L)、远程转发 (-R) 与 SOCKS5 动态代理 (-D)，配置随资料库同步")
                    .font(.system(size: 11))
                    .foregroundStyle(PadStyle.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if tunnelManager.tunnels.contains(where: { tunnelManager.state(for: $0.id).canStop }) {
                PadActionButton("全部停止", icon: "stop.fill", tint: PadStyle.error) {
                    tunnelManager.stopAll()
                    showFeedback("已停止所有运行中的隧道")
                }
            }

            PadIconButton(icon: "xmark", label: "关闭 (Esc)", size: 26, iconSize: 11) {
                isPresented = false
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 11)
        .background(PadStyle.subtleSurface.opacity(0.8))
    }

    private var toolbarRow: some View {
        HStack(spacing: 12) {
            Picker("视图", selection: $activeTab) {
                Text("远程服务器 (\(tunnelManager.hosts.count))").tag(ManagerTab.hosts)
                Text("隧道列表 (\(tunnelManager.tunnels.count))").tag(ManagerTab.tunnels)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)

            Spacer()

            if activeTab == .tunnels {
                PadActionButton("新建隧道", icon: "plus", tint: PadStyle.accent) {
                    tunnelSheetMode = .add
                }
            } else {
                PadActionButton("刷新 SSH Config", icon: "arrow.clockwise", tint: PadStyle.secondary) {
                    refreshSSHConfig()
                    showFeedback("已扫描 ~/.ssh/config（发现 \(sshConfigHosts.count) 个主机）")
                }
                PadActionButton("新建服务器", icon: "plus", tint: PadStyle.accent) {
                    hostSheetMode = .add
                }
            }
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 8)
        .background(PadStyle.surface)
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(PadStyle.error)
                .font(.system(size: 12))
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(PadStyle.error)
                .lineLimit(2)
            Spacer()
            PadIconButton(icon: "xmark", label: "关闭提示", size: 20, iconSize: 9) {
                errorMessage = nil
            }
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 7)
        .background(PadStyle.error.opacity(0.10))
    }

    // MARK: - 隧道列表页

    @ViewBuilder
    private var tunnelsContent: some View {
        if tunnelManager.tunnels.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "network.badge.shield.half.filled")
                    .font(.system(size: 38))
                    .foregroundStyle(PadStyle.secondary.opacity(0.55))
                Text("暂无配置的端口转发隧道")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(PadStyle.primary)
                Text("将远程数据库、内网管理后台映射到本机端口，或开启 SOCKS5 动态代理；\n支持直接选择本机 ~/.ssh/config 主机，也支持自定义配置。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(PadStyle.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                PadActionButton("新建第一条隧道", icon: "plus", tint: PadStyle.accent) {
                    tunnelSheetMode = .add
                }
                .padding(.top, 4)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(tunnelManager.tunnels) { tunnel in
                        let host = tunnelManager.host(for: tunnel.hostId)
                        TunnelRowView(
                            tunnel: tunnel,
                            host: host,
                            state: tunnelManager.state(for: tunnel.id),
                            reconnectNote: tunnelManager.reconnectStatusNotes[tunnel.id],
                            hasStderrLogs: !(tunnelManager.stderrLogs[tunnel.id]?.isEmpty ?? true),
                            onToggle: { toggleTunnel(tunnel) },
                            onCopyEndpoint: {
                                copyToPasteboard(tunnel.localConnectEndpoint)
                                showFeedback("已复制端点 \(tunnel.localConnectEndpoint)")
                            },
                            onCopyCommand: {
                                if let host {
                                    let cmd = SSHTunnelManager.displaySSHCommand(tunnel: tunnel, host: host)
                                    copyToPasteboard(cmd)
                                    showFeedback("已复制等效 SSH 命令")
                                }
                            },
                            onDiagnose: { diagnosticTunnel = tunnel },
                            onViewLogs: { logViewerTunnel = tunnel },
                            onEdit: {
                                tunnelSheetMode = .edit(tunnel)
                            },
                            onDelete: {
                                tunnelManager.deleteTunnel(id: tunnel.id)
                            }
                        )
                        Divider()
                    }
                }
            }
        }
    }

    // MARK: - 远程服务器页

    private var hostsContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("已保存服务器 (\(tunnelManager.hosts.count))")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(PadStyle.secondary)
                        Spacer()
                        Text("密码仅存于本机（0600），不会写入资料库同步目录")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PadStyle.tertiary)
                    }

                    if tunnelManager.hosts.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "server.rack")
                                .font(.system(size: 18))
                                .foregroundStyle(PadStyle.secondary.opacity(0.6))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("尚未添加远程服务器")
                                    .font(.system(size: 12, weight: .medium))
                                Text("点击右上角「新建服务器」，或从下方 ~/.ssh/config 一键导入。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(PadStyle.secondary)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(tunnelManager.hosts.enumerated()), id: \.element.id) { index, host in
                                HostProfileRowView(
                                    host: host,
                                    linkedCount: tunnelManager.tunnels(forHost: host.id).count,
                                    hasSavedPassword: tunnelManager.hasSavedPassword(for: host.id),
                                    testStatus: hostTestResults[host.id],
                                    onTest: { runHostTest(host) },
                                    onEdit: {
                                        hostSheetMode = .edit(host)
                                    },
                                    onDelete: { requestDeleteHost(host) }
                                )
                                if index < tunnelManager.hosts.count - 1 {
                                    Divider()
                                }
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(PadStyle.subtleSurface.opacity(0.55))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(PadStyle.border.opacity(0.55), lineWidth: 0.75)
                        )
                    }
                }

                // 本机 ~/.ssh/config 自动发现区域
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.accent)
                        Text("本机 ~/.ssh/config 发现的主机 (\(sshConfigHosts.count))")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(PadStyle.secondary)
                        Spacer()
                        if !sshConfigHosts.isEmpty {
                            PadActionButton("全部引用为别名", icon: "tray.and.arrow.down", tint: PadStyle.accent) {
                                let added = tunnelManager.importFromSSHConfig(sshConfigHosts, asAlias: true)
                                showFeedback(added > 0 ? "已导入 \(added) 个 SSH Config 主机" : "全部主机均已存在")
                            }
                        }
                    }

                    if sshConfigHosts.isEmpty {
                        Text("未在 ~/.ssh/config 中发现可用 Host 条目（通配符 * 与 Match 块已自动跳过）。")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.tertiary)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PadStyle.subtleSurface.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(sshConfigHosts.enumerated()), id: \.element.id) { index, entry in
                                let alreadyImported = tunnelManager.hosts.contains {
                                    $0.source == .sshConfig && $0.sshConfigAlias?.caseInsensitiveCompare(entry.hostPattern) == .orderedSame
                                }
                                SSHConfigDiscoveredRow(
                                    entry: entry,
                                    alreadyImported: alreadyImported,
                                    onImportAlias: {
                                        _ = tunnelManager.ensureHostFromSSHConfig(entry, asAlias: true)
                                        showFeedback("已引用别名「\(entry.hostPattern)」")
                                    },
                                    onImportCustom: {
                                        _ = tunnelManager.ensureHostFromSSHConfig(entry, asAlias: false)
                                        showFeedback("已按参数复制导入「\(entry.hostPattern)」")
                                    }
                                )
                                if index < sshConfigHosts.count - 1 {
                                    Divider()
                                }
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(PadStyle.subtleSurface.opacity(0.45))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(PadStyle.border.opacity(0.5), lineWidth: 0.75)
                        )
                    }
                }
            }
            .padding(PadStyle.s4)
        }
    }

    // MARK: - 底部状态栏

    private var footerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 5) {
                Circle()
                    .fill(tunnelManager.runningTunnelCount > 0 ? PadStyle.success : PadStyle.secondary.opacity(0.5))
                    .frame(width: 7, height: 7)
                Text("运行中：\(tunnelManager.runningTunnelCount) / \(tunnelManager.tunnels.count)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(PadStyle.secondary)
            }

            Divider()
                .frame(height: 12)

            Button {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: tunnelManager.storageDirectoryURL.path)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: tunnelManager.isSyncedWithLibrary ? "externaldrive.badge.checkmark" : "internaldrive")
                        .font(.system(size: 10.5))
                        .foregroundStyle(tunnelManager.isSyncedWithLibrary ? PadStyle.accent : PadStyle.secondary)
                    Text(tunnelManager.isSyncedWithLibrary ? "存储：资料库/tunnels" : "存储：本机应用支持目录")
                        .font(.system(size: 11))
                        .foregroundStyle(PadStyle.secondary)
                }
            }
            .buttonStyle(.plain)
            .help("点击在 Finder 中显示：\(tunnelManager.storageDirectoryURL.path)")

            Spacer()

            if let statusFeedback {
                Text(statusFeedback)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(PadStyle.accent)
                    .lineLimit(1)
            }

            Button("完成") {
                isPresented = false
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 9)
        .background(PadStyle.subtleSurface.opacity(0.5))
    }

    // MARK: - 操作逻辑

    private func refreshSSHConfig() {
        sshConfigHosts = SSHConfigParser.parseDefaultConfig()
    }

    private func toggleTunnel(_ tunnel: SSHTunnel) {
        let state = tunnelManager.state(for: tunnel.id)
        if state.canStop {
            tunnelManager.stopTunnel(id: tunnel.id)
            return
        }
        do {
            try tunnelManager.startTunnel(id: tunnel.id)
            errorMessage = nil
        } catch SSHTunnelError.passwordRequired {
            if let host = tunnelManager.host(for: tunnel.hostId) {
                passwordPromptTarget = PasswordPromptTarget(tunnel: tunnel, host: host)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func requestDeleteHost(_ host: TunnelHostProfile) {
        do {
            try tunnelManager.deleteHost(id: host.id, force: false)
            errorMessage = nil
        } catch SSHTunnelError.hostInUse(let count) {
            pendingForceDeleteHost = (host, count)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runHostTest(_ host: TunnelHostProfile) {
        hostTestResults[host.id] = .testing
        Task {
            let result = await tunnelManager.testHostConnection(host)
            await MainActor.run {
                hostTestResults[host.id] = result.reachable
                    ? .success(result.message)
                    : .failure(result.message)
            }
        }
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func showFeedback(_ text: String) {
        statusFeedback = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if statusFeedback == text {
                statusFeedback = nil
            }
        }
    }
}

// MARK: - 列表行视图

private struct TunnelRowView: View {
    let tunnel: SSHTunnel
    let host: TunnelHostProfile?
    let state: SSHTunnelState
    let reconnectNote: String?
    let hasStderrLogs: Bool
    let onToggle: () -> Void
    let onCopyEndpoint: () -> Void
    let onCopyCommand: () -> Void
    let onDiagnose: () -> Void
    let onViewLogs: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(statusColor)
                .frame(width: 8.5, height: 8.5)
                .shadow(color: statusColor.opacity(state.canStop ? 0.65 : 0.15), radius: state.canStop ? 3.5 : 1)
                .help(statusText)

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 6) {
                    Text(tunnel.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(PadStyle.primary)
                        .lineLimit(1)

                    Text(tunnel.type.shortLabel)
                        .font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(typeBadgeColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .foregroundStyle(typeBadgeColor)

                    if tunnel.autoReconnect {
                        Text("自动重连")
                            .font(.system(size: 9.5, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(PadStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .foregroundStyle(PadStyle.accent)
                    }
                }

                HStack(spacing: 8) {
                    Text(tunnel.forwardingSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(PadStyle.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let host {
                        Text("• \(host.name) (\(host.displayEndpoint))")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.secondary.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("• 关联服务器已缺失")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.error)
                    }
                }

                if let reconnectNote, !reconnectNote.isEmpty {
                    Text(reconnectNote)
                        .font(.system(size: 10.5))
                        .foregroundStyle(PadStyle.warning)
                        .lineLimit(1)
                } else if case .failed(let reason) = state {
                    Text(reason)
                        .font(.system(size: 10.5))
                        .foregroundStyle(PadStyle.error)
                        .lineLimit(2)
                        .help(reason)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                PadActionButton(
                    state.canStop ? "停止" : "启动",
                    icon: state.canStop ? "stop.fill" : "play.fill",
                    tint: state.canStop ? PadStyle.error : PadStyle.success,
                    action: onToggle
                )

                PadActionButton("诊断", icon: "stethoscope", tint: PadStyle.accent, action: onDiagnose)
                    .help("检测本地端口、SSH Agent 与目标服务器可达性")

                PadIconButton(
                    icon: "doc.on.doc",
                    label: "复制本地监听地址 (\(tunnel.localConnectEndpoint))",
                    size: 24,
                    iconSize: 10.5,
                    action: onCopyEndpoint
                )

                PadIconButton(
                    icon: "text.alignleft",
                    label: "查看实时 stderr 日志",
                    size: 24,
                    iconSize: 10.5,
                    isActive: hasStderrLogs,
                    action: onViewLogs
                )

                PadIconButton(icon: "pencil", label: "编辑隧道", size: 24, iconSize: 10.5, action: onEdit)

                PadIconButton(icon: "trash", label: "删除隧道", size: 24, iconSize: 10.5, action: onDelete)
            }
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 8)
        .background(isHovered ? PadStyle.primary.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(PadStyle.hoverTransition) { isHovered = hovering }
        }
        .contextMenu {
            Button(state.canStop ? "停止隧道" : "启动隧道") { onToggle() }
            Divider()
            Button("复制本地地址 (\(tunnel.localConnectEndpoint))") { onCopyEndpoint() }
            Button("复制等效 SSH 命令") { onCopyCommand() }
                .disabled(host == nil)
            Divider()
            Button("链路诊断…") { onDiagnose() }
            Button("查看实时日志…") { onViewLogs() }
            Button("编辑…") { onEdit() }
            Divider()
            Button("删除", role: .destructive) { onDelete() }
        }
    }

    private var typeBadgeColor: Color {
        switch tunnel.type {
        case .local: return PadStyle.accent
        case .remote: return PadStyle.warning
        case .dynamic: return PadStyle.success
        }
    }

    private var statusColor: Color {
        switch state {
        case .stopped: return PadStyle.secondary.opacity(0.55)
        case .starting: return PadStyle.warning
        case .active: return PadStyle.success
        case .failed: return PadStyle.error
        }
    }

    private var statusText: String {
        switch state {
        case .stopped: return "已停止"
        case .starting: return "正在连接…"
        case .active: return "运行中"
        case .failed(let err): return "失败：\(err)"
        }
    }
}

private struct HostProfileRowView: View {
    let host: TunnelHostProfile
    let linkedCount: Int
    let hasSavedPassword: Bool
    let testStatus: TunnelManagerSheet.HostTestStatus?
    let onTest: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var copied = false

    private var copyableEndpoint: String {
        switch host.source {
        case .custom:
            return host.username.isEmpty ? host.host : "\(host.username)@\(host.host)"
        case .sshConfig:
            let alias = host.sshConfigAlias ?? host.name
            if !host.host.isEmpty && host.host != alias {
                return host.username.isEmpty ? host.host : "\(host.username)@\(host.host)"
            }
            return alias
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: host.source == .sshConfig ? "doc.text.fill" : "server.rack")
                .font(.system(size: 13))
                .foregroundStyle(host.source == .sshConfig ? .orange : PadStyle.accent)
                .frame(width: 26, height: 26)
                .background(
                    (host.source == .sshConfig ? Color.orange : PadStyle.accent).opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(host.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(PadStyle.primary)
                        .lineLimit(1)

                    badge(
                        host.source == .sshConfig ? "SSH Config 别名" : host.authMethod.shortLabel,
                        tint: host.source == .sshConfig ? .orange : PadStyle.accent
                    )

                    if host.authMethod == .password && hasSavedPassword {
                        badge("已记密码", tint: PadStyle.success)
                    }

                    if let jump = host.proxyJump, !jump.isEmpty {
                        badge("跳板: \(jump)", tint: PadStyle.secondary)
                    }
                }

                HStack(spacing: 6) {
                    Text(host.displayEndpoint)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(PadStyle.secondary)
                        .lineLimit(1)
                        .textSelection(.enabled)

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copyableEndpoint, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: copied ? .semibold : .regular))
                            .foregroundStyle(copied ? PadStyle.success : PadStyle.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help(copied ? "已复制 \(copyableEndpoint)" : "复制 \(copyableEndpoint)")

                    if linkedCount > 0 {
                        Text("• 关联 \(linkedCount) 条隧道")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PadStyle.tertiary)
                    }
                }
            }

            Spacer(minLength: 8)

            switch testStatus {
            case .testing:
                ProgressView()
                    .controlSize(.small)
                    .padding(.horizontal, 6)
            case .success(let msg):
                Text(msg)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(PadStyle.success)
                    .lineLimit(1)
            case .failure(let msg):
                Text(msg)
                    .font(.system(size: 10.5))
                    .foregroundStyle(PadStyle.error)
                    .lineLimit(1)
                    .frame(maxWidth: 160, alignment: .trailing)
                    .help(msg)
            case nil:
                EmptyView()
            }

            PadActionButton("测速", icon: "bolt.horizontal", tint: PadStyle.secondary, action: onTest)
                .help("检测目标服务器 TCP 端口连通性与延迟")
            PadIconButton(icon: "pencil", label: "编辑服务器", size: 24, iconSize: 10.5, action: onEdit)
            PadIconButton(icon: "trash", label: "删除服务器", size: 24, iconSize: 10.5, action: onDelete)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func badge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .foregroundStyle(tint)
            .lineLimit(1)
    }
}

private struct SSHConfigDiscoveredRow: View {
    let entry: SSHConfigHost
    let alreadyImported: Bool
    let onImportAlias: () -> Void
    let onImportCustom: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.hostPattern)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PadStyle.primary)
                    if !entry.proxyJump.isEmpty {
                        Text("ProxyJump: \(entry.proxyJump.joined(separator: ","))")
                            .font(.system(size: 9.5))
                            .foregroundStyle(PadStyle.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 3))
                    }
                }
                let userPrefix = entry.user.isEmpty ? "" : "\(entry.user)@"
                let keySuffix = entry.identityFile.map { " · 密钥: \(URL(fileURLWithPath: $0).lastPathComponent)" } ?? ""
                Text("\(userPrefix)\(entry.hostName):\(entry.port)\(keySuffix)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(PadStyle.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if alreadyImported {
                Text("已引用")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PadStyle.success)
                    .padding(.horizontal, 8)
            } else {
                PadActionButton("引用别名", icon: "link", tint: PadStyle.accent, action: onImportAlias)
                    .help("直接使用 ~/.ssh/config 别名（推荐，自动同步原配置修改）")
            }

            PadActionButton("复制为自定义", icon: "doc.on.doc", tint: PadStyle.secondary, action: onImportCustom)
                .help("复制解析后的主机/端口/私钥生成独立自定义服务器")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

private struct TunnelPasswordPromptSheet: View {
    let tunnel: SSHTunnel
    let host: TunnelHostProfile
    let initialPersist: Bool
    let onSubmit: (String, Bool) -> Void
    let onCancel: () -> Void

    @State private var password = ""
    @State private var persistOnThisMac = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(PadStyle.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("输入 SSH 连接密码")
                        .font(.headline)
                    Text("\(tunnel.name) · \(host.displayEndpoint)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(PadStyle.secondary)
                }
            }

            SecureField("SSH 登录密码", text: $password)
                .textFieldStyle(.roundedBorder)

            Toggle("在本机记住密码（仅保存至本机 0600 文件，不同步到资料库）", isOn: $persistOnThisMac)
                .font(.caption)

            HStack {
                Spacer()
                Button("取消", role: .cancel, action: onCancel)
                Button("连接并启动") {
                    onSubmit(password, persistOnThisMac)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(password.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            persistOnThisMac = initialPersist
        }
    }
}
