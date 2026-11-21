import Charts
import ShellPadCore
import SwiftUI

typealias ObservableMetricsHistory = ObservableMetricsHistoryShellPad

/// 顶部性能胶囊（CPU / 内存 / 磁盘），点击弹出详情（移植自 ApexTerm MetricCapsuleView）
struct MetricCapsuleView: View {
    @ObservedObject var historyStore: ObservableMetricsHistory
    var compact: Bool = false
    /// 详情卡“打开进程与服务监视中心”按钮；nil 时隐藏
    var onOpenInspector: (() -> Void)? = nil

    @State private var localShowingDetail = false
    @State private var isCapsuleHovered = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            capsule(at: context.date)
        }
    }

    private func capsule(at date: Date) -> some View {
        let isStale = latest.map { date.timeIntervalSince($0.timestamp) > 30 } ?? false
        return Button(action: {
            withAnimation(PadStyle.springSnappy) { localShowingDetail.toggle() }
        }) {
            HStack(spacing: 12) {
                if latest == nil {
                    Image(systemName: "waveform.path.ecg")
                        .foregroundStyle(PadStyle.accent)
                    Text("监控待命")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PadStyle.secondary)
                } else if isStale {
                    Image(systemName: "clock.badge.exclamationmark")
                    Text("监控已过期")
                        .foregroundStyle(PadStyle.secondary)
                } else if compact {
                    Image(systemName: "waveform.path.ecg")
                    Text(String(format: "CPU %.0f%%", latest?.cpuUsagePercent ?? 0))
                        .monospacedDigit()
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(cpuColor)
                        Text("CPU")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(PadStyle.secondary)
                        Text(String(format: "%.1f%%", latest?.cpuUsagePercent ?? 0))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(PadStyle.primary)
                    }

                    Divider().frame(height: 12)

                    HStack(spacing: 5) {
                        Image(systemName: "memorychip")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(PadStyle.accent)
                        Text(formattedMemory)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(PadStyle.primary)
                    }

                    Divider().frame(height: 12)

                    HStack(spacing: 5) {
                        Image(systemName: "internaldrive")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(diskColor)
                        Text(formattedDisk)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(PadStyle.primary)
                    }
                }

                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(PadStyle.secondary)
            }
            .padding(.horizontal, compact ? 8 : 10)
            .padding(.vertical, compact ? 3 : 4)
            .background(
                Capsule()
                    .fill(isCapsuleHovered ? PadStyle.subtleSurface : PadStyle.subtleSurface.opacity(0.75))
            )
            .overlay(
                Capsule()
                    .stroke(isCapsuleHovered ? PadStyle.accent.opacity(0.5) : PadStyle.border.opacity(0.6), lineWidth: 0.75)
            )
            .scaleEffect(isCapsuleHovered ? 1.02 : 1.0)
            .animation(PadStyle.springSnappy, value: isCapsuleHovered)
        }
        .buttonStyle(.plain)
        .onHover { isCapsuleHovered = $0 }
        .help(isStale ? "超过 30 秒未收到新指标，详情为最后一次采样" : "查看本机性能")
        .popover(isPresented: $localShowingDetail, arrowEdge: .bottom) {
            MetricDetailView(historyStore: historyStore, onOpenInspector: onOpenInspector)
                .frame(width: 416)
                .onExitCommand { localShowingDetail = false }
        }
    }

    private var latest: ServerMetricsSnapshot? { historyStore.latest }

    private var cpuColor: Color {
        let cpu = latest?.cpuUsagePercent ?? 0
        if cpu > 80 { return PadStyle.error }
        if cpu > 50 { return PadStyle.warning }
        return PadStyle.success
    }

    private var diskColor: Color {
        let usage = latest?.diskUsagePercent ?? 0
        if usage > 85 { return PadStyle.error }
        if usage > 70 { return PadStyle.warning }
        return PadStyle.accent
    }

    private var formattedMemory: String {
        guard let m = latest, m.memoryTotalBytes > 0 else { return "0.0/0.0 GB" }
        let usedGB = Double(m.memoryUsedBytes) / (1024 * 1024 * 1024)
        let totalGB = Double(m.memoryTotalBytes) / (1024 * 1024 * 1024)
        return String(format: "%.1f/%.0fG (%.0f%%)", usedGB, totalGB, m.memoryUsagePercent)
    }

    private var formattedDisk: String {
        guard let d = latest, d.diskTotalBytes > 0 else { return "0/0G" }
        return String(format: "%.0f/%.0fG", Double(d.diskUsedBytes) / 1e9, Double(d.diskTotalBytes) / 1e9)
    }
}

/// 胶囊进度条
private struct PadMetricProgressBar: View {
    let percentage: Double
    let tint: Color

    private var clampedFraction: CGFloat {
        CGFloat(min(max(percentage, 0), 100) / 100.0)
    }

    var body: some View {
        GeometryReader { geo in
            let fullWidth = max(0, geo.size.width)
            let fillWidth = clampedFraction > 0 ? max(6, fullWidth * clampedFraction) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(PadStyle.primary.opacity(0.08))
                    .overlay(
                        Capsule()
                            .stroke(PadStyle.border.opacity(0.45), lineWidth: 0.5)
                    )
                if fillWidth > 0 {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.85), tint],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: min(fullWidth, fillWidth))
                        .shadow(color: tint.opacity(0.25), radius: 2, x: 0, y: 0)
                }
            }
            .animation(PadStyle.springSmooth, value: clampedFraction)
        }
        .frame(height: 6)
    }
}

/// 指标详情卡（CPU/内存/交换/磁盘仪表 + 网络吞吐曲线 + 历史曲线 + Top 进程）
struct MetricDetailView: View {
    @ObservedObject var historyStore: ObservableMetricsHistory
    var onOpenInspector: (() -> Void)? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            details(at: context.date)
        }
    }

    private func details(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // 头部
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "gauge.with.needle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(PadStyle.accent)
                Text("本机性能")
                    .font(.system(size: 12, weight: .bold))

                if let cpuModel = latest?.cpuModel, !cpuModel.isEmpty {
                    Text(cpuModel)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(PadStyle.primary.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(PadStyle.border.opacity(0.45), lineWidth: 0.5)
                        )
                        .cornerRadius(4)
                        .foregroundColor(PadStyle.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                if let uptime = latest?.uptimeSeconds {
                    Text(formatUptime(uptime))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(PadStyle.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            HStack(alignment: .center, spacing: 6) {
                if let snapshot = latest {
                    let stale = date.timeIntervalSince(snapshot.timestamp) > 30
                    HStack(spacing: 5) {
                        Circle()
                            .fill(stale ? PadStyle.warning : PadStyle.success)
                            .frame(width: 6, height: 6)
                        Text(stale ? "数据已过期 · 最后采样 \(snapshot.timestamp.formatted(date: .omitted, time: .standard))" : "实时采样 · \(snapshot.timestamp.formatted(date: .omitted, time: .standard))")
                            .font(.system(size: 11, design: .monospaced))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(PadStyle.secondary)
                    }
                }

                Spacer()

                if let l1 = latest?.loadAvg1m, let l5 = latest?.loadAvg5m, let l15 = latest?.loadAvg15m {
                    Text(String(format: "负载 %.2f · %.2f · %.2f", l1, l5, l15))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundColor(PadStyle.secondary)
                        .lineLimit(1)
                }
            }

            Divider()

            if latest == nil {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("等待监控数据…")
                        .font(.caption)
                        .foregroundColor(PadStyle.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                // 核心资源仪表
                VStack(spacing: 6) {
                    gaugeRow(icon: "bolt.fill", iconColor: cpuColor, title: "CPU",
                             percentage: latest?.cpuUsagePercent ?? 0, tint: cpuColor,
                             valueText: String(format: "%.1f%% (%d核)", latest?.cpuUsagePercent ?? 0, latest?.cpuCores ?? 1))

                    gaugeRow(icon: "memorychip", iconColor: memColor, title: "内存",
                             percentage: latest?.memoryUsagePercent ?? 0, tint: memColor,
                             valueText: formattedMemoryShort)

                    gaugeRow(icon: "arrow.triangle.2.circlepath", iconColor: swapColor, title: "交换",
                             percentage: latest?.swapUsagePercent ?? 0, tint: swapColor,
                             valueText: formattedSwapShort)

                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Image(systemName: "internaldrive.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(diskColor)
                                .frame(width: 12)
                            Text("磁盘")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        }
                        .frame(width: 46, alignment: .leading)

                        PadMetricProgressBar(percentage: latest?.diskUsagePercent ?? 0, tint: diskColor)

                        Text(formattedDiskShort)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundColor(PadStyle.primary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(width: 146, alignment: .trailing)
                    }
                }
                .padding(.vertical, 2)

                // 网络实时吞吐
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(PadStyle.accent)
                            Text("网络实时吞吐")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(PadStyle.primary)
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            HStack(spacing: 3) {
                                Text("↓").font(.system(size: 10.5, weight: .bold)).foregroundColor(PadStyle.success)
                                Text(formatRate(latest?.networkRxBytesPerSec ?? 0))
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                                    .foregroundColor(PadStyle.success)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(PadStyle.success.opacity(0.10), in: Capsule())

                            HStack(spacing: 3) {
                                Text("↑").font(.system(size: 10.5, weight: .bold)).foregroundColor(PadStyle.accent)
                                Text(formatRate(latest?.networkTxBytesPerSec ?? 0))
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                                    .foregroundColor(PadStyle.accent)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(PadStyle.accent.opacity(0.10), in: Capsule())
                        }
                    }

                    if chartSnapshots.count >= 2 {
                        let netPeak = networkChartUpperBound
                        Chart {
                            ForEach(chartSnapshots) { snapshot in
                                AreaMark(
                                    x: .value("时间", snapshot.timestamp),
                                    y: .value("速率", snapshot.networkRxBytesPerSec),
                                    series: .value("方向", "下载")
                                )
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [PadStyle.success.opacity(0.24), PadStyle.success.opacity(0.02)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                                LineMark(
                                    x: .value("时间", snapshot.timestamp),
                                    y: .value("速率", snapshot.networkRxBytesPerSec),
                                    series: .value("方向", "下载")
                                )
                                .interpolationMethod(.catmullRom)
                                .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                                .foregroundStyle(PadStyle.success)

                                AreaMark(
                                    x: .value("时间", snapshot.timestamp),
                                    y: .value("速率", snapshot.networkTxBytesPerSec),
                                    series: .value("方向", "上传")
                                )
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [PadStyle.accent.opacity(0.20), PadStyle.accent.opacity(0.02)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                                LineMark(
                                    x: .value("时间", snapshot.timestamp),
                                    y: .value("速率", snapshot.networkTxBytesPerSec),
                                    series: .value("方向", "上传")
                                )
                                .interpolationMethod(.catmullRom)
                                .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                                .foregroundStyle(PadStyle.accent)
                            }

                            if let last = chartSnapshots.last {
                                PointMark(
                                    x: .value("时间", last.timestamp),
                                    y: .value("速率", last.networkRxBytesPerSec)
                                )
                                .symbolSize(20)
                                .foregroundStyle(PadStyle.success)

                                PointMark(
                                    x: .value("时间", last.timestamp),
                                    y: .value("速率", last.networkTxBytesPerSec)
                                )
                                .symbolSize(20)
                                .foregroundStyle(PadStyle.accent)
                            }
                        }
                        .chartYScale(domain: 0...netPeak)
                        .chartYAxis {
                            AxisMarks(position: .trailing, values: [0, netPeak * 0.5, netPeak]) { value in
                                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 2]))
                                    .foregroundStyle(PadStyle.border.opacity(0.45))
                                AxisValueLabel {
                                    if let v = value.as(Double.self) {
                                        Text(formatCompactAxisRate(v))
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundColor(PadStyle.secondary)
                                    }
                                }
                            }
                        }
                        .chartXAxis(.hidden)
                        .chartLegend(.hidden)
                        .frame(height: 62)
                        .animation(PadStyle.springSmooth, value: latest?.timestamp)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .background(PadStyle.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(PadStyle.border.opacity(0.45), lineWidth: 0.75)
                )

                // CPU / 内存 / 交换 历史曲线
                if historyStore.snapshots.count >= 2 {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("CPU / 内存 / 交换 历史 (%)")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(PadStyle.secondary)
                            Spacer()
                            HStack(spacing: 10) {
                                HStack(spacing: 4) {
                                    Circle().fill(PadStyle.accent).frame(width: 6, height: 6)
                                    Text("CPU").font(.system(size: 10)).foregroundColor(PadStyle.secondary)
                                }
                                HStack(spacing: 4) {
                                    Circle().fill(PadStyle.success).frame(width: 6, height: 6)
                                    Text("内存").font(.system(size: 10)).foregroundColor(PadStyle.secondary)
                                }
                                if (latest?.swapTotalBytes ?? 0) > 0 {
                                    HStack(spacing: 4) {
                                        Circle().fill(PadStyle.warning).frame(width: 6, height: 6)
                                        Text("交换").font(.system(size: 10)).foregroundColor(PadStyle.secondary)
                                    }
                                }
                            }
                        }

                        Chart(historyStore.snapshots) { snapshot in
                            AreaMark(
                                x: .value("采样时间", snapshot.timestamp),
                                y: .value("使用率", snapshot.cpuUsagePercent)
                            )
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [PadStyle.accent.opacity(0.18), PadStyle.accent.opacity(0.01)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                            LineMark(
                                x: .value("采样时间", snapshot.timestamp),
                                y: .value("使用率", snapshot.cpuUsagePercent)
                            )
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(by: .value("指标", "CPU"))
                            .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))

                            LineMark(
                                x: .value("采样时间", snapshot.timestamp),
                                y: .value("使用率", snapshot.memoryUsagePercent)
                            )
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(by: .value("指标", "内存"))
                            .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))

                            if snapshot.swapTotalBytes > 0 {
                                LineMark(
                                    x: .value("采样时间", snapshot.timestamp),
                                    y: .value("使用率", snapshot.swapUsagePercent)
                                )
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(by: .value("指标", "交换"))
                                .lineStyle(StrokeStyle(lineWidth: 1.4, dash: [2, 2]))
                            }
                        }
                        .chartYScale(domain: 0...100)
                        .chartForegroundStyleScale(["CPU": PadStyle.accent, "内存": PadStyle.success, "交换": PadStyle.warning])
                        .chartLegend(.hidden)
                        .frame(height: 82)
                        .animation(PadStyle.springSmooth, value: latest?.timestamp)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(PadStyle.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(PadStyle.border.opacity(0.4), lineWidth: 0.75)
                    )
                }

                // Top 进程占用
                if let procs = latest?.topProcesses, !procs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            HStack(spacing: 4) {
                                Text("Top 进程占用")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(PadStyle.secondary)
                                if let onOpenInspector {
                                    PadIconButton(
                                        icon: "arrow.up.right.square",
                                        label: "打开进程与服务监视中心",
                                        size: 20,
                                        iconSize: 10
                                    ) {
                                        onOpenInspector()
                                    }
                                }
                            }
                            Spacer()
                            HStack(spacing: 0) {
                                Text("PID")
                                    .frame(width: 58, alignment: .leading)
                                Spacer()
                                Text("CPU")
                                    .frame(width: 46, alignment: .trailing)
                                Text("内存")
                                    .frame(width: 42, alignment: .trailing)
                            }
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(PadStyle.secondary.opacity(0.75))
                            .frame(width: 170)
                        }

                        VStack(spacing: 3) {
                            ForEach(procs.prefix(3)) { p in
                                HStack(spacing: 6) {
                                    Text(String(p.pid))
                                        .font(.system(size: 11, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundColor(PadStyle.secondary)
                                        .lineLimit(1)
                                        .frame(width: 58, alignment: .leading)
                                    Text(p.command)
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(String(format: "%.1f%%", p.cpuPercent))
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .monospacedDigit()
                                        .contentTransition(.numericText())
                                        .foregroundColor(p.cpuPercent > 50 ? PadStyle.error : (p.cpuPercent > 20 ? PadStyle.warning : PadStyle.primary))
                                        .lineLimit(1)
                                        .frame(width: 46, alignment: .trailing)
                                    Text(String(format: "%.1f%%", p.memPercent))
                                        .font(.system(size: 11, design: .monospaced))
                                        .monospacedDigit()
                                        .contentTransition(.numericText())
                                        .foregroundColor(PadStyle.secondary)
                                        .lineLimit(1)
                                        .frame(width: 42, alignment: .trailing)
                                }
                                .padding(.vertical, 1)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(PadStyle.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(PadStyle.border.opacity(0.4), lineWidth: 0.75)
                        )
                    }
                }
            }
        }
        .padding(12)
        .background(PadStyle.surface)
        .animation(PadStyle.springSmooth, value: latest?.timestamp)
    }

    private func gaugeRow(icon: String, iconColor: Color, title: String, percentage: Double, tint: Color, valueText: String) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(iconColor)
                    .frame(width: 12)
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
            .frame(width: 46, alignment: .leading)

            PadMetricProgressBar(percentage: percentage, tint: tint)

            Text(valueText)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .contentTransition(.numericText())
                .foregroundColor(PadStyle.primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: 146, alignment: .trailing)
        }
    }

    private var latest: ServerMetricsSnapshot? { historyStore.latest }

    private var chartSnapshots: [ServerMetricsSnapshot] {
        let snaps = historyStore.snapshots
        if snaps.count == 1, let first = snaps.first {
            var baseline = first
            baseline.id = UUID()
            baseline.timestamp = first.timestamp.addingTimeInterval(-1.5)
            return [baseline, first]
        }
        return snaps
    }

    private var networkChartUpperBound: Double {
        let peak = chartSnapshots.reduce(0.0) { acc, snap in
            max(acc, snap.networkRxBytesPerSec, snap.networkTxBytesPerSec)
        }
        return max(peak * 1.25, 4096)
    }

    private var cpuColor: Color {
        let cpu = latest?.cpuUsagePercent ?? 0
        if cpu > 80 { return PadStyle.error }
        if cpu > 50 { return PadStyle.warning }
        return PadStyle.success
    }

    private var memColor: Color {
        let mem = latest?.memoryUsagePercent ?? 0
        if mem > 85 { return PadStyle.error }
        if mem > 70 { return PadStyle.warning }
        return PadStyle.accent
    }

    private var swapColor: Color {
        guard let s = latest, s.swapTotalBytes > 0 else { return PadStyle.secondary.opacity(0.5) }
        let usage = s.swapUsagePercent
        if usage > 80 { return PadStyle.error }
        if usage > 50 { return PadStyle.warning }
        return PadStyle.accent.opacity(0.85)
    }

    private var diskColor: Color {
        let usage = latest?.diskUsagePercent ?? 0
        if usage > 85 { return PadStyle.error }
        if usage > 70 { return PadStyle.warning }
        return PadStyle.accent
    }

    private var formattedMemoryShort: String {
        guard let m = latest, m.memoryTotalBytes > 0 else { return "--" }
        let usedGB = Double(m.memoryUsedBytes) / 1073741824.0
        let totalGB = Double(m.memoryTotalBytes) / 1073741824.0
        return String(format: "%.1f/%.0fG (%.0f%%)", usedGB, totalGB, m.memoryUsagePercent)
    }

    private var formattedSwapShort: String {
        guard let s = latest else { return "--" }
        guard s.swapTotalBytes > 0 else { return "0.0/0G (未启用)" }
        let usedGB = Double(s.swapUsedBytes) / 1073741824.0
        let totalGB = Double(s.swapTotalBytes) / 1073741824.0
        if totalGB < 1.0 {
            let usedMB = Double(s.swapUsedBytes) / 1048576.0
            let totalMB = Double(s.swapTotalBytes) / 1048576.0
            return String(format: "%.0f/%.0fM (%.0f%%)", usedMB, totalMB, s.swapUsagePercent)
        }
        return String(format: "%.1f/%.1fG (%.0f%%)", usedGB, totalGB, s.swapUsagePercent)
    }

    private var formattedDiskShort: String {
        guard let d = latest, d.diskTotalBytes > 0 else { return "--" }
        return String(format: "%.0f/%.0fG", Double(d.diskUsedBytes) / 1e9, Double(d.diskTotalBytes) / 1e9)
    }

    private func formatRate(_ b: Double) -> String {
        if b < 1024 { return String(format: "%.0f B/s", b) }
        if b < 1024 * 1024 { return String(format: "%.1f KB/s", b / 1024) }
        return String(format: "%.2f MB/s", b / 1024 / 1024)
    }

    private func formatCompactAxisRate(_ b: Double) -> String {
        if b <= 0 { return "0" }
        if b < 1024 { return String(format: "%.0fB", b) }
        if b < 1024 * 1024 {
            let kb = b / 1024
            return kb >= 10 ? String(format: "%.0fK", kb) : String(format: "%.1fK", kb)
        }
        return String(format: "%.1fM", b / 1024 / 1024)
    }

    private func formatUptime(_ s: UInt64) -> String {
        let days = s / 86400
        let hours = (s % 86400) / 3600
        let mins = (s % 3600) / 60
        if days > 0 { return "运行 \(days)天 \(hours)时" }
        return "运行 \(hours)时 \(mins)分"
    }
}
