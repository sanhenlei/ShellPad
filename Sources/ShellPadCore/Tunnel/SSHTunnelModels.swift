import Foundation

/// 远程服务器配置来源
public enum TunnelHostSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case custom = "custom"
    case sshConfig = "sshConfig"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .custom: return "手动配置"
        case .sshConfig: return "~/.ssh/config 别名"
        }
    }
}

/// 远程服务器认证方式（密码本身不落盘在资料库同步目录中）
public enum TunnelHostAuthMethod: String, CaseIterable, Codable, Identifiable, Sendable {
    case agent = "agent"
    case privateKey = "privateKey"
    case password = "password"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .agent: return "SSH Agent / 默认密钥"
        case .privateKey: return "指定私钥文件"
        case .password: return "密码认证"
        }
    }

    public var shortLabel: String {
        switch self {
        case .agent: return "Agent/默认密钥"
        case .privateKey: return "私钥"
        case .password: return "密码"
        }
    }
}

/// 用于端口转发的远程 SSH 服务器配置（持久化在 `<library>/tunnels/hosts.json`，不含密码）
public struct TunnelHostProfile: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    public var source: TunnelHostSource
    public var sshConfigAlias: String?
    public var host: String
    public var port: Int
    public var username: String
    public var authMethod: TunnelHostAuthMethod
    public var identityFilePath: String?
    public var proxyJump: String?
    public var forwardAgent: Bool
    public var keepAliveIntervalSeconds: Int

    public init(
        id: UUID = UUID(),
        name: String,
        source: TunnelHostSource = .custom,
        sshConfigAlias: String? = nil,
        host: String = "",
        port: Int = 22,
        username: String = "",
        authMethod: TunnelHostAuthMethod = .agent,
        identityFilePath: String? = nil,
        proxyJump: String? = nil,
        forwardAgent: Bool = false,
        keepAliveIntervalSeconds: Int = 15
    ) {
        self.id = id
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAlias = sshConfigAlias?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = identityFilePath?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedJump = proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines)

        self.source = source
        self.sshConfigAlias = (trimmedAlias?.isEmpty == false) ? trimmedAlias : nil
        self.host = trimmedHost
        self.port = port
        self.username = trimmedUser
        self.authMethod = authMethod
        self.identityFilePath = (trimmedKey?.isEmpty == false) ? trimmedKey : nil
        self.proxyJump = (trimmedJump?.isEmpty == false) ? trimmedJump : nil
        self.forwardAgent = forwardAgent
        self.keepAliveIntervalSeconds = min(max(keepAliveIntervalSeconds, 5), 60)

        if !trimmedName.isEmpty {
            self.name = trimmedName
        } else if let alias = self.sshConfigAlias {
            self.name = alias
        } else {
            self.name = trimmedHost
        }
    }

    /// 配置是否合法（`sshConfig` 模式要求别名非空；`custom` 模式要求主机非空且端口在 1..65535）
    public var isValid: Bool {
        switch source {
        case .sshConfig:
            let alias = sshConfigAlias?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !alias.isEmpty && !alias.contains(where: \.isWhitespace)
        case .custom:
            let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            return !cleanHost.isEmpty && !cleanHost.contains(where: \.isWhitespace) && (1...65535).contains(port)
        }
    }

    /// 展示用的目标地址摘要
    public var displayEndpoint: String {
        switch source {
        case .sshConfig:
            let alias = sshConfigAlias ?? name
            if !host.isEmpty && host != alias {
                let userPrefix = username.isEmpty ? "" : "\(username)@"
                let portSuffix = port == 22 ? "" : ":\(port)"
                return "ssh \(alias) (\(userPrefix)\(host)\(portSuffix))"
            }
            return "ssh \(alias)"
        case .custom:
            let userPrefix = username.isEmpty ? "" : "\(username)@"
            return "\(userPrefix)\(host):\(port)"
        }
    }

    /// 从解析出的 `~/.ssh/config` 主机条目生成服务器配置
    public static func fromSSHConfig(_ entry: SSHConfigHost, asAlias: Bool) -> TunnelHostProfile {
        if asAlias {
            return TunnelHostProfile(
                name: entry.hostPattern,
                source: .sshConfig,
                sshConfigAlias: entry.hostPattern,
                host: entry.hostName,
                port: entry.port,
                username: entry.user,
                authMethod: .agent,
                identityFilePath: entry.identityFile,
                proxyJump: entry.proxyJump.isEmpty ? nil : entry.proxyJump.joined(separator: ","),
                forwardAgent: entry.forwardAgent
            )
        } else {
            let hasKey = !(entry.identityFile ?? "").isEmpty
            return TunnelHostProfile(
                name: entry.hostPattern,
                source: .custom,
                sshConfigAlias: nil,
                host: entry.hostName.isEmpty ? entry.hostPattern : entry.hostName,
                port: entry.port,
                username: entry.user.isEmpty ? NSUserName() : entry.user,
                authMethod: hasKey ? .privateKey : .agent,
                identityFilePath: entry.identityFile,
                proxyJump: entry.proxyJump.isEmpty ? nil : entry.proxyJump.joined(separator: ","),
                forwardAgent: entry.forwardAgent
            )
        }
    }
}

/// SSH 端口转发类型
public enum SSHTunnelType: String, CaseIterable, Codable, Identifiable, Sendable {
    case local = "local"       // -L [bindHost:]bindPort:targetHost:targetPort
    case remote = "remote"     // -R [bindHost:]bindPort:targetHost:targetPort
    case dynamic = "dynamic"   // -D [bindHost:]bindPort (SOCKS5 Proxy)

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .local: return "本地端口转发 (Local -L)"
        case .remote: return "远程端口转发 (Remote -R)"
        case .dynamic: return "动态 SOCKS5 代理 (Dynamic -D)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .local: return "本地 -L"
        case .remote: return "远程 -R"
        case .dynamic: return "SOCKS5 -D"
        }
    }

    public var shortDescription: String {
        switch self {
        case .local: return "将本地端口流量转发至远程内网服务（如访问内网数据库/Web 控制台）"
        case .remote: return "将远程服务器端口流量转发至本机端口（临时内网穿透/回调调试）"
        case .dynamic: return "在本地开放 SOCKS5 代理网关，经 SSH 服务器穿透访问远端内网网段"
        }
    }
}

/// 隧道运行生命周期状态
public enum SSHTunnelState: Sendable, Equatable {
    case stopped
    case starting
    case active
    case failed(String)

    public var isRunning: Bool {
        if case .active = self { return true }
        return false
    }

    /// 进程是否存活且可由用户停止
    public var canStop: Bool {
        switch self {
        case .starting, .active:
            return true
        case .stopped, .failed:
            return false
        }
    }
}

/// SSH 端口转发隧道配置（持久化在 `<library>/tunnels/tunnels.json`）
public struct SSHTunnel: Identifiable, Codable, Sendable, Equatable, Hashable {
    public var id: UUID
    public var name: String
    public var type: SSHTunnelType
    public var hostId: UUID
    public var bindHost: String
    public var bindPort: Int
    public var targetHost: String
    public var targetPort: Int
    public var autoReconnect: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        type: SSHTunnelType = .local,
        hostId: UUID,
        bindHost: String = "127.0.0.1",
        bindPort: Int = 3306,
        targetHost: String = "localhost",
        targetPort: Int = 3306,
        autoReconnect: Bool = false
    ) {
        self.id = id
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBind = bindHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBind = trimmedBind.isEmpty ? "127.0.0.1" : trimmedBind
        self.name = trimmedName.isEmpty ? "\(effectiveBind):\(bindPort)" : trimmedName
        self.type = type
        self.hostId = hostId
        self.bindHost = effectiveBind
        self.bindPort = bindPort
        let trimmedTarget = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetHost = trimmedTarget.isEmpty ? "localhost" : trimmedTarget
        self.targetPort = targetPort
        self.autoReconnect = autoReconnect
    }

    /// OpenSSH `-L`/`-R`/`-D` 主机格式化（IPv6 字面量自动补方括号）
    public static func formatForwardingHost(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(":") && !trimmed.hasPrefix("[") {
            return "[\(trimmed)]"
        }
        return trimmed
    }

    /// OpenSSH 参数片段（如 `-L 127.0.0.1:3306:localhost:3306`）
    public var openSSHSpecifier: String {
        let bHost = Self.formatForwardingHost(bindHost)
        let tHost = Self.formatForwardingHost(targetHost)
        switch type {
        case .local:
            return "-L \(bHost):\(bindPort):\(tHost):\(targetPort)"
        case .remote:
            return "-R \(bHost):\(bindPort):\(tHost):\(targetPort)"
        case .dynamic:
            return "-D \(bHost):\(bindPort)"
        }
    }

    /// 人类可读的转发方向摘要
    public var forwardingSummary: String {
        switch type {
        case .local:
            return "\(bindHost):\(bindPort) ➔ 远程 \(targetHost):\(targetPort)"
        case .remote:
            return "远程 \(bindHost):\(bindPort) ➔ 本地 \(targetHost):\(targetPort)"
        case .dynamic:
            return "SOCKS5 代理监听 \(bindHost):\(bindPort)"
        }
    }

    /// 用于快捷复制的本地连接端点
    public var localConnectEndpoint: String {
        switch type {
        case .local, .dynamic:
            return "\(bindHost):\(bindPort)"
        case .remote:
            return "\(targetHost):\(targetPort)"
        }
    }

    /// 校验端口与地址合法性
    public var isValid: Bool {
        guard (1...65535).contains(bindPort) else { return false }
        let cleanBind = bindHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanBind.isEmpty, !cleanBind.contains(where: \.isWhitespace) else { return false }
        if type == .dynamic {
            return true
        }
        guard (1...65535).contains(targetPort) else { return false }
        let cleanTarget = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return !cleanTarget.isEmpty && !cleanTarget.contains(where: \.isWhitespace)
    }
}

/// 链路诊断单跳结果
public struct SSHHopDiagnosticResult: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let hopIndex: Int
    public let label: String
    public let host: String
    public let port: Int
    public let isReachable: Bool
    public let latencyMs: Int?
    public let hasHostKeyConflict: Bool
    public let message: String

    public init(
        id: UUID = UUID(),
        hopIndex: Int,
        label: String,
        host: String,
        port: Int,
        isReachable: Bool,
        latencyMs: Int? = nil,
        hasHostKeyConflict: Bool = false,
        message: String
    ) {
        self.id = id
        self.hopIndex = hopIndex
        self.label = label
        self.host = host
        self.port = port
        self.isReachable = isReachable
        self.latencyMs = latencyMs
        self.hasHostKeyConflict = hasHostKeyConflict
        self.message = message
    }
}

/// 隧道综合链路诊断报告
public struct SSHTunnelDiagnosticReport: Sendable, Equatable {
    public let tunnelID: UUID
    public let localBindHost: String
    public let localBindPort: Int
    public let isLocalPortAvailable: Bool
    public let localPortMessage: String
    public let sshAuthSockPath: String?
    public let isSSHAuthSockAvailable: Bool
    public let forwardAgentEnabled: Bool
    public let hopResults: [SSHHopDiagnosticResult]
    public let hasHostKeyConflict: Bool
    public let conflictHost: String?
    public let conflictPort: Int?
    public let generatedAt: Date

    public init(
        tunnelID: UUID,
        localBindHost: String,
        localBindPort: Int,
        isLocalPortAvailable: Bool,
        localPortMessage: String,
        sshAuthSockPath: String?,
        isSSHAuthSockAvailable: Bool,
        forwardAgentEnabled: Bool,
        hopResults: [SSHHopDiagnosticResult],
        hasHostKeyConflict: Bool,
        conflictHost: String?,
        conflictPort: Int?,
        generatedAt: Date = Date()
    ) {
        self.tunnelID = tunnelID
        self.localBindHost = localBindHost
        self.localBindPort = localBindPort
        self.isLocalPortAvailable = isLocalPortAvailable
        self.localPortMessage = localPortMessage
        self.sshAuthSockPath = sshAuthSockPath
        self.isSSHAuthSockAvailable = isSSHAuthSockAvailable
        self.forwardAgentEnabled = forwardAgentEnabled
        self.hopResults = hopResults
        self.hasHostKeyConflict = hasHostKeyConflict
        self.conflictHost = conflictHost
        self.conflictPort = conflictPort
        self.generatedAt = generatedAt
    }
}

/// 端口转发错误
public enum SSHTunnelError: LocalizedError, Equatable {
    case invalidConfiguration(String)
    case portConflict(Int)
    case tunnelNotFound
    case hostNotFound
    case hostInUse(Int)
    case processStartFailed(String)
    case passwordRequired(UUID)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let reason):
            return "配置无效：\(reason)"
        case .portConflict(let port):
            return "监听端口 \(port) 与现有隧道冲突，请更换端口或绑定地址"
        case .tunnelNotFound:
            return "未找到指定的端口转发隧道"
        case .hostNotFound:
            return "未找到关联的远程服务器配置"
        case .hostInUse(let count):
            return "该服务器正被 \(count) 条隧道引用"
        case .processStartFailed(let reason):
            return "启动 SSH 隧道失败：\(reason)"
        case .passwordRequired:
            return "该服务器使用密码认证，请输入连接密码"
        }
    }
}
