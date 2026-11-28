import Darwin
import XCTest
@testable import ShellPadCore

@MainActor
final class TunnelTests: XCTestCase {
    var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShellPadTunnelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - SSHConfigParser

    func testSSHConfigParserParsesHostsSkipsWildcardsAndMatchBlocks() {
        let config = """
        # Global comment
        Host bastion
            HostName 192.0.2.10
            User ops
            Port 2222
            IdentityFile ~/.ssh/id_bastion
            ForwardAgent yes

        Host prod-db
            HostName = 10.10.0.50
            User = dbadmin
            ProxyJump bastion,mid-hop

        Host *.internal !bastion *
            User ignored

        Match host 10.*
            User match_user
            Port 9999
        """

        let hosts = SSHConfigParser.parse(content: config)
        XCTAssertEqual(hosts.count, 2)

        XCTAssertEqual(hosts[0].hostPattern, "bastion")
        XCTAssertEqual(hosts[0].hostName, "192.0.2.10")
        XCTAssertEqual(hosts[0].user, "ops")
        XCTAssertEqual(hosts[0].port, 2222)
        XCTAssertTrue(hosts[0].identityFile?.hasSuffix("/.ssh/id_bastion") == true)
        XCTAssertTrue(hosts[0].forwardAgent)

        XCTAssertEqual(hosts[1].hostPattern, "prod-db")
        XCTAssertEqual(hosts[1].hostName, "10.10.0.50")
        XCTAssertEqual(hosts[1].user, "dbadmin")
        XCTAssertEqual(hosts[1].port, 22)
        XCTAssertEqual(hosts[1].proxyJump, ["bastion", "mid-hop"])
    }

    func testSSHConfigParserFirstValueWins() {
        let config = """
        Host app
            HostName first.example.com
            HostName second.example.com
            Port 2200
            Port 2299
        """
        let hosts = SSHConfigParser.parse(content: config)
        XCTAssertEqual(hosts.count, 1)
        XCTAssertEqual(hosts[0].hostName, "first.example.com")
        XCTAssertEqual(hosts[0].port, 2200)
    }

    // MARK: - Models & Specifiers

    func testTunnelSpecifiersIPv6AndValidation() {
        let hostId = UUID()
        let localTunnel = SSHTunnel(
            name: "IPv6 DB",
            type: .local,
            hostId: hostId,
            bindHost: "::1",
            bindPort: 13306,
            targetHost: "fe80::1",
            targetPort: 3306
        )
        XCTAssertEqual(localTunnel.openSSHSpecifier, "-L [::1]:13306:[fe80::1]:3306")
        XCTAssertTrue(localTunnel.isValid)
        XCTAssertEqual(localTunnel.localConnectEndpoint, "::1:13306")

        let dynamicTunnel = SSHTunnel(
            name: "SOCKS",
            type: .dynamic,
            hostId: hostId,
            bindHost: "127.0.0.1",
            bindPort: 1080,
            targetHost: "",
            targetPort: 0
        )
        XCTAssertEqual(dynamicTunnel.openSSHSpecifier, "-D 127.0.0.1:1080")
        XCTAssertTrue(dynamicTunnel.isValid, "SOCKS5 动态代理无需校验目标端口")

        let invalidPortTunnel = SSHTunnel(name: "bad", type: .local, hostId: hostId, bindPort: 70000, targetPort: 80)
        XCTAssertFalse(invalidPortTunnel.isValid)
    }

    // MARK: - Conflict Detection & SSH Arguments

    func testPortConflictRules() {
        let hostA = UUID()
        let hostB = UUID()

        let t1 = SSHTunnel(name: "A", type: .local, hostId: hostA, bindHost: "127.0.0.1", bindPort: 3306, targetPort: 3306)
        let t2 = SSHTunnel(name: "B", type: .local, hostId: hostB, bindHost: "localhost", bindPort: 3306, targetPort: 3307)
        XCTAssertTrue(SSHTunnelManager.hasPortConflict(t1, existing: t2), "localhost 与 127.0.0.1 应视为同本地端口冲突")

        let tWildcard = SSHTunnel(name: "W", type: .dynamic, hostId: hostB, bindHost: "0.0.0.0", bindPort: 3306)
        XCTAssertTrue(SSHTunnelManager.hasPortConflict(t1, existing: tWildcard), "通配符监听应与指定本地端口冲突")

        let r1 = SSHTunnel(name: "R1", type: .remote, hostId: hostA, bindHost: "127.0.0.1", bindPort: 8080, targetPort: 8080)
        let r2 = SSHTunnel(name: "R2", type: .remote, hostId: hostB, bindHost: "127.0.0.1", bindPort: 8080, targetPort: 8080)
        XCTAssertFalse(SSHTunnelManager.hasPortConflict(r1, existing: r2), "不同远程服务器上的 -R 端口互不冲突")
        XCTAssertFalse(SSHTunnelManager.hasPortConflict(t1, existing: SSHTunnel(name: "R3", type: .remote, hostId: hostA, bindPort: 3306, targetPort: 3306)), "本地 -L 与远程 -R 不冲突")
    }

    func testBuildSSHArgumentsCustomAndAlias() {
        let customHost = TunnelHostProfile(
            name: "Prod",
            source: .custom,
            host: "10.0.0.8",
            port: 2222,
            username: "deploy",
            authMethod: .privateKey,
            identityFilePath: "~/.ssh/id_ed25519",
            proxyJump: "bastion",
            forwardAgent: true,
            keepAliveIntervalSeconds: 20
        )
        let tunnel = SSHTunnel(name: "DB", type: .local, hostId: customHost.id, bindPort: 13306, targetHost: "127.0.0.1", targetPort: 3306)

        let args = SSHTunnelManager.buildSSHArguments(tunnel: tunnel, host: customHost, useAskPass: false)
        XCTAssertTrue(args.contains("-N"))
        XCTAssertTrue(args.contains("-T"))
        XCTAssertTrue(args.contains("BatchMode=yes"))
        XCTAssertTrue(args.contains("ServerAliveInterval=20"))
        XCTAssertTrue(args.contains("ForwardAgent=yes"))
        XCTAssertTrue(args.contains("-L"))
        XCTAssertTrue(args.contains("127.0.0.1:13306:127.0.0.1:3306"))
        XCTAssertTrue(args.contains("-J"))
        XCTAssertTrue(args.contains("bastion"))
        XCTAssertTrue(args.contains("-p"))
        XCTAssertTrue(args.contains("2222"))
        XCTAssertEqual(args.last, "deploy@10.0.0.8")

        let aliasHost = TunnelHostProfile(name: "prod-alias", source: .sshConfig, sshConfigAlias: "prod-alias")
        let aliasArgs = SSHTunnelManager.buildSSHArguments(tunnel: tunnel, host: aliasHost, useAskPass: true)
        XCTAssertFalse(aliasArgs.contains("BatchMode=yes"))
        XCTAssertTrue(aliasArgs.contains("NumberOfPasswordPrompts=1"))
        XCTAssertEqual(aliasArgs.last, "prod-alias")
    }

    func testTunnelReadyDetectionAndBackoff() {
        XCTAssertTrue(SSHTunnelManager.isTunnelLogLineReady("debug1: Entering interactive session."))
        XCTAssertTrue(SSHTunnelManager.isTunnelLogLineReady("debug1: Local forwarding listening on 127.0.0.1 port 3306."))
        XCTAssertFalse(SSHTunnelManager.isTunnelLogLineReady("debug1: Connecting to 10.0.0.1 port 22."))

        XCTAssertEqual(SSHTunnelManager.reconnectBackoffDelaySeconds(attempt: 1, baseDelay: 2, maxDelay: 30), 2)
        XCTAssertEqual(SSHTunnelManager.reconnectBackoffDelaySeconds(attempt: 2, baseDelay: 2, maxDelay: 30), 4)
        XCTAssertEqual(SSHTunnelManager.reconnectBackoffDelaySeconds(attempt: 5, baseDelay: 2, maxDelay: 30), 30)
    }

    func testCheckLocalPortAvailabilityDetectsOccupiedSocket() throws {
        let sock = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(sock, 0)
        defer { Darwin.close(sock) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)

        let bindRc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindRc, 0)

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRc = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(sock, $0, &len)
            }
        }
        XCTAssertEqual(nameRc, 0)
        let occupiedPort = Int(UInt16(bigEndian: boundAddr.sin_port))

        let checkOccupied = SSHTunnelManager.checkLocalPortAvailability(host: "127.0.0.1", port: occupiedPort)
        XCTAssertFalse(checkOccupied.available)
        XCTAssertTrue(checkOccupied.message.contains("已被占用"))
    }

    // MARK: - Secret Store & Library-Synced Persistence

    func testSecretStoreIsolationAndPermissions() throws {
        let secretFile = tempDir.appendingPathComponent("secrets/tunnel_secrets.json")
        let store = TunnelSecretStore(fileURL: secretFile)
        let hostA = UUID()
        let hostB = UUID()

        store.setSecret("session-only-pw", for: hostA, persist: false)
        XCTAssertEqual(store.secret(for: hostA), "session-only-pw")
        XCTAssertFalse(store.hasPersistedSecret(for: hostA))
        XCTAssertFalse(FileManager.default.fileExists(atPath: secretFile.path), "不记住密码时不应写盘")

        store.setSecret("disk-secret-123", for: hostB, persist: true)
        XCTAssertTrue(store.hasPersistedSecret(for: hostB))
        let attrs = try FileManager.default.attributesOfItem(atPath: secretFile.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600, "本机密码文件权限必须为 0600")

        let reloaded = TunnelSecretStore(fileURL: secretFile)
        XCTAssertNil(reloaded.secret(for: hostA), "仅内存密码重启后不应存在")
        XCTAssertEqual(reloaded.secret(for: hostB), "disk-secret-123")
    }

    func testManagerPersistenceAndLibraryDirectoryMigration() throws {
        let fallbackDir = tempDir.appendingPathComponent("app_support/tunnels", isDirectory: true)
        let secretFile = tempDir.appendingPathComponent("secrets.json")
        let secretStore = TunnelSecretStore(fileURL: secretFile)

        let manager = SSHTunnelManager(storageDirectory: fallbackDir, secretStore: secretStore)
        let host = TunnelHostProfile(
            name: "Cloud Host",
            source: .custom,
            host: "203.0.113.10",
            port: 22,
            username: "ubuntu",
            authMethod: .password
        )
        try manager.addHost(host, password: "super-secret-password", persistPassword: true)
        let tunnel = SSHTunnel(name: "Redis", type: .local, hostId: host.id, bindPort: 16379, targetPort: 6379, autoReconnect: true)
        try manager.addTunnel(tunnel)

        // 验证磁盘 JSON 不包含密码明文
        let hostsJSON = try String(contentsOf: fallbackDir.appendingPathComponent("hosts.json"), encoding: .utf8)
        XCTAssertFalse(hostsJSON.contains("super-secret-password"), "同步目录中的 hosts.json 严禁包含密码")

        // 模拟绑定新的资料库目录，自动迁移已有隧道和服务器配置
        let libraryWorkdir = tempDir.appendingPathComponent("OneDrive/Library", isDirectory: true)
        try FileManager.default.createDirectory(at: libraryWorkdir, withIntermediateDirectories: true)
        manager.handleLibraryWorkdirChange(libraryWorkdir)

        XCTAssertTrue(manager.isSyncedWithLibrary)
        XCTAssertEqual(manager.storageDirectoryURL, libraryWorkdir.appendingPathComponent("tunnels", isDirectory: true).standardizedFileURL)
        XCTAssertEqual(manager.hosts.count, 1)
        XCTAssertEqual(manager.tunnels.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: libraryWorkdir.appendingPathComponent("tunnels/tunnels.json").path))

        // 校验与 LibraryStore 互通：LibraryStore 不受 tunnels/ 目录干扰
        let libraryStore = LibraryStore(workdir: libraryWorkdir)
        XCTAssertTrue(libraryStore.commands.isEmpty)
        XCTAssertTrue(libraryStore.notes.isEmpty)
    }

    func testDeleteHostProtectionAndPasswordRequiredError() throws {
        let storageDir = tempDir.appendingPathComponent("tunnels", isDirectory: true)
        let secretStore = TunnelSecretStore(fileURL: tempDir.appendingPathComponent("sec.json"))
        let manager = SSHTunnelManager(storageDirectory: storageDir, secretStore: secretStore)

        let host = TunnelHostProfile(name: "AuthHost", source: .custom, host: "198.51.100.5", username: "app", authMethod: .password)
        try manager.addHost(host)
        let tunnel = SSHTunnel(name: "AppPort", type: .local, hostId: host.id, bindPort: 18080, targetPort: 8080)
        try manager.addTunnel(tunnel)

        XCTAssertThrowsError(try manager.startTunnel(id: tunnel.id)) { error in
            guard case SSHTunnelError.passwordRequired(host.id) = error else {
                return XCTFail("无保存密码时应提示 passwordRequired，实际 \(error)")
            }
        }

        XCTAssertThrowsError(try manager.deleteHost(id: host.id, force: false)) { error in
            guard case SSHTunnelError.hostInUse(1) = error else {
                return XCTFail("应拦截正在使用的服务器删除，实际 \(error)")
            }
        }

        try manager.deleteHost(id: host.id, force: true)
        XCTAssertTrue(manager.hosts.isEmpty)
        XCTAssertTrue(manager.tunnels.isEmpty)
    }

    func testBuildInteractiveSSHArguments() {
        let customHost = TunnelHostProfile(
            name: "Prod",
            source: .custom,
            host: "10.0.0.8",
            port: 2222,
            username: "deploy",
            authMethod: .privateKey,
            identityFilePath: "~/.ssh/id_ed25519",
            proxyJump: "bastion",
            forwardAgent: true,
            keepAliveIntervalSeconds: 20
        )

        let args = SSHTunnelManager.buildInteractiveSSHArguments(for: customHost, useAskPass: false)
        XCTAssertFalse(args.contains("-N"), "交互式终端不应包含 -N")
        XCTAssertFalse(args.contains("-T"), "交互式终端不应禁用 PTY")
        XCTAssertFalse(args.contains("BatchMode=yes"), "交互式终端不应禁用手动输入密码/2FA")
        XCTAssertTrue(args.contains("ServerAliveInterval=20"))
        XCTAssertTrue(args.contains("ForwardAgent=yes"))
        XCTAssertTrue(args.contains("-J"))
        XCTAssertTrue(args.contains("bastion"))
        XCTAssertTrue(args.contains("-p"))
        XCTAssertTrue(args.contains("2222"))
        XCTAssertEqual(args.last, "deploy@10.0.0.8")

        let aliasHost = TunnelHostProfile(name: "prod-alias", source: .sshConfig, sshConfigAlias: "prod-alias")
        let aliasArgs = SSHTunnelManager.buildInteractiveSSHArguments(for: aliasHost, useAskPass: true)
        XCTAssertTrue(aliasArgs.contains("NumberOfPasswordPrompts=1"))
        XCTAssertEqual(aliasArgs.last, "prod-alias")
    }
}
