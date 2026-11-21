import Foundation

/// launchd 服务状态项：macOS 上 systemd 服务的对应物
/// - `pid`: 运行中的进程号（nil = 未在运行）
/// - `lastExitStatus`: 上次退出码（nil = 无记录）
public struct LaunchdServiceItem: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { label }
    public let label: String       // e.g. "homebrew.mxcl.mysql"
    public let pid: Int?
    public let lastExitStatus: Int?

    public init(label: String, pid: Int?, lastExitStatus: Int?) {
        self.label = label
        self.pid = pid
        self.lastExitStatus = lastExitStatus
    }

    public var isRunning: Bool { pid != nil }

    /// 显示名：去域名前缀，取最后两段（如 homebrew.mxcl.mysql → mxcl.mysql）
    public var displayName: String {
        let parts = label.split(separator: ".")
        if parts.count >= 2 {
            return parts.suffix(2).joined(separator: ".")
        }
        return label
    }

    /// 状态描述：运行中 / 已停止（上次退出码 N）/ 已停止
    public var statusText: String {
        if isRunning { return "运行中" }
        if let code = lastExitStatus, code != 0 {
            return "已停止（退出码 \(code)）"
        }
        return "已停止"
    }
}

/// `launchctl list`（user 域）输出解析器
/// 输出格式：三列制表符分隔 `PID\tStatus\tLabel`，首行为表头；
/// PID 为 "-" 表示服务当前没有运行进程；Status 为上次退出码（"-" 表示无记录）。
public enum LaunchdServiceParser {

    /// 探针命令：列出当前用户域全部 launchd 服务
    public static let probeCommand = "launchctl list"

    public static func parse(_ raw: String) -> [LaunchdServiceItem] {
        var items: [LaunchdServiceItem] = []
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let columns = trimmed.components(separatedBy: "\t")
            guard columns.count >= 3 else { continue }

            let pidColumn = columns[0].trimmingCharacters(in: .whitespaces)
            let statusColumn = columns[1].trimmingCharacters(in: .whitespaces)
            let label = columns[2].trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty, pidColumn != "PID" else { continue } // 跳过表头

            let pid = Int(pidColumn)
            let lastExit = Int(statusColumn)
            items.append(LaunchdServiceItem(label: label, pid: pid, lastExitStatus: lastExit))
        }
        return items
    }

    /// 按关键字过滤（label / 显示名 / 状态 / PID），并保持原有顺序
    public static func filter(_ items: [LaunchdServiceItem], query: String) -> [LaunchdServiceItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return items }
        return items.filter { item in
            item.label.lowercased().contains(trimmed)
                || item.displayName.lowercased().contains(trimmed)
                || item.statusText.lowercased().contains(trimmed)
                || (item.pid.map { "\($0)".contains(trimmed) } ?? false)
        }
    }

    /// 默认关注视图：隐藏 com.apple.* 系统服务，聚焦第三方服务（homebrew 等）
    public static func nonSystemServices(_ items: [LaunchdServiceItem]) -> [LaunchdServiceItem] {
        items.filter { !$0.label.hasPrefix("com.apple.") }
    }
}
