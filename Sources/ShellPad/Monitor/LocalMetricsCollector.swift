import AppKit
import Foundation
import ShellPadCore

/// 本机指标采集器：每 1.5s 执行一次 macOS 探针并解析为快照序列
/// （探针与解析链路移植自 ApexTerm AgentlessMonitor.macosProbeCommand，已在本地模式验证运行）
@MainActor
final class LocalMetricsCollector: ObservableObject {
    let history = ObservableMetricsHistoryShellPad()

    private let runner = LocalCommandRunner()
    private let monitor = AgentlessMonitor()
    private var netState: AgentlessMonitor.NetTickState?
    private var loop: Task<Void, Never>?

    /// 采样间隔（秒）
    static let interval: TimeInterval = 1.5

    var isRunning: Bool { loop != nil }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sample()
                try? await Task.sleep(nanoseconds: UInt64(Self.interval * 1_000_000_000))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    private func sample() async {
        // 应用不在前台时暂停采样（胶囊不可见，避免后台无谓的进程拉起开销）
        guard NSApp.isActive else { return }
        guard let raw = try? await runner.execute(AgentlessMonitor.macosProbeCommand) else { return }
        var netState = self.netState
        let snapshot = monitor.parseMacOSOutput(raw, prevNet: &netState)
        self.netState = netState
        history.append(snapshot)
    }
}

/// ObservableMetricsHistory 定义在 MetricCapsuleView.swift（UI 层），
/// 这里仅为采集器提供对外类型别名，避免 UI 类型泄漏到采集逻辑。
@MainActor
final class ObservableMetricsHistoryShellPad: ObservableObject {
    let store = MetricsHistoryStore(maxEntries: 40)
    @Published var snapshots: [ServerMetricsSnapshot] = []

    var latest: ServerMetricsSnapshot? { snapshots.last }

    func append(_ snapshot: ServerMetricsSnapshot) {
        store.append(snapshot)
        snapshots = store.allSnapshots
    }

    func clear() {
        store.clear()
        snapshots.removeAll(keepingCapacity: false)
    }
}
