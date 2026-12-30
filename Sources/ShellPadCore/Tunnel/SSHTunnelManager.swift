import Combine
import Darwin
import Foundation
import os

@_silgen_name("proc_listchildpids")
private func shellpad_tunnel_proc_listchildpids(_ ppid: pid_t, _ buffer: UnsafeMutableRawPointer?, _ buffersize: Int32) -> Int32

/// 端口转发与远程服务器配置管理器：
/// - 持久化路径跟随 `LibraryStore.shared.workdirURL`（`<workdir>/tunnels/`），实现跨设备云盘同步（不含任何密码）
/// - 未配置资料库目录时回退到 `~/Library/Application Support/ShellPad/tunnels/`
/// - 使用 `/usr/bin/ssh` + `LogLevel=DEBUG1` 实时感知连接就绪 + `SSH_ASKPASS` 安全注密 + `exit 255` 指数退避重连
@MainActor
public final class SSHTunnelManager: ObservableObject {
    public static let shared = SSHTunnelManager()

    @Published public private(set) var hosts: [TunnelHostProfile] = []
    @Published public private(set) var tunnels: [SSHTunnel] = []
    @Published public private(set) var activeStates: [UUID: SSHTunnelState] = [:]
    @Published public private(set) var stderrLogs: [UUID: [String]] = [:]
    @Published public private(set) var reconnectAttempts: [UUID: Int] = [:]
    @Published public private(set) var reconnectStatusNotes: [UUID: String] = [:]
    @Published public private(set) var storageDirectoryURL: URL
    @Published public private(set) var isSyncedWithLibrary: Bool

    public static let maxAutoReconnectAttempts = 5
    private static let maxStderrLinesPerTunnel = 200

    public typealias LocalPortBindChecker = @Sendable (_ host: String, _ port: Int) -> (available: Bool, message: String)
    public typealias TCPReachabilityProber = @Sendable (_ host: String, _ port: Int, _ timeoutSeconds: TimeInterval) async -> (reachable: Bool, latencyMs: Int?, message: String)

    private struct TunnelRuntimeResources {
        var logSource: DispatchSourceFileSystemObject?
        var logPath: String?
        var logBuffer = Data()
        var askPassScriptPath: String?
    }

    private struct TunnelStartParameters {
        let host: TunnelHostProfile
        let password: String?
        let customExecutableURL: URL?
        let customArguments: [String]?
    }

    private let fileManager = FileManager.default
    private let secretStore: TunnelSecretStore
    private let baseReconnectDelaySeconds: TimeInterval
    private let maxReconnectDelaySeconds: TimeInterval
    private let tracksLibraryWorkdir: Bool

    private var processes: [UUID: Process] = [:]
    private var stderrPipes: [UUID: Pipe] = [:]
    private var runtimeResources: [UUID: TunnelRuntimeResources] = [:]
    private var lastStartParameters: [UUID: TunnelStartParameters] = [:]
    private var reconnectTasks: [UUID: Task<Void, Never>] = [:]
    private var manualStopIDs: Set<UUID> = []

    private var libraryCancellable: AnyCancellable?
    private var dirWatcher: DispatchSourceFileSystemObject?
    private var watcherCancellable: AnyCancellable?

    private static let directoryDidChangeNotification = Notification.Name("ShellPadTunnelStorageDidChange")

    /// 应用级单例初始化：自动跟随 `LibraryStore.shared.workdirURL`
    public convenience init() {
        let workdir = LibraryStore.shared.workdirURL
        let initialDir = Self.resolveStorageDirectory(for: workdir)
        self.init(
            storageDirectory: initialDir,
            isSyncedWithLibrary: workdir != nil,
            tracksLibraryWorkdir: true,
            secretStore: .shared
        )
    }

    /// 测试/独立目录专用初始化：不绑定 `LibraryStore.shared`
    public convenience init(
        storageDirectory: URL,
        secretStore: TunnelSecretStore? = nil,
        baseReconnectDelaySeconds: TimeInterval = 2.0,
        maxReconnectDelaySeconds: TimeInterval = 30.0
    ) {
        self.init(
            storageDirectory: storageDirectory,
            isSyncedWithLibrary: false,
            tracksLibraryWorkdir: false,
            secretStore: secretStore ?? .shared,
            baseReconnectDelaySeconds: baseReconnectDelaySeconds,
            maxReconnectDelaySeconds: maxReconnectDelaySeconds
        )
    }

    private init(
        storageDirectory: URL,
        isSyncedWithLibrary: Bool,
        tracksLibraryWorkdir: Bool,
        secretStore: TunnelSecretStore,
        baseReconnectDelaySeconds: TimeInterval = 2.0,
        maxReconnectDelaySeconds: TimeInterval = 30.0
    ) {
        self.storageDirectoryURL = storageDirectory.standardizedFileURL
        self.isSyncedWithLibrary = isSyncedWithLibrary
        self.tracksLibraryWorkdir = tracksLibraryWorkdir
        self.secretStore = secretStore
        self.baseReconnectDelaySeconds = max(0.01, baseReconnectDelaySeconds)
        self.maxReconnectDelaySeconds = max(self.baseReconnectDelaySeconds, maxReconnectDelaySeconds)

        if tracksLibraryWorkdir {
            Task { @MainActor [weak self] in
                await self?.initialLoadAsync()
            }
            libraryCancellable = LibraryStore.shared.$workdirURL
                .dropFirst()
                .sink { [weak self] newWorkdir in
                    Task { @MainActor [weak self] in
                        self?.handleLibraryWorkdirChange(newWorkdir)
                    }
                }
        } else {
            try? fileManager.createDirectory(at: self.storageDirectoryURL, withIntermediateDirectories: true)
            reloadFromDisk(forceOverwrite: true)
            startWatchingDirectory()
        }
    }

    private func initialLoadAsync() async {
        let dir = storageDirectoryURL
        let hostsURL = hostsFileURL
        let tunnelsURL = tunnelsFileURL
        let loaded = await Task.detached(priority: .userInitiated) { () -> ([TunnelHostProfile], [SSHTunnel]) in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let h = (try? Data(contentsOf: hostsURL)).flatMap { try? JSONDecoder().decode([TunnelHostProfile].self, from: $0) } ?? []
            let t = (try? Data(contentsOf: tunnelsURL)).flatMap { try? JSONDecoder().decode([SSHTunnel].self, from: $0) } ?? []
            return (h, t)
        }.value

        guard storageDirectoryURL == dir else { return }
        if hosts.isEmpty && !loaded.0.isEmpty { hosts = loaded.0 }
        if tunnels.isEmpty && !loaded.1.isEmpty { tunnels = loaded.1 }
        startWatchingDirectory()
    }

    deinit {
        dirWatcher?.cancel()
    }

    // MARK: - 存储路径解析与资料库联动

    public static var fallbackStorageDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("ShellPad", isDirectory: true)
            .appendingPathComponent("tunnels", isDirectory: true)
    }

    public static func resolveStorageDirectory(for libraryWorkdir: URL?) -> URL {
        if let libraryWorkdir {
            return libraryWorkdir.standardizedFileURL.appendingPathComponent("tunnels", isDirectory: true)
        }
        return fallbackStorageDirectory
    }

    private var hostsFileURL: URL {
        storageDirectoryURL.appendingPathComponent("hosts.json")
    }

    private var tunnelsFileURL: URL {
        storageDirectoryURL.appendingPathComponent("tunnels.json")
    }

    /// 切换资料库工作目录时同步存储位置；首次绑定空资料库目录时自动迁移回退目录中的已有配置
    public func handleLibraryWorkdirChange(_ newWorkdir: URL?) {
        let nextDir = Self.resolveStorageDirectory(for: newWorkdir).standardizedFileURL
        let nextSynced = (newWorkdir != nil)
        guard nextDir != storageDirectoryURL || nextSynced != isSyncedWithLibrary else { return }

        let oldDir = storageDirectoryURL
        let wasFallback = !isSyncedWithLibrary

        try? fileManager.createDirectory(at: nextDir, withIntermediateDirectories: true)

        if wasFallback && nextSynced {
            migrateIfTargetEmpty(from: oldDir, to: nextDir)
        }

        storageDirectoryURL = nextDir
        isSyncedWithLibrary = nextSynced
        reloadFromDisk(forceOverwrite: true)
        startWatchingDirectory()
    }

    private func migrateIfTargetEmpty(from sourceDir: URL, to targetDir: URL) {
        let targetHosts = targetDir.appendingPathComponent("hosts.json")
        let targetTunnels = targetDir.appendingPathComponent("tunnels.json")
        let targetHasAny = fileManager.fileExists(atPath: targetHosts.path) || fileManager.fileExists(atPath: targetTunnels.path)
        guard !targetHasAny else { return }

        let srcHosts = sourceDir.appendingPathComponent("hosts.json")
        let srcTunnels = sourceDir.appendingPathComponent("tunnels.json")
        if fileManager.fileExists(atPath: srcHosts.path) && !hosts.isEmpty {
            try? fileManager.copyItem(at: srcHosts, to: targetHosts)
        }
        if fileManager.fileExists(atPath: srcTunnels.path) && !tunnels.isEmpty {
            try? fileManager.copyItem(at: srcTunnels, to: targetTunnels)
        }
    }

    public func reloadFromDisk(forceOverwrite: Bool = false) {
        let decodedHosts: [TunnelHostProfile] = {
            guard let data = try? Data(contentsOf: hostsFileURL),
                  let items = try? JSONDecoder().decode([TunnelHostProfile].self, from: data) else {
                return []
            }
            return items
        }()
        let decodedTunnels: [SSHTunnel] = {
            guard let data = try? Data(contentsOf: tunnelsFileURL),
                  let items = try? JSONDecoder().decode([SSHTunnel].self, from: data) else {
                return []
            }
            return items
        }()

        if forceOverwrite || decodedHosts != hosts {
            hosts = decodedHosts
        }
        if forceOverwrite || decodedTunnels != tunnels {
            tunnels = decodedTunnels
        }
    }

    private func saveHosts() {
        try? fileManager.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(hosts) {
            try? data.write(to: hostsFileURL, options: .atomic)
        }
    }

    private func saveTunnels() {
        try? fileManager.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(tunnels) {
            try? data.write(to: tunnelsFileURL, options: .atomic)
        }
    }

    private func startWatchingDirectory() {
        dirWatcher?.cancel()
        dirWatcher = nil

        try? fileManager.createDirectory(at: storageDirectoryURL, withIntermediateDirectories: true)
        let descriptor = open(storageDirectoryURL.path, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let notifName = Self.directoryDidChangeNotification
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename, .revoke],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler {
            NotificationCenter.default.post(name: notifName, object: nil)
        }
        source.setCancelHandler {
            close(descriptor)
        }
        source.resume()
        dirWatcher = source

        if watcherCancellable == nil {
            watcherCancellable = NotificationCenter.default.publisher(for: notifName)
                .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.reloadFromDisk(forceOverwrite: false)
                    }
                }
        }
    }

    // MARK: - 远程服务器 CRUD

    public func host(for id: UUID) -> TunnelHostProfile? {
        hosts.first { $0.id == id }
    }

    public func addHost(_ host: TunnelHostProfile, password: String? = nil, persistPassword: Bool = false) throws {
        guard host.isValid else {
            throw SSHTunnelError.invalidConfiguration("服务器地址或 SSH 别名不能为空，端口须在 1~65535 之间")
        }
        hosts.append(host)
        saveHosts()
        if host.authMethod == .password, let password, !password.isEmpty {
            secretStore.setSecret(password, for: host.id, persist: persistPassword)
        }
    }

    public func updateHost(_ host: TunnelHostProfile, password: String? = nil, persistPassword: Bool? = nil) throws {
        guard host.isValid else {
            throw SSHTunnelError.invalidConfiguration("服务器地址或 SSH 别名不能为空，端口须在 1~65535 之间")
        }
        guard let index = hosts.firstIndex(where: { $0.id == host.id }) else {
            throw SSHTunnelError.hostNotFound
        }
        hosts[index] = host
        saveHosts()

        if host.authMethod != .password {
            secretStore.removeSecret(for: host.id)
        } else if let password, !password.isEmpty {
            let persist = persistPassword ?? secretStore.hasPersistedSecret(for: host.id)
            secretStore.setSecret(password, for: host.id, persist: persist)
        }
    }

    /// 删除服务器；若仍有隧道引用且 `force == false` 会抛出 `hostInUse`
    public func deleteHost(id: UUID, force: Bool = false) throws {
        let linked = tunnels.filter { $0.hostId == id }
        if !linked.isEmpty && !force {
            throw SSHTunnelError.hostInUse(linked.count)
        }
        for tunnel in linked {
            deleteTunnel(id: tunnel.id)
        }
        hosts.removeAll { $0.id == id }
        secretStore.removeSecret(for: id)
        saveHosts()
    }

    /// 从 `~/.ssh/config` 解析项快捷导入或复用服务器配置（按别名去重）
    @discardableResult
    public func ensureHostFromSSHConfig(_ entry: SSHConfigHost, asAlias: Bool = true) -> TunnelHostProfile {
        if asAlias, let existing = hosts.first(where: {
            $0.source == .sshConfig && $0.sshConfigAlias?.caseInsensitiveCompare(entry.hostPattern) == .orderedSame
        }) {
            return existing
        }
        if !asAlias, let existing = hosts.first(where: {
            $0.source == .custom
                && $0.name.caseInsensitiveCompare(entry.hostPattern) == .orderedSame
                && $0.host.caseInsensitiveCompare(entry.hostName) == .orderedSame
        }) {
            return existing
        }
        let created = TunnelHostProfile.fromSSHConfig(entry, asAlias: asAlias)
        hosts.append(created)
        saveHosts()
        return created
    }

    /// 批量导入 `~/.ssh/config` 条目，返回新增数量
    @discardableResult
    public func importFromSSHConfig(_ entries: [SSHConfigHost], asAlias: Bool = true) -> Int {
        var added = 0
        for entry in entries {
            let alreadyExists: Bool
            if asAlias {
                alreadyExists = hosts.contains {
                    $0.source == .sshConfig && $0.sshConfigAlias?.caseInsensitiveCompare(entry.hostPattern) == .orderedSame
                }
            } else {
                alreadyExists = hosts.contains {
                    $0.source == .custom && $0.name.caseInsensitiveCompare(entry.hostPattern) == .orderedSame
                }
            }
            guard !alreadyExists else { continue }
            hosts.append(TunnelHostProfile.fromSSHConfig(entry, asAlias: asAlias))
            added += 1
        }
        if added > 0 {
            saveHosts()
        }
        return added
    }

    // MARK: - 隧道 CRUD

    public func tunnels(forHost hostId: UUID) -> [SSHTunnel] {
        tunnels.filter { $0.hostId == hostId }
    }

    public func state(for tunnelId: UUID) -> SSHTunnelState {
        activeStates[tunnelId] ?? .stopped
    }

    public var runningTunnelCount: Int {
        tunnels.filter { state(for: $0.id).isRunning }.count
    }

    public func addTunnel(_ tunnel: SSHTunnel) throws {
        guard tunnel.isValid else {
            throw SSHTunnelError.invalidConfiguration("端口必须在 1 ~ 65535 范围内且地址不能为空")
        }
        if tunnels.contains(where: { Self.hasPortConflict(tunnel, existing: $0) }) {
            throw SSHTunnelError.portConflict(tunnel.bindPort)
        }
        tunnels.append(tunnel)
        saveTunnels()
    }

    public func updateTunnel(_ tunnel: SSHTunnel) throws {
        guard tunnel.isValid else {
            throw SSHTunnelError.invalidConfiguration("端口必须在 1 ~ 65535 范围内且地址不能为空")
        }
        if tunnels.contains(where: { Self.hasPortConflict(tunnel, existing: $0) }) {
            throw SSHTunnelError.portConflict(tunnel.bindPort)
        }
        guard let index = tunnels.firstIndex(where: { $0.id == tunnel.id }) else {
            throw SSHTunnelError.tunnelNotFound
        }
        tunnels[index] = tunnel
        saveTunnels()
    }

    public func deleteTunnel(id: UUID) {
        stopTunnel(id: id)
        tunnels.removeAll { $0.id == id }
        activeStates.removeValue(forKey: id)
        stderrLogs.removeValue(forKey: id)
        reconnectAttempts.removeValue(forKey: id)
        reconnectStatusNotes.removeValue(forKey: id)
        lastStartParameters.removeValue(forKey: id)
        saveTunnels()
    }

    // MARK: - 端口冲突与命令构建（纯函数）

    nonisolated private static func normalizeBindHost(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == "localhost" ? "127.0.0.1" : trimmed
    }

    nonisolated private static func isWildcardBindHost(_ host: String) -> Bool {
        host == "0.0.0.0" || host == "::" || host == "[::]" || host == "*"
    }

    /// 校验两条隧道是否发生监听端口冲突（`-L`/`-D` 共享本机端口空间；`-R` 按远程服务器 `hostId` 隔离）
    nonisolated public static func hasPortConflict(_ candidate: SSHTunnel, existing: SSHTunnel) -> Bool {
        guard candidate.id != existing.id,
              candidate.bindPort == existing.bindPort else {
            return false
        }
        let candHost = normalizeBindHost(candidate.bindHost)
        let existHost = normalizeBindHost(existing.bindHost)
        let hostOverlaps = candHost == existHost || isWildcardBindHost(candHost) || isWildcardBindHost(existHost)
        guard hostOverlaps else {
            return false
        }
        let candidateIsRemote = candidate.type == .remote
        let existingIsRemote = existing.type == .remote
        guard candidateIsRemote == existingIsRemote else {
            return false
        }
        return candidateIsRemote ? (candidate.hostId == existing.hostId) : true
    }

    nonisolated public static func expandPath(_ path: String) -> String {
        if path.hasPrefix("~/") {
            return FileManager.default.homeDirectoryForCurrentUser.path + "/" + String(path.dropFirst(2))
        }
        if path == "~" {
            return FileManager.default.homeDirectoryForCurrentUser.path
        }
        return path
    }

    /// 组装标准 OpenSSH 端口转发参数
    nonisolated public static func buildSSHArguments(
        tunnel: SSHTunnel,
        host: TunnelHostProfile,
        useAskPass: Bool = false
    ) -> [String] {
        let interval = min(max(host.keepAliveIntervalSeconds, 5), 60)
        var args = [
            "-N",
            "-T",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ConnectTimeout=10",
            "-o", "TCPKeepAlive=yes",
            "-o", "ServerAliveInterval=\(interval)",
            "-o", "ServerAliveCountMax=10",
            "-o", "StrictHostKeyChecking=accept-new",
        ]

        if useAskPass {
            args.append(contentsOf: ["-o", "NumberOfPasswordPrompts=1"])
        } else if host.authMethod != .password {
            args.append(contentsOf: ["-o", "BatchMode=yes"])
        }

        let bHost = SSHTunnel.formatForwardingHost(tunnel.bindHost)
        let tHost = SSHTunnel.formatForwardingHost(tunnel.targetHost)
        switch tunnel.type {
        case .local:
            args.append(contentsOf: ["-L", "\(bHost):\(tunnel.bindPort):\(tHost):\(tunnel.targetPort)"])
        case .remote:
            args.append(contentsOf: ["-R", "\(bHost):\(tunnel.bindPort):\(tHost):\(tunnel.targetPort)"])
        case .dynamic:
            args.append(contentsOf: ["-D", "\(bHost):\(tunnel.bindPort)"])
        }

        switch host.source {
        case .sshConfig:
            if host.forwardAgent {
                args.append(contentsOf: ["-o", "ForwardAgent=yes"])
            }
            let alias = host.sshConfigAlias ?? host.name
            args.append(alias)
        case .custom:
            if host.authMethod == .privateKey,
               let keyPath = host.identityFilePath,
               !keyPath.isEmpty {
                args.append(contentsOf: ["-i", expandPath(keyPath), "-o", "IdentitiesOnly=yes"])
            }
            if let jump = host.proxyJump, !jump.isEmpty {
                args.append(contentsOf: ["-J", jump])
            }
            if host.forwardAgent {
                args.append(contentsOf: ["-o", "ForwardAgent=yes"])
            }
            if host.port != 22 {
                args.append(contentsOf: ["-p", "\(host.port)"])
            }
            let destHost = SSHTunnel.formatForwardingHost(host.host)
            if host.username.isEmpty {
                args.append(destHost)
            } else {
                args.append("\(host.username)@\(destHost)")
            }
        }

        return args
    }

    /// 为单个交互式 SSH 会话生成短路径 ControlMaster socket（避开 macOS `sun_path` 104 字节限制）
    nonisolated public static func makeControlSocketPath(id: UUID = UUID()) -> String {
        let dir = "/tmp/sp-\(getuid())"
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir) {
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir)
        }
        let shortID = id.uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        return "\(dir)/cm-\(shortID).sock"
    }

    /// 组装交互式远程终端 SSH 参数（保留 PTY 与手动输入密码/2FA 能力）
    nonisolated public static func buildInteractiveSSHArguments(
        for host: TunnelHostProfile,
        useAskPass: Bool = false,
        controlPath: String? = nil
    ) -> [String] {
        let interval = min(max(host.keepAliveIntervalSeconds, 5), 60)
        var args = [
            "-o", "TCPKeepAlive=yes",
            "-o", "ServerAliveInterval=\(interval)",
            "-o", "ServerAliveCountMax=10",
            "-o", "StrictHostKeyChecking=accept-new",
        ]

        if let controlPath, !controlPath.isEmpty {
            args.append(contentsOf: [
                "-o", "ControlMaster=auto",
                "-o", "ControlPath=\(controlPath)",
                "-o", "ControlPersist=no",
            ])
        }

        if useAskPass {
            args.append(contentsOf: ["-o", "NumberOfPasswordPrompts=1"])
        }

        switch host.source {
        case .sshConfig:
            if host.forwardAgent {
                args.append(contentsOf: ["-o", "ForwardAgent=yes"])
            }
            let alias = host.sshConfigAlias ?? host.name
            args.append(alias)
        case .custom:
            if host.authMethod == .privateKey,
               let keyPath = host.identityFilePath,
               !keyPath.isEmpty {
                args.append(contentsOf: ["-i", expandPath(keyPath), "-o", "IdentitiesOnly=yes"])
            }
            if let jump = host.proxyJump, !jump.isEmpty {
                args.append(contentsOf: ["-J", jump])
            }
            if host.forwardAgent {
                args.append(contentsOf: ["-o", "ForwardAgent=yes"])
            }
            if host.port != 22 {
                args.append(contentsOf: ["-p", "\(host.port)"])
            }
            let destHost = SSHTunnel.formatForwardingHost(host.host)
            if host.username.isEmpty {
                args.append(destHost)
            } else {
                args.append("\(host.username)@\(destHost)")
            }
        }

        return args
    }

    /// 组装 `/usr/bin/sftp` 连接参数：
    /// - 若传入 `controlPath` 且 socket 已建立，则走复用通道免二次认证；
    /// - 否则走独立连接，按 `host` 配置认证方式（默认加 `BatchMode=yes` 防止非交互阻塞）。
    nonisolated public static func buildSFTPArguments(
        for host: TunnelHostProfile,
        controlPath: String? = nil,
        useAskPass: Bool = false,
        batchFilePath: String? = nil
    ) -> [String] {
        var args = [
            "-o", "ConnectTimeout=10",
            "-o", "StrictHostKeyChecking=accept-new",
        ]

        if let batchFilePath, !batchFilePath.isEmpty {
            args.append(contentsOf: ["-b", batchFilePath])
        }

        if let controlPath, !controlPath.isEmpty {
            args.append(contentsOf: [
                "-o", "ControlMaster=no",
                "-o", "ControlPath=\(controlPath)",
                "-o", "BatchMode=yes",
            ])
        } else if useAskPass {
            args.append(contentsOf: ["-o", "NumberOfPasswordPrompts=1"])
        } else {
            args.append(contentsOf: ["-o", "BatchMode=yes"])
        }

        switch host.source {
        case .sshConfig:
            if host.forwardAgent {
                args.append(contentsOf: ["-o", "ForwardAgent=yes"])
            }
            let alias = host.sshConfigAlias ?? host.name
            args.append(alias)
        case .custom:
            if controlPath == nil {
                if host.authMethod == .privateKey,
                   let keyPath = host.identityFilePath,
                   !keyPath.isEmpty {
                    args.append(contentsOf: ["-i", expandPath(keyPath), "-o", "IdentitiesOnly=yes"])
                }
                if let jump = host.proxyJump, !jump.isEmpty {
                    args.append(contentsOf: ["-J", jump])
                }
            }
            if host.forwardAgent {
                args.append(contentsOf: ["-o", "ForwardAgent=yes"])
            }
            if host.port != 22 {
                args.append(contentsOf: ["-P", "\(host.port)"])
            }
            let destHost = SSHTunnel.formatForwardingHost(host.host)
            if host.username.isEmpty {
                args.append(destHost)
            } else {
                args.append("\(host.username)@\(destHost)")
            }
        }

        return args
    }

    /// 生成便于用户复制到终端执行或预览的完整 `ssh` 命令字符串
    nonisolated public static func displaySSHCommand(tunnel: SSHTunnel, host: TunnelHostProfile) -> String {
        let args = buildSSHArguments(tunnel: tunnel, host: host, useAskPass: false)
        let escaped = args.map { arg -> String in
            if arg.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) {
                return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
            }
            return arg
        }
        return (["ssh"] + escaped).joined(separator: " ")
    }

    nonisolated public static func isTunnelLogLineReady(_ rawLine: String) -> Bool {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return false }
        return line.contains("Entering interactive session.")
            || line.contains("Local forwarding listening on")
            || line.contains("All remote forwarding requests processed")
            || line.contains("pledge: network")
            || line.contains("mux_client_request_session: master session id:")
            || line.contains("mux_client_forward:")
    }

    nonisolated public static func reconnectBackoffDelaySeconds(
        attempt: Int,
        baseDelay: TimeInterval = 2.0,
        maxDelay: TimeInterval = 30.0
    ) -> TimeInterval {
        let clampedAttempt = max(1, attempt)
        let multiplier = pow(2.0, Double(clampedAttempt - 1))
        return min(maxDelay, max(0.01, baseDelay) * multiplier)
    }

    // MARK: - 密码访问（代理至本机 TunnelSecretStore）

    public func hasSavedPassword(for hostId: UUID) -> Bool {
        secretStore.secret(for: hostId) != nil
    }

    public func hasPersistedPassword(for hostId: UUID) -> Bool {
        secretStore.hasPersistedSecret(for: hostId)
    }

    // MARK: - 隧道进程生命周期

    public func startTunnel(id: UUID, password: String? = nil, persistPassword: Bool? = nil) throws {
        guard let tunnel = tunnels.first(where: { $0.id == id }) else {
            throw SSHTunnelError.tunnelNotFound
        }
        guard let host = hosts.first(where: { $0.id == tunnel.hostId }) else {
            throw SSHTunnelError.hostNotFound
        }

        let resolvedSecret: String?
        if let password, !password.isEmpty {
            if let persist = persistPassword {
                secretStore.setSecret(password, for: host.id, persist: persist)
            }
            resolvedSecret = password
        } else {
            resolvedSecret = secretStore.secret(for: host.id)
        }

        if host.authMethod == .password && (resolvedSecret?.isEmpty ?? true) {
            throw SSHTunnelError.passwordRequired(host.id)
        }

        try startTunnelInternal(
            id: id,
            tunnel: tunnel,
            host: host,
            password: resolvedSecret,
            isAutoReconnectAttempt: false
        )
    }

    private func startTunnelInternal(
        id: UUID,
        tunnel: SSHTunnel,
        host: TunnelHostProfile,
        password: String?,
        isAutoReconnectAttempt: Bool
    ) throws {
        guard tunnel.isValid, host.isValid else {
            throw SSHTunnelError.invalidConfiguration("端口或服务器地址配置无效")
        }

        let preservedAttempt = isAutoReconnectAttempt ? (reconnectAttempts[id] ?? 0) : 0
        stopTunnelProcessOnly(id: id)
        manualStopIDs.remove(id)
        if !isAutoReconnectAttempt {
            reconnectAttempts[id] = 0
            reconnectStatusNotes.removeValue(forKey: id)
            stderrLogs[id] = []
        } else {
            reconnectAttempts[id] = preservedAttempt
        }
        activeStates[id] = .starting

        lastStartParameters[id] = TunnelStartParameters(
            host: host,
            password: password,
            customExecutableURL: nil,
            customArguments: nil
        )

        let logPath = fileManager.temporaryDirectory
            .appendingPathComponent("shellpad-tun-\(UUID().uuidString).log")
            .path
        let logFd = open(logPath, O_RDONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        let extraOptions = logFd >= 0 ? ["-o", "LogLevel=DEBUG1", "-E", logPath] : []

        var askPassPath: String? = nil
        var environment = ProcessInfo.processInfo.environment
        let useAskPass = (password?.isEmpty == false)
        if let password, !password.isEmpty {
            let scriptURL = fileManager.temporaryDirectory
                .appendingPathComponent("shellpad-askpass-\(UUID().uuidString).sh")
            let scriptBody = "#!/bin/sh\nprintf '%s\\n' \"$SHELLPAD_SSH_SECRET\"\n"
            try Data(scriptBody.utf8).write(to: scriptURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            askPassPath = scriptURL.path
            environment["SSH_ASKPASS"] = scriptURL.path
            environment["SSH_ASKPASS_REQUIRE"] = "force"
            environment["DISPLAY"] = environment["DISPLAY"] ?? "shellpad:0"
            environment["SHELLPAD_SSH_SECRET"] = password
        }

        let sshArgs = extraOptions + Self.buildSSHArguments(tunnel: tunnel, host: host, useAskPass: useAskPass)
        var resources = TunnelRuntimeResources(
            logPath: logFd >= 0 ? logPath : nil,
            askPassScriptPath: askPassPath
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = sshArgs
        process.environment = environment

        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice

        if logFd >= 0 {
            let expectedProcessID = ObjectIdentifier(process)
            let logSource = Self.makeLogDispatchSource(
                manager: self,
                id: id,
                logFd: logFd,
                logPath: logPath,
                expectedProcessID: expectedProcessID
            )
            resources.logSource = logSource
            logSource.resume()
        }

        stderrPipes[id] = pipe
        processes[id] = process
        runtimeResources[id] = resources

        Self.attachStderrAndTerminationHandlers(
            manager: self,
            id: id,
            process: process,
            pipe: pipe,
            logFd: logFd
        )

        do {
            try process.run()
            if logFd < 0 {
                activeStates[id] = .active
            } else {
                drainTunnelLog(id: id, fd: logFd, expectedProcessID: ObjectIdentifier(process))
            }
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            cleanupTunnelResources(for: id)
            processes.removeValue(forKey: id)
            stderrPipes.removeValue(forKey: id)
            activeStates[id] = .failed(error.localizedDescription)
            throw SSHTunnelError.processStartFailed(error.localizedDescription)
        }
    }

    public func stopTunnel(id: UUID) {
        manualStopIDs.insert(id)
        stopTunnelProcessOnly(id: id)
        reconnectAttempts[id] = 0
        reconnectStatusNotes.removeValue(forKey: id)
        activeStates[id] = .stopped
    }

    public func stopAll() {
        for id in Set(processes.keys).union(reconnectTasks.keys) {
            manualStopIDs.insert(id)
        }
        for (_, task) in reconnectTasks {
            task.cancel()
        }
        reconnectTasks.removeAll()
        for (_, pipe) in stderrPipes {
            pipe.fileHandleForReading.readabilityHandler = nil
        }
        for (id, proc) in processes {
            proc.terminationHandler = nil
            Self.terminateTunnelProcessTree(proc)
            cleanupTunnelResources(for: id)
            activeStates[id] = .stopped
        }
        processes.removeAll()
        stderrPipes.removeAll()
        reconnectStatusNotes.removeAll()
    }

    private func stopTunnelProcessOnly(id: UUID) {
        reconnectTasks.removeValue(forKey: id)?.cancel()
        if let pipe = stderrPipes.removeValue(forKey: id) {
            pipe.fileHandleForReading.readabilityHandler = nil
        }
        if let proc = processes.removeValue(forKey: id) {
            proc.terminationHandler = nil
            Self.terminateTunnelProcessTree(proc)
        }
        cleanupTunnelResources(for: id)
    }

    private func cleanupTunnelResources(for id: UUID) {
        guard let res = runtimeResources.removeValue(forKey: id) else { return }
        res.logSource?.cancel()
        if res.logSource == nil, let logPath = res.logPath {
            unlink(logPath)
        }
        if let askPassPath = res.askPassScriptPath {
            unlink(askPassPath)
        }
    }

    private func drainTunnelLog(id: UUID, fd: Int32, expectedProcessID: ObjectIdentifier) {
        guard processes[id].map(ObjectIdentifier.init) == expectedProcessID,
              var res = runtimeResources[id] else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let bytesRead = read(fd, &buffer, buffer.count)
            if bytesRead > 0 {
                res.logBuffer.append(contentsOf: buffer.prefix(bytesRead))
                if res.logBuffer.count > 16_384 {
                    res.logBuffer = Data(res.logBuffer.suffix(16_384))
                }
            } else if bytesRead < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        let text = String(decoding: res.logBuffer, as: UTF8.self)
        if activeStates[id] == .starting {
            for line in text.components(separatedBy: .newlines) where Self.isTunnelLogLineReady(line) {
                activeStates[id] = .active
                reconnectAttempts[id] = 0
                reconnectStatusNotes.removeValue(forKey: id)
                if let askPassPath = res.askPassScriptPath {
                    unlink(askPassPath)
                    res.askPassScriptPath = nil
                }
                break
            }
        }
        runtimeResources[id] = res
    }

    private func consumeTunnelLogDiagnostics(id: UUID) -> String {
        guard let res = runtimeResources[id] else { return "" }
        let text = String(decoding: res.logBuffer, as: UTF8.self)
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                !line.isEmpty
                    && !line.hasPrefix("debug1:")
                    && !line.hasPrefix("debug2:")
                    && !line.hasPrefix("debug3:")
                    && !line.hasPrefix("OpenSSH_")
                    && !line.hasPrefix("Warning: Permanently added ")
            }
        return lines.joined(separator: "\n")
    }

    public func stderrLogText(for tunnelId: UUID) -> String {
        (stderrLogs[tunnelId] ?? []).joined(separator: "\n")
    }

    public func clearStderrLog(for tunnelId: UUID) {
        stderrLogs[tunnelId] = []
    }

    private func appendStderrChunk(_ chunkText: String, for tunnelId: UUID) {
        let lines = chunkText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return }
        var current = stderrLogs[tunnelId] ?? []
        current.append(contentsOf: lines)
        if current.count > Self.maxStderrLinesPerTunnel {
            current = Array(current.suffix(Self.maxStderrLinesPerTunnel))
        }
        stderrLogs[tunnelId] = current
    }

    private func scheduleAutoReconnectIfNeeded(tunnelId: UUID, exitCode: Int32, failureDetail: String) {
        let tunnel = tunnels.first { $0.id == tunnelId }
        let autoReconnect = tunnel?.autoReconnect ?? false
        let shouldSuppressReconnect = manualStopIDs.contains(tunnelId)
            || !autoReconnect
            || exitCode != 255
            || Self.isPermanentTunnelFailure(failureDetail)
            || lastStartParameters[tunnelId] == nil

        guard !shouldSuppressReconnect else {
            reconnectStatusNotes.removeValue(forKey: tunnelId)
            activeStates[tunnelId] = .failed(failureDetail)
            return
        }

        let nextAttempt = (reconnectAttempts[tunnelId] ?? 0) + 1
        guard nextAttempt <= Self.maxAutoReconnectAttempts else {
            reconnectStatusNotes.removeValue(forKey: tunnelId)
            activeStates[tunnelId] = .failed("自动重连已达上限 (\(Self.maxAutoReconnectAttempts) 次): \(failureDetail)")
            return
        }

        reconnectAttempts[tunnelId] = nextAttempt
        let delay = Self.reconnectBackoffDelaySeconds(
            attempt: nextAttempt,
            baseDelay: baseReconnectDelaySeconds,
            maxDelay: maxReconnectDelaySeconds
        )
        let delayLabel = delay >= 1 ? "\(Int(delay.rounded()))s" : "\(Int((delay * 1000).rounded()))ms"
        let note = "连接中断 (exit 255)，\(delayLabel) 后第 \(nextAttempt)/\(Self.maxAutoReconnectAttempts) 次自动重连…"
        reconnectStatusNotes[tunnelId] = note
        appendStderrChunk("[ShellPad] \(note)", for: tunnelId)
        activeStates[tunnelId] = .starting

        reconnectTasks[tunnelId]?.cancel()
        reconnectTasks[tunnelId] = Task { @MainActor [weak self] in
            let nanos = UInt64(max(0.01, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard let self, !Task.isCancelled, !self.manualStopIDs.contains(tunnelId) else { return }
            guard let params = self.lastStartParameters[tunnelId],
                  let currentTunnel = self.tunnels.first(where: { $0.id == tunnelId }) else { return }
            do {
                if let customExe = params.customExecutableURL {
                    try self.startCustomProcessInternal(
                        id: tunnelId,
                        executableURL: customExe,
                        arguments: params.customArguments ?? [],
                        host: params.host,
                        isAutoReconnectAttempt: true
                    )
                } else {
                    try self.startTunnelInternal(
                        id: tunnelId,
                        tunnel: currentTunnel,
                        host: params.host,
                        password: params.password,
                        isAutoReconnectAttempt: true
                    )
                }
            } catch {
                self.reconnectStatusNotes.removeValue(forKey: tunnelId)
                self.activeStates[tunnelId] = .failed(error.localizedDescription)
            }
        }
    }

    nonisolated private static func isPermanentTunnelFailure(_ detail: String) -> Bool {
        let lower = detail.lowercased()
        return lower.contains("address already in use")
            || lower.contains("host key verification failed")
            || lower.contains("remote host identification has changed")
            || lower.contains("permission denied")
    }

    /// 测试专用：启动自定义进程验证 stderr 收集与 exit 255 自动重连退避
    func startCustomProcessForTesting(
        id: UUID,
        executableURL: URL,
        arguments: [String],
        host: TunnelHostProfile
    ) throws {
        try startCustomProcessInternal(
            id: id,
            executableURL: executableURL,
            arguments: arguments,
            host: host,
            isAutoReconnectAttempt: false
        )
    }

    private func startCustomProcessInternal(
        id: UUID,
        executableURL: URL,
        arguments: [String],
        host: TunnelHostProfile,
        isAutoReconnectAttempt: Bool
    ) throws {
        guard tunnels.contains(where: { $0.id == id }) else {
            throw SSHTunnelError.tunnelNotFound
        }
        let preservedAttempt = isAutoReconnectAttempt ? (reconnectAttempts[id] ?? 0) : 0
        stopTunnelProcessOnly(id: id)
        manualStopIDs.remove(id)
        if !isAutoReconnectAttempt {
            reconnectAttempts[id] = 0
            reconnectStatusNotes.removeValue(forKey: id)
            stderrLogs[id] = []
        } else {
            reconnectAttempts[id] = preservedAttempt
        }
        lastStartParameters[id] = TunnelStartParameters(
            host: host,
            password: nil,
            customExecutableURL: executableURL,
            customArguments: arguments
        )
        activeStates[id] = .starting

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice

        stderrPipes[id] = pipe
        processes[id] = process
        Self.attachStderrAndTerminationHandlers(
            manager: self,
            id: id,
            process: process,
            pipe: pipe,
            logFd: -1
        )
        try process.run()
    }

    nonisolated private static func makeLogDispatchSource(
        manager: SSHTunnelManager,
        id: UUID,
        logFd: Int32,
        logPath: String,
        expectedProcessID: ObjectIdentifier
    ) -> DispatchSourceFileSystemObject {
        let logSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: logFd,
            eventMask: [.write, .extend, .attrib],
            queue: DispatchQueue.global(qos: .utility)
        )
        logSource.setEventHandler { [weak manager] in
            Task { @MainActor [weak manager] in
                manager?.drainTunnelLog(id: id, fd: logFd, expectedProcessID: expectedProcessID)
            }
        }
        logSource.setCancelHandler {
            Darwin.close(logFd)
            unlink(logPath)
        }
        return logSource
    }

    nonisolated private static func attachStderrAndTerminationHandlers(
        manager: SSHTunnelManager,
        id: UUID,
        process: Process,
        pipe: Pipe,
        logFd: Int32
    ) {
        let stderrBuffer = OSAllocatedUnfairLock(initialState: Data())
        pipe.fileHandleForReading.readabilityHandler = { [weak manager] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            stderrBuffer.withLock { buf in
                buf.append(chunk)
                if buf.count > 8192 {
                    buf = Data(buf.suffix(8192))
                }
            }
            if let text = String(data: chunk, encoding: .utf8), !text.isEmpty {
                Task { @MainActor [weak manager] in
                    manager?.appendStderrChunk(text, for: id)
                }
            }
        }

        process.terminationHandler = { [weak manager] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            let remaining = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            let stderrData = stderrBuffer.withLock { buf -> Data in
                if !remaining.isEmpty {
                    buf.append(remaining)
                    if buf.count > 8192 { buf = Data(buf.suffix(8192)) }
                }
                return buf
            }
            let procID = ObjectIdentifier(proc)
            let status = proc.terminationStatus
            Task { @MainActor [weak manager] in
                guard let manager, manager.processes[id].map(ObjectIdentifier.init) == procID else { return }
                if logFd >= 0 {
                    manager.drainTunnelLog(id: id, fd: logFd, expectedProcessID: procID)
                }
                let logDiagnostics = manager.consumeTunnelLogDiagnostics(id: id)
                manager.cleanupTunnelResources(for: id)
                manager.processes.removeValue(forKey: id)
                manager.stderrPipes.removeValue(forKey: id)

                let errString = String(data: stderrData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !errString.isEmpty {
                    manager.appendStderrChunk(errString, for: id)
                }
                if status != 0 {
                    let detail = !errString.isEmpty ? errString : logDiagnostics
                    let reason = detail.isEmpty ? "进程异常退出 (状态码 \(status))" : detail
                    manager.scheduleAutoReconnectIfNeeded(tunnelId: id, exitCode: status, failureDetail: reason)
                } else {
                    manager.reconnectAttempts[id] = 0
                    manager.reconnectStatusNotes.removeValue(forKey: id)
                    manager.activeStates[id] = .stopped
                }
            }
        }
    }

    // MARK: - 链路与连通性诊断

    nonisolated public static func checkLocalPortAvailability(host: String, port: Int) -> (available: Bool, message: String) {
        guard (1...65535).contains(port) else {
            return (false, "端口 \(port) 超出合法范围 (1-65535)")
        }
        var cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHost.hasPrefix("[") && cleanHost.hasSuffix("]") && cleanHost.count >= 2 {
            cleanHost = String(cleanHost.dropFirst().dropLast())
        }
        if cleanHost.isEmpty || cleanHost == "localhost" {
            cleanHost = "127.0.0.1"
        }

        let isIPv6 = cleanHost.contains(":")
        let family = isIPv6 ? AF_INET6 : AF_INET
        let sock = Darwin.socket(family, SOCK_STREAM, 0)
        guard sock >= 0 else {
            return (false, "无法创建测试套接字 (errno=\(errno))")
        }
        defer { Darwin.close(sock) }

        let bindResult: Int32
        if isIPv6 {
            var addr = sockaddr_in6()
            addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = UInt16(port).bigEndian
            if cleanHost == "::" {
                addr.sin6_addr = in6addr_any
            } else {
                var in6 = in6_addr()
                guard inet_pton(AF_INET6, cleanHost, &in6) == 1 else {
                    return (false, "无效的 IPv6 本地监听地址: \(cleanHost)")
                }
                addr.sin6_addr = in6
            }
            bindResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        } else {
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(port).bigEndian
            if cleanHost == "0.0.0.0" || cleanHost == "*" {
                addr.sin_addr.s_addr = INADDR_ANY.bigEndian
            } else {
                var in4 = in_addr()
                guard inet_pton(AF_INET, cleanHost, &in4) == 1 else {
                    return (false, "无效的 IPv4 本地监听地址: \(cleanHost)")
                }
                addr.sin_addr = in4
            }
            bindResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        if bindResult == 0 {
            return (true, "本地端口 \(cleanHost):\(port) 可绑定")
        }
        let err = errno
        if err == EADDRINUSE {
            return (false, "本地端口 \(cleanHost):\(port) 已被占用 (EADDRINUSE)")
        }
        if err == EACCES {
            return (false, "绑定本地端口 \(cleanHost):\(port) 权限不足 (EACCES)")
        }
        return (false, "绑定本地端口 \(cleanHost):\(port) 失败 (errno=\(err))")
    }

    nonisolated public static func probeTCPReachability(
        host: String,
        port: Int,
        timeoutSeconds: TimeInterval = 2.5
    ) async -> (reachable: Bool, latencyMs: Int?, message: String) {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !cleanHost.isEmpty, (1...65535).contains(port) else {
            return (false, nil, "无效的主机或端口: \(host):\(port)")
        }

        return await Task.detached(priority: .utility) {
            let startNs = DispatchTime.now().uptimeNanoseconds
            var hints = addrinfo(
                ai_flags: 0,
                ai_family: AF_UNSPEC,
                ai_socktype: SOCK_STREAM,
                ai_protocol: IPPROTO_TCP,
                ai_addrlen: 0,
                ai_canonname: nil,
                ai_addr: nil,
                ai_next: nil
            )
            var resultPtr: UnsafeMutablePointer<addrinfo>?
            let gaiErr = getaddrinfo(cleanHost, String(port), &hints, &resultPtr)
            guard gaiErr == 0, let firstAddr = resultPtr else {
                let errMsg = gaiErr != 0 ? String(cString: gai_strerror(gaiErr)) : "DNS 解析失败"
                return (false, nil, "域名解析失败: \(errMsg)")
            }
            defer { freeaddrinfo(resultPtr) }

            var current: UnsafeMutablePointer<addrinfo>? = firstAddr
            var lastError = "连接不可达"
            let timeoutMs = Int32(max(100, min(10_000, Int(timeoutSeconds * 1000))))

            while let info = current {
                let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
                if fd >= 0 {
                    let flags = fcntl(fd, F_GETFL, 0)
                    _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
                    let rc = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
                    if rc == 0 {
                        let ms = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
                        Darwin.close(fd)
                        return (true, ms, "TCP 可达 (\(ms) ms)")
                    }
                    if errno == EINPROGRESS {
                        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        let pollRc = Darwin.poll(&pfd, 1, timeoutMs)
                        if pollRc > 0 {
                            var soError: Int32 = 0
                            var soLen = socklen_t(MemoryLayout<Int32>.size)
                            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &soLen)
                            if soError == 0 {
                                let ms = max(1, Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000))
                                Darwin.close(fd)
                                return (true, ms, "TCP 可达 (\(ms) ms)")
                            }
                            lastError = String(cString: strerror(soError))
                        } else if pollRc == 0 {
                            lastError = "TCP 连接超时"
                        } else {
                            lastError = String(cString: strerror(errno))
                        }
                    } else {
                        lastError = String(cString: strerror(errno))
                    }
                    Darwin.close(fd)
                }
                current = info.pointee.ai_next
            }
            return (false, nil, lastError)
        }.value
    }

    /// 解析服务器有效目标与跳板信息（支持从 `~/.ssh/config` 补全）
    nonisolated public static func resolveEndpoint(
        for host: TunnelHostProfile,
        sshConfigHosts: [SSHConfigHost] = SSHConfigParser.parseDefaultConfig()
    ) -> (targetHost: String, targetPort: Int, jumpHops: [(label: String, host: String, port: Int)]) {
        var resolvedHost = host.host
        var resolvedPort = host.port
        var jumpSpecs: [String] = []

        if host.source == .sshConfig,
           let alias = host.sshConfigAlias,
           let matched = sshConfigHosts.first(where: { $0.hostPattern.caseInsensitiveCompare(alias) == .orderedSame }) {
            resolvedHost = matched.hostName.isEmpty ? alias : matched.hostName
            resolvedPort = matched.port
            jumpSpecs = matched.proxyJump
        } else if let rawJump = host.proxyJump, !rawJump.isEmpty {
            jumpSpecs = rawJump
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }

        let targetHost = resolvedHost.isEmpty ? (host.sshConfigAlias ?? host.name) : resolvedHost
        let parsedHops = jumpSpecs.enumerated().map { idx, spec -> (label: String, host: String, port: Int) in
            let hop = parseJumpSpec(spec, sshConfigHosts: sshConfigHosts)
            return ("跳板机 #\(idx + 1) (\(spec))", hop.host, hop.port)
        }
        return (targetHost, resolvedPort, parsedHops)
    }

    nonisolated private static func parseJumpSpec(_ spec: String, sshConfigHosts: [SSHConfigHost]) -> (host: String, port: Int) {
        var remainder = spec.trimmingCharacters(in: .whitespacesAndNewlines)
        if let atIdx = remainder.firstIndex(of: "@") {
            remainder = String(remainder[remainder.index(after: atIdx)...])
        }
        var hostPart = remainder
        var portPart: Int? = nil
        if hostPart.hasPrefix("["), let close = hostPart.firstIndex(of: "]") {
            let inner = String(hostPart[hostPart.index(after: hostPart.startIndex)..<close])
            let after = hostPart[hostPart.index(after: close)...]
            hostPart = inner
            if after.hasPrefix(":"), let p = Int(after.dropFirst()) {
                portPart = p
            }
        } else if let colon = hostPart.lastIndex(of: ":"),
                  hostPart.firstIndex(of: ":") == colon,
                  let p = Int(hostPart[hostPart.index(after: colon)...]) {
            hostPart = String(hostPart[..<colon])
            portPart = p
        }
        if let matched = sshConfigHosts.first(where: { $0.hostPattern.caseInsensitiveCompare(hostPart) == .orderedSame }) {
            return (matched.hostName.isEmpty ? hostPart : matched.hostName, portPart ?? matched.port)
        }
        return (hostPart, portPart ?? 22)
    }

    /// 快捷测试单台远程服务器 TCP 连通性
    public func testHostConnection(
        _ host: TunnelHostProfile,
        reachabilityProber: TCPReachabilityProber? = nil
    ) async -> (reachable: Bool, latencyMs: Int?, message: String) {
        let endpoint = Self.resolveEndpoint(for: host)
        let prober = reachabilityProber ?? { h, p, t in
            await Self.probeTCPReachability(host: h, port: p, timeoutSeconds: t)
        }
        if let firstHop = endpoint.jumpHops.first {
            let hopProbe = await prober(firstHop.host, firstHop.port, 3.0)
            if !hopProbe.reachable {
                return (false, nil, "\(firstHop.label) 不可达: \(hopProbe.message)")
            }
            return (true, hopProbe.latencyMs, "跳板机 \(firstHop.host):\(firstHop.port) 可达 (\(hopProbe.latencyMs ?? 0) ms)")
        }
        return await prober(endpoint.targetHost, endpoint.targetPort, 3.0)
    }

    public func diagnoseTunnel(
        _ tunnel: SSHTunnel,
        host: TunnelHostProfile,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        localPortChecker: LocalPortBindChecker? = nil,
        reachabilityProber: TCPReachabilityProber? = nil
    ) async -> SSHTunnelDiagnosticReport {
        let portResult: (available: Bool, message: String)
        if tunnel.type == .remote {
            portResult = (true, "远程转发 (-R) 无需绑定本地监听端口")
        } else if let checker = localPortChecker {
            portResult = checker(tunnel.bindHost, tunnel.bindPort)
        } else {
            portResult = Self.checkLocalPortAvailability(host: tunnel.bindHost, port: tunnel.bindPort)
        }

        let authSock = environment["SSH_AUTH_SOCK"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sockAvailable = authSock.map { !$0.isEmpty && fileManager.fileExists(atPath: $0) } ?? false

        let endpoint = Self.resolveEndpoint(for: host)
        let prober = reachabilityProber ?? { h, p, t in
            await Self.probeTCPReachability(host: h, port: p, timeoutSeconds: t)
        }

        let stderrText = stderrLogText(for: tunnel.id)
        let stderrHasHostKeyConflict = stderrText.contains("Host key verification failed")
            || stderrText.contains("REMOTE HOST IDENTIFICATION HAS CHANGED")

        var hops: [SSHHopDiagnosticResult] = []
        for (idx, hop) in endpoint.jumpHops.enumerated() {
            let probe = await prober(hop.host, hop.port, 2.5)
            hops.append(SSHHopDiagnosticResult(
                hopIndex: idx + 1,
                label: hop.label,
                host: hop.host,
                port: hop.port,
                isReachable: probe.reachable,
                latencyMs: probe.latencyMs,
                hasHostKeyConflict: false,
                message: probe.message
            ))
        }

        let targetProbe = await prober(endpoint.targetHost, endpoint.targetPort, 2.5)
        hops.append(SSHHopDiagnosticResult(
            hopIndex: hops.count + 1,
            label: "目标 SSH 服务器 (\(host.name))",
            host: endpoint.targetHost,
            port: endpoint.targetPort,
            isReachable: targetProbe.reachable,
            latencyMs: targetProbe.latencyMs,
            hasHostKeyConflict: stderrHasHostKeyConflict,
            message: stderrHasHostKeyConflict ? "\(targetProbe.message)；检测到主机指纹冲突" : targetProbe.message
        ))

        return SSHTunnelDiagnosticReport(
            tunnelID: tunnel.id,
            localBindHost: tunnel.bindHost,
            localBindPort: tunnel.bindPort,
            isLocalPortAvailable: portResult.available,
            localPortMessage: portResult.message,
            sshAuthSockPath: authSock,
            isSSHAuthSockAvailable: sockAvailable,
            forwardAgentEnabled: host.forwardAgent,
            hopResults: hops,
            hasHostKeyConflict: stderrHasHostKeyConflict,
            conflictHost: stderrHasHostKeyConflict ? endpoint.targetHost : nil,
            conflictPort: stderrHasHostKeyConflict ? endpoint.targetPort : nil
        )
    }

    /// 调用 `ssh-keygen -R` 移除 `~/.ssh/known_hosts` 中的冲突指纹记录
    nonisolated public static func clearHostKeyConflict(host: String, port: Int = 22) throws {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !cleanHost.isEmpty else {
            throw SSHTunnelError.invalidConfiguration("主机地址为空")
        }
        let targetSpec = port == 22 ? cleanHost : "[\(cleanHost)]:\(port)"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        proc.arguments = ["-R", targetSpec]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw SSHTunnelError.processStartFailed("ssh-keygen -R \(targetSpec) 返回状态码 \(proc.terminationStatus)")
        }
    }

    // MARK: - 进程树清理

    nonisolated private static func terminateTunnelProcessTree(_ proc: Process) {
        guard proc.isRunning else { return }
        let pid = proc.processIdentifier
        guard pid > 0 else {
            proc.terminate()
            return
        }
        let children = childPIDs(of: pid)
        for child in children.reversed() {
            kill(child, SIGTERM)
        }
        proc.terminate()

        for _ in 0..<15 {
            if !proc.isRunning {
                return
            }
            usleep(10_000)
        }
        for child in children.reversed() {
            kill(child, SIGKILL)
        }
        kill(pid, SIGKILL)
    }

    nonisolated private static func childPIDs(of parent: pid_t) -> [pid_t] {
        var children = [pid_t](repeating: 0, count: 64)
        let count = shellpad_tunnel_proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<pid_t>.stride))
        guard count > 0 else { return [] }
        let direct = children.prefix(Int(count)).filter { $0 > 0 }
        return direct.flatMap { [$0] + childPIDs(of: $0) }
    }

    /// 测试辅助：模拟状态更新
    public func setSimulatedState(id: UUID, state: SSHTunnelState) {
        activeStates[id] = state
    }
}
