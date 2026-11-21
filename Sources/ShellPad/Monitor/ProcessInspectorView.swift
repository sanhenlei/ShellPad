import AppKit
import ShellPadCore
import SwiftUI

/// 进程与服务监视中心（本机版，移植自 ApexTerm ProcessInspectorView）
/// 三视图：活跃进程（Top 45）/ 监听端口 / launchd 服务
struct ProcessInspectorView: View {
    let runner: LocalCommandRunner
    @Binding var isPresented: Bool

    @State private var processes: [ProcessDetailItem] = []
    @State private var services: [LaunchdServiceItem] = []
    @State private var listeningPorts: [ListeningPortItem] = []
    @State private var inspectorMode: InspectorMode = .processes
    @State private var searchText: String = ""
    @State private var sortColumn: SortColumn = .cpu
    @State private var sortAscending: Bool = false
    @State private var isLoading: Bool = false
    @State private var selectedProcess: ProcessDetailItem?
    @State private var showingKillConfirmation: Bool = false
    @State private var statusFeedback: String?
    @State private var showSystemServices: Bool = false

    enum InspectorMode: String, CaseIterable, Identifiable {
        case processes = "活跃进程"
        case listeningPorts = "监听端口"
        case services = "服务"

        var id: String { rawValue }
    }

    enum SortColumn: String, CaseIterable, Identifiable {
        case cpu = "CPU%"
        case memory = "内存"
        case pid = "PID"
        case command = "进程名"

        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            filterToolbar
            Divider()

            switch inspectorMode {
            case .processes:
                processTable
            case .listeningPorts:
                listeningPortsTable
            case .services:
                servicesTable
            }

            Divider()
            footerBar
        }
        .frame(minWidth: 720, idealWidth: 840, maxWidth: .infinity, minHeight: 480, idealHeight: 560, maxHeight: .infinity)
        .background(PadStyle.surface)
        .onAppear {
            fetchData()
        }
        .confirmationDialog(
            "终止进程确认",
            isPresented: $showingKillConfirmation,
            presenting: selectedProcess
        ) { proc in
            Button("发送 SIGTERM (优雅退出)", role: .none) {
                sendKillSignal(to: proc, signal: .sigterm)
            }
            Button("发送 SIGKILL (强制结束)", role: .destructive) {
                sendKillSignal(to: proc, signal: .sigkill)
            }
            Button("发送 SIGHUP (重载配置)", role: .none) {
                sendKillSignal(to: proc, signal: .sighup)
            }
            Button("取消", role: .cancel) {}
        } message: { proc in
            Text("确定要向进程 \(proc.command) (PID: \(proc.pid), 用户: \(proc.user)) 发送信号吗？")
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "list.bullet.rectangle.portrait")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(PadStyle.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text("进程与服务监视中心")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PadStyle.primary)
                Text("\(NSUserName())@\(Host.current().localizedName ?? "localhost") · 本机")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(PadStyle.secondary)
            }

            Spacer()

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .padding(.trailing, 4)
            }

            PadIconButton(icon: "arrow.clockwise", label: "刷新 (⌘R)", size: 26, iconSize: 12) {
                fetchData()
            }
            .keyboardShortcut("r", modifiers: .command)

            PadIconButton(icon: "xmark", label: "关闭面板 (Esc)", size: 26, iconSize: 11) {
                isPresented = false
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 10)
        .background(PadStyle.subtleSurface.opacity(0.8))
    }

    // MARK: - Filter Toolbar

    private var filterToolbar: some View {
        HStack(spacing: 12) {
            Picker("视图", selection: $inspectorMode) {
                Text("活跃进程 (\(processes.count))").tag(InspectorMode.processes)
                Text("监听端口 (\(listeningPorts.count))").tag(InspectorMode.listeningPorts)
                Text("服务 (\(filteredServices.count))").tag(InspectorMode.services)
            }
            .pickerStyle(.segmented)
            .frame(width: 280)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(PadStyle.secondary)
                    .font(.system(size: 11))
                TextField(searchPlaceholder, text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                if !searchText.isEmpty {
                    PadIconButton(icon: "xmark.circle.fill", label: "清空搜索", size: 18, iconSize: 10) {
                        searchText = ""
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(PadStyle.border, lineWidth: 1)
            }
            .frame(maxWidth: 280)

            Spacer()

            if inspectorMode == .processes {
                Picker("排序", selection: $sortColumn) {
                    ForEach(SortColumn.allCases) { col in
                        Text(col.rawValue).tag(col)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)

                PadIconButton(
                    icon: sortAscending ? "arrow.up" : "arrow.down",
                    label: sortAscending ? "切换为降序排列" : "切换为升序排列",
                    size: 24,
                    iconSize: 11
                ) {
                    sortAscending.toggle()
                }
            } else if inspectorMode == .listeningPorts {
                let publicCount = filteredListeningPorts.filter(\.isPubliclyExposed).count
                HStack(spacing: 6) {
                    Circle()
                        .fill(publicCount > 0 ? PadStyle.warning : PadStyle.success)
                        .frame(width: 7, height: 7)
                    Text("公网/全网卡暴露: \(publicCount) 项")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(PadStyle.secondary)
                }
            } else {
                Toggle("显示系统服务 (com.apple.*)", isOn: $showSystemServices)
                    .font(.system(size: 11))
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 8)
        .background(PadStyle.surface)
    }

    private var searchPlaceholder: String {
        switch inspectorMode {
        case .processes: return "搜索 PID / 进程名 / 用户 / 参数..."
        case .listeningPorts: return "搜索端口 / 进程 / 协议..."
        case .services: return "搜索服务 / PID / 状态..."
        }
    }

    // MARK: - Process Table

    private var processTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("PID").frame(width: 60, alignment: .leading)
                Text("用户").frame(width: 80, alignment: .leading)
                Text("状态").frame(width: 70, alignment: .leading)
                Text("CPU%").frame(width: 75, alignment: .trailing)
                Text("物理内存 (RSS)").frame(width: 95, alignment: .trailing)
                Text("进程名 / 命令参数").frame(maxWidth: .infinity, alignment: .leading)
                Text("操作").frame(width: 65, alignment: .center)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(PadStyle.secondary)
            .padding(.horizontal, PadStyle.s4)
            .padding(.vertical, 6)
            .background(PadStyle.subtleSurface.opacity(0.6))

            Divider()

            if filteredProcesses.isEmpty {
                emptyState(icon: "cpu", text: isLoading ? "正在检索进程数据..." : "未找到匹配的进程")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredProcesses) { proc in
                            ProcessRowView(
                                proc: proc,
                                isSelected: selectedProcess?.pid == proc.pid,
                                onSelect: { selectedProcess = proc },
                                onKill: {
                                    selectedProcess = proc
                                    showingKillConfirmation = true
                                }
                            )
                            Divider()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Listening Ports Table

    private var listeningPortsTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("协议").frame(width: 56, alignment: .leading)
                Text("监听地址与端口").frame(width: 170, alignment: .leading)
                Text("暴露范围").frame(width: 96, alignment: .leading)
                Text("PID").frame(width: 68, alignment: .leading)
                Text("所属进程").frame(maxWidth: .infinity, alignment: .leading)
                Text("快捷操作").frame(width: 90, alignment: .trailing)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(PadStyle.secondary)
            .padding(.horizontal, PadStyle.s4)
            .padding(.vertical, 6)
            .background(PadStyle.subtleSurface.opacity(0.6))

            Divider()

            if filteredListeningPorts.isEmpty {
                emptyState(icon: "network", text: isLoading ? "正在探测监听端口..." : "未找到匹配的监听端口")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredListeningPorts) { item in
                            ListeningPortRowView(item: item) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(item.endpointDisplay, forType: .string)
                                statusFeedback = "已复制监听端点 \(item.endpointDisplay)"
                            }
                            Divider()
                        }
                    }
                }
            }
        }
    }

    // MARK: - launchd Services Table

    private var servicesTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("状态").frame(width: 70, alignment: .leading)
                Text("服务").frame(width: 200, alignment: .leading)
                Text("完整 Label").frame(maxWidth: .infinity, alignment: .leading)
                Text("PID").frame(width: 68, alignment: .trailing)
                Text("上次退出码").frame(width: 90, alignment: .trailing)
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(PadStyle.secondary)
            .padding(.horizontal, PadStyle.s4)
            .padding(.vertical, 6)
            .background(PadStyle.subtleSurface.opacity(0.6))

            Divider()

            if filteredServices.isEmpty {
                emptyState(icon: "gearshape.2", text: isLoading ? "正在读取 launchd 服务..." : "未找到匹配的服务")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredServices) { svc in
                            ServiceRowView(service: svc)
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private func emptyState(icon: String, text: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 28))
                .foregroundColor(PadStyle.secondary.opacity(0.5))
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(PadStyle.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer Bar

    private var footerBar: some View {
        HStack {
            Text(
                inspectorMode == .processes
                    ? "共展示 \(filteredProcesses.count) 个活跃进程 · 点击行可查看完整命令"
                    : inspectorMode == .listeningPorts
                        ? "共检测到 \(filteredListeningPorts.count) 个监听端口"
                        : "共 \(filteredServices.count) 个 launchd 服务（用户域）"
            )
                .font(.system(size: 11))
                .foregroundColor(PadStyle.secondary)

            Spacer()

            if let feedback = statusFeedback {
                Text(feedback)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(PadStyle.accent)
            }
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 6)
        .background(PadStyle.subtleSurface.opacity(0.5))
    }

    // MARK: - Data Fetching & Operations

    private var filteredProcesses: [ProcessDetailItem] {
        var result = processes
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            result = result.filter {
                "\($0.pid)".contains(query) ||
                $0.command.lowercased().contains(query) ||
                $0.user.lowercased().contains(query) ||
                $0.fullCommandLine.lowercased().contains(query)
            }
        }

        result.sort { a, b in
            switch sortColumn {
            case .cpu:
                return sortAscending ? (a.cpuPercent < b.cpuPercent) : (a.cpuPercent > b.cpuPercent)
            case .memory:
                return sortAscending ? (a.rssBytes < b.rssBytes) : (a.rssBytes > b.rssBytes)
            case .pid:
                return sortAscending ? (a.pid < b.pid) : (a.pid > b.pid)
            case .command:
                return sortAscending ? (a.command < b.command) : (a.command > b.command)
            }
        }
        return result
    }

    private var filteredListeningPorts: [ListeningPortItem] {
        ListeningPortParser.filter(listeningPorts, query: searchText)
    }

    private var filteredServices: [LaunchdServiceItem] {
        let items = showSystemServices ? services : LaunchdServiceParser.nonSystemServices(services)
        return LaunchdServiceParser.filter(items, query: searchText)
    }

    private func fetchData() {
        guard !isLoading else { return }
        isLoading = true
        statusFeedback = nil

        Task {
            async let processesRaw = try? runner.execute(AgentlessMonitor.processInspectorProbeCommand)
            async let portsRaw = try? runner.execute(AgentlessMonitor.listeningPortsProbeCommand)
            async let servicesRaw = try? runner.execute(LaunchdServiceParser.probeCommand)

            let fetchedProcesses = ProcessListParser.parsePSOutput(await processesRaw ?? "")
            let fetchedPorts = ListeningPortParser.parseOutput(await portsRaw ?? "")
            let fetchedServices = LaunchdServiceParser.parse(await servicesRaw ?? "")

            await MainActor.run {
                self.processes = fetchedProcesses
                self.listeningPorts = fetchedPorts
                self.services = fetchedServices
                self.isLoading = false
            }
        }
    }

    static func performKillSignal(to proc: ProcessDetailItem, signal: ProcessSignal, runner: LocalCommandRunner) async -> String {
        let validation = proc.canKill()
        guard validation.allowed else {
            return validation.reason ?? "禁止终止该进程"
        }

        let killCmd = "kill -\(signal.rawValue) \(proc.pid) 2>&1"
        do {
            let output = try await runner.execute(killCmd).trimmingCharacters(in: .whitespacesAndNewlines)
            if !output.isEmpty && (output.localizedCaseInsensitiveContains("not permitted") ||
                                   output.localizedCaseInsensitiveContains("permission denied") ||
                                   output.localizedCaseInsensitiveContains("no such process") ||
                                   output.localizedCaseInsensitiveContains("kill:")) {
                return "发送信号失败: \(output)"
            }
            return "已向 PID \(proc.pid) (\(proc.command)) 发送 \(signal.name)"
        } catch {
            return "发送信号失败: \(error.localizedDescription)"
        }
    }

    private func sendKillSignal(to proc: ProcessDetailItem, signal: ProcessSignal) {
        Task {
            let feedback = await Self.performKillSignal(to: proc, signal: signal, runner: runner)
            await MainActor.run {
                self.statusFeedback = feedback
            }
            if feedback.hasPrefix("已向 PID") {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await MainActor.run {
                    fetchData()
                }
            }
        }
    }

    // MARK: - Style Helpers

    static func cpuColor(_ cpu: Double) -> Color {
        if cpu > 80 { return PadStyle.error }
        if cpu > 40 { return PadStyle.warning }
        return PadStyle.primary
    }

    static func stateColor(_ state: ProcessState) -> Color {
        switch state {
        case .running: return PadStyle.success
        case .sleeping: return PadStyle.secondary
        case .diskSleep: return PadStyle.warning
        case .zombie: return PadStyle.error
        case .stopped: return PadStyle.warning
        case .unknown: return PadStyle.secondary
        }
    }
}

// MARK: - 行视图

private struct ProcessRowView: View {
    let proc: ProcessDetailItem
    let isSelected: Bool
    let onSelect: () -> Void
    let onKill: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Text("\(proc.pid)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(PadStyle.secondary)
                .frame(width: 60, alignment: .leading)

            Text(proc.user)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(PadStyle.primary)
                .lineLimit(1)
                .frame(width: 80, alignment: .leading)

            Text(proc.state.rawValue)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(ProcessInspectorView.stateColor(proc.state))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(ProcessInspectorView.stateColor(proc.state).opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                .frame(width: 70, alignment: .leading)
                .help(proc.state.displayName)

            Text(String(format: "%.1f%%", proc.cpuPercent))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(ProcessInspectorView.cpuColor(proc.cpuPercent))
                .frame(width: 75, alignment: .trailing)

            Text(proc.formattedRSS)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(PadStyle.primary)
                .frame(width: 95, alignment: .trailing)

            VStack(alignment: .leading, spacing: 1) {
                Text(proc.command)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(PadStyle.primary)
                    .lineLimit(1)
                if proc.fullCommandLine != proc.command {
                    Text(proc.fullCommandLine)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(PadStyle.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(proc.fullCommandLine)

            if proc.isProtected {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundColor(PadStyle.secondary.opacity(0.6))
                    .frame(width: 65, alignment: .center)
                    .help("受保护的核心系统进程，禁止终止")
            } else {
                PadActionButton("终止", tint: PadStyle.error) {
                    onKill()
                }
                .frame(width: 65, alignment: .center)
                .help("终止进程 (SIGTERM / SIGKILL)")
            }
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 5)
        .background(
            isSelected
                ? PadStyle.selection.opacity(0.15)
                : (isHovered ? PadStyle.primary.opacity(0.04) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .onHover { hovering in
            withAnimation(PadStyle.hoverTransition) { isHovered = hovering }
        }
    }
}

private struct ListeningPortRowView: View {
    let item: ListeningPortItem
    let onCopyEndpoint: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Text(item.proto)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(PadStyle.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(PadStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                .frame(width: 56, alignment: .leading)

            Text(item.endpointDisplay)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(PadStyle.primary)
                .lineLimit(1)
                .frame(width: 170, alignment: .leading)

            HStack(spacing: 4) {
                Circle()
                    .fill(item.isPubliclyExposed ? PadStyle.warning : PadStyle.success)
                    .frame(width: 6, height: 6)
                Text(item.exposureBadgeText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(item.isPubliclyExposed ? PadStyle.warning : PadStyle.success)
            }
            .frame(width: 96, alignment: .leading)

            Text(item.pid.map { "\($0)" } ?? "—")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(PadStyle.secondary)
                .frame(width: 68, alignment: .leading)

            Text(item.processName.isEmpty ? "未知或内核进程" : item.processName)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(PadStyle.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            PadActionButton("复制", tint: PadStyle.secondary, action: onCopyEndpoint)
                .help("复制监听地址与端口")
                .frame(width: 90, alignment: .trailing)
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 6)
        .background(isHovered ? PadStyle.primary.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(PadStyle.hoverTransition) { isHovered = hovering }
        }
    }
}

private struct ServiceRowView: View {
    let service: LaunchdServiceItem

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle()
                    .fill(service.isRunning ? PadStyle.success : PadStyle.secondary.opacity(0.6))
                    .frame(width: 7, height: 7)
                Text(service.isRunning ? "运行中" : "停止")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(service.isRunning ? PadStyle.success : PadStyle.secondary)
            }
            .frame(width: 70, alignment: .leading)

            Text(service.displayName)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(PadStyle.primary)
                .lineLimit(1)
                .frame(width: 200, alignment: .leading)

            Text(service.label)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(PadStyle.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(service.label + " · " + service.statusText)

            Text(service.pid.map { "\($0)" } ?? "—")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(PadStyle.secondary)
                .frame(width: 68, alignment: .trailing)

            Text(service.lastExitStatus.map { "\($0)" } ?? "—")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor((service.lastExitStatus ?? 0) == 0 ? PadStyle.secondary : PadStyle.warning)
                .frame(width: 90, alignment: .trailing)
        }
        .padding(.horizontal, PadStyle.s4)
        .padding(.vertical, 5)
        .background(isHovered ? PadStyle.primary.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(PadStyle.hoverTransition) { isHovered = hovering }
        }
    }
}
