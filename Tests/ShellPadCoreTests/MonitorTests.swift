import XCTest
@testable import ShellPadCore

final class ProcessInspectorTests: XCTestCase {

    // Sample real-world Linux/macOS ps output
    private let samplePSOutput = """
      PID USER     %CPU %MEM   RSS    VSZ STAT COMMAND         ARGS
        1 root      0.0  0.2 11840 169344 Ss   systemd         /sbin/init
      684 root      0.0  0.1  8420  18236 Ss   sshd            sshd: /usr/sbin/sshd -D [listener] 0 of 10-100 startups
     1024 deploy    1.5  3.2 131072 524288 Sl  node            node /app/server.js --port 8080
     2048 ubuntu    0.8  1.1  45056 128000 S   python3         python3 worker.py
     3099 root      0.0  0.0     0      0 S    kthreadd        [kthreadd]
     4112 nginx     0.2  0.5  20480  56000 S    nginx           nginx: worker process
    """

    // MARK: - TC-PROC-01: PS Output Parsing
    func testParsePSOutput() {
        let items = ProcessListParser.parsePSOutput(samplePSOutput)
        XCTAssertEqual(items.count, 6)

        let initProcess = items[0]
        XCTAssertEqual(initProcess.pid, 1)
        XCTAssertEqual(initProcess.user, "root")
        XCTAssertEqual(initProcess.cpuPercent, 0.0)
        XCTAssertEqual(initProcess.memPercent, 0.2)
        XCTAssertEqual(initProcess.rssBytes, 11840 * 1024)
        XCTAssertEqual(initProcess.vszBytes, 169344 * 1024)
        XCTAssertEqual(initProcess.state, .sleeping)
        XCTAssertEqual(initProcess.command, "systemd")
        XCTAssertEqual(initProcess.fullCommandLine, "/sbin/init")

        let nodeProcess = items[2]
        XCTAssertEqual(nodeProcess.pid, 1024)
        XCTAssertEqual(nodeProcess.user, "deploy")
        XCTAssertEqual(nodeProcess.cpuPercent, 1.5)
        XCTAssertEqual(nodeProcess.memPercent, 3.2)
        XCTAssertEqual(nodeProcess.rssBytes, 131072 * 1024)
        XCTAssertEqual(nodeProcess.command, "node")
        XCTAssertEqual(nodeProcess.fullCommandLine, "node /app/server.js --port 8080")
    }

    // MARK: - TC-PROC-01b: macOS ps（comm 为全路径）
    func testParseMacOSPSOutputCommPathHandling() {
        let macSample = """
      PID USER      %CPU %MEM      RSS     VSZ STAT   COMM             COMMAND
     1024 wjh        4.2  2.1  131072   524288 S+     /Applications/Some.app/Contents/MacOS/app  /Applications/Some.app/Contents/MacOS/app --args
      684 root       0.1  0.0    8420    18236 Ss     launchd           /sbin/launchd
    """
        let items = ProcessListParser.parsePSOutput(macSample)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].command, "app", "comm 全路径取 lastPathComponent")
        XCTAssertEqual(items[1].pid, 684)
        XCTAssertEqual(items[1].command, "launchd")
        XCTAssertTrue(items[1].isProtected, "launchd 在保护名单内")
    }

    // MARK: - TC-PROC-02: Critical System Process Protection
    func testProcessProtection() {
        let sys1 = ProcessDetailItem(pid: 1, user: "root", cpuPercent: 0.0, memPercent: 0.1, command: "systemd")
        XCTAssertTrue(sys1.isProtected)

        let launchd = ProcessDetailItem(pid: 1, user: "root", cpuPercent: 0.0, memPercent: 0.1, command: "launchd")
        XCTAssertTrue(launchd.isProtected)

        let kernel = ProcessDetailItem(pid: 2, user: "root", cpuPercent: 0.0, memPercent: 0.0, command: "kernel_task")
        XCTAssertTrue(kernel.isProtected)

        let normal = ProcessDetailItem(pid: 2048, user: "ubuntu", cpuPercent: 5.0, memPercent: 2.0, command: "python3")
        XCTAssertFalse(normal.isProtected)
    }

    // MARK: - TC-PROC-03: Self Session Shell Protection
    func testCanKillSelfSession() {
        let selfShell = ProcessDetailItem(pid: 8888, user: "ubuntu", cpuPercent: 0.1, memPercent: 0.2, command: "zsh")
        let result = selfShell.canKill(sessionPid: 8888)
        XCTAssertFalse(result.allowed)
        XCTAssertNotNil(result.reason)
        XCTAssertTrue(result.reason!.contains("Shell"))
    }

    // MARK: - TC-PROC-04: Non-Protected Process Termination Allowed
    func testCanKillNormalProcess() {
        let worker = ProcessDetailItem(pid: 9999, user: "deploy", cpuPercent: 12.0, memPercent: 4.5, command: "sidekiq")
        let result = worker.canKill(sessionPid: 8888)
        XCTAssertTrue(result.allowed)
        XCTAssertNil(result.reason)
    }

    // MARK: - TC-PROC-05: Signal Values and Naming
    func testProcessSignalValues() {
        XCTAssertEqual(ProcessSignal.sigterm.rawValue, 15)
        XCTAssertEqual(ProcessSignal.sigkill.rawValue, 9)
        XCTAssertEqual(ProcessSignal.sighup.rawValue, 1)

        XCTAssertTrue(ProcessSignal.sigterm.name.contains("SIGTERM"))
        XCTAssertTrue(ProcessSignal.sigkill.name.contains("SIGKILL"))
        XCTAssertTrue(ProcessSignal.sighup.name.contains("SIGHUP"))
    }

    // MARK: - TC-PROC-06: Process List Sorting
    func testProcessSorting() {
        let items = ProcessListParser.parsePSOutput(samplePSOutput)

        let sortedByCPU = items.sorted { $0.cpuPercent > $1.cpuPercent }
        XCTAssertEqual(sortedByCPU.first?.pid, 1024) // node 1.5%

        let sortedByMem = items.sorted { $0.rssBytes > $1.rssBytes }
        XCTAssertEqual(sortedByMem.first?.pid, 1024) // node 131072 KB
    }

    // MARK: - TC-PROC-08: Formatted Memory String
    func testFormattedMemoryString() {
        let item1 = ProcessDetailItem(pid: 100, user: "root", cpuPercent: 1.0, memPercent: 1.0, rssBytes: 50 * 1024 * 1024, command: "app")
        XCTAssertTrue(item1.formattedRSS.contains("50") || item1.formattedRSS.contains("MB"))

        let item2 = ProcessDetailItem(pid: 101, user: "root", cpuPercent: 1.0, memPercent: 1.0, rssBytes: 2 * 1024 * 1024 * 1024, command: "db")
        XCTAssertTrue(item2.formattedRSS.contains("2") || item2.formattedRSS.contains("GB"))
    }
}

final class ListeningPortInspectorTests: XCTestCase {

    // MARK: - TC-PORT-01: Linux `ss -tulpnH` IPv4, IPv6, and Interface-Scoped Parsing
    func testParseLinuxSSOutput() {
        let ssSample = """
        tcp   LISTEN 0      511          0.0.0.0:80         0.0.0.0:*    users:(("nginx",pid=1234,fd=6),("nginx",pid=1235,fd=6))
        tcp   LISTEN 0      128        127.0.0.1:6379       0.0.0.0:*    users:(("redis-server",pid=3072,fd=7))
        tcp   LISTEN 0      128             [::]:22            [::]:*    users:(("sshd",pid=684,fd=4))
        udp   UNCONN 0      0      127.0.0.53%lo:53         0.0.0.0:*    users:(("systemd-resolve",pid=412,fd=12))
        """

        let items = ListeningPortParser.parseOutput(ssSample)
        XCTAssertEqual(items.count, 4)

        // Sorted by port ascending: 22, 53, 80, 6379
        XCTAssertEqual(items.map(\.port), [22, 53, 80, 6379])

        let sshItem = items[0]
        XCTAssertEqual(sshItem.proto, "TCP")
        XCTAssertEqual(sshItem.bindAddress, "::")
        XCTAssertEqual(sshItem.pid, 684)
        XCTAssertEqual(sshItem.processName, "sshd")
        XCTAssertTrue(sshItem.isPubliclyExposed)

        let dnsItem = items[1]
        XCTAssertEqual(dnsItem.proto, "UDP")
        XCTAssertEqual(dnsItem.bindAddress, "127.0.0.53")
        XCTAssertEqual(dnsItem.pid, 412)
        XCTAssertEqual(dnsItem.processName, "systemd-resolve")
        XCTAssertFalse(dnsItem.isPubliclyExposed)

        let redisItem = items[3]
        XCTAssertEqual(redisItem.bindAddress, "127.0.0.1")
        XCTAssertEqual(redisItem.port, 6379)
        XCTAssertEqual(redisItem.processName, "redis-server")
        XCTAssertFalse(redisItem.isPubliclyExposed)
    }

    // MARK: - TC-PORT-02: Linux `netstat -tulpn` Fallback Output Parsing
    func testParseLinuxNetstatOutput() {
        let netstatSample = """
        Active Internet connections (only servers)
        Proto Recv-Q Send-Q Local Address           Foreign Address         State       PID/Program name
        tcp        0      0 0.0.0.0:3306            0.0.0.0:*               LISTEN      1990/mysqld
        tcp6       0      0 :::8080                 :::*                    LISTEN      2048/java
        udp        0      0 127.0.0.1:323           0.0.0.0:*                           550/chronyd
        """

        let items = ListeningPortParser.parseOutput(netstatSample)
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items.map(\.port), [323, 3306, 8080])

        XCTAssertEqual(items[0].proto, "UDP")
        XCTAssertEqual(items[0].processName, "chronyd")
        XCTAssertEqual(items[0].pid, 550)
        XCTAssertFalse(items[0].isPubliclyExposed)

        XCTAssertEqual(items[1].proto, "TCP")
        XCTAssertEqual(items[1].processName, "mysqld")
        XCTAssertEqual(items[1].pid, 1990)
        XCTAssertTrue(items[1].isPubliclyExposed)

        XCTAssertEqual(items[2].bindAddress, "::")
        XCTAssertEqual(items[2].processName, "java")
        XCTAssertTrue(items[2].isPubliclyExposed)
    }

    // MARK: - TC-PORT-03: macOS / BSD `lsof -iTCP -sTCP:LISTEN -P -n` Parsing
    func testParseMacOSLsofOutput() {
        let lsofSample = """
        COMMAND     PID   USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
        rapportd    512 chenxu    4u  IPv4 0x67b1f09812345678      0t0  TCP *:49152 (LISTEN)
        postgres   1420 chenxu    7u  IPv6 0x67b1f09887654321      0t0  TCP [::1]:5432 (LISTEN)
        postgres   1420 chenxu    8u  IPv4 0x67b1f09887654322      0t0  TCP 127.0.0.1:5432 (LISTEN)
        node       8810 chenxu   21u  IPv4 0x67b1f09887654329      0t0  TCP 0.0.0.0:3000 (LISTEN)
        """

        let items = ListeningPortParser.parseOutput(lsofSample)
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items.map(\.port), [3000, 5432, 5432, 49152])

        let nodeItem = items[0]
        XCTAssertEqual(nodeItem.processName, "node")
        XCTAssertEqual(nodeItem.pid, 8810)
        XCTAssertEqual(nodeItem.bindAddress, "0.0.0.0")
        XCTAssertTrue(nodeItem.isPubliclyExposed)

        let rapportItem = items[3]
        XCTAssertEqual(rapportItem.bindAddress, "*")
        XCTAssertTrue(rapportItem.isPubliclyExposed)
    }

    // MARK: - TC-PORT-04: Public Exposure vs. Loopback Classification
    func testPublicExposureClassification() {
        let wildcardV4 = ListeningPortItem(proto: "TCP", bindAddress: "0.0.0.0", port: 80, pid: 100, processName: "nginx")
        let wildcardStar = ListeningPortItem(proto: "TCP", bindAddress: "*", port: 80, pid: 100, processName: "nginx")
        let wildcardV6 = ListeningPortItem(proto: "TCP", bindAddress: "::", port: 80, pid: 100, processName: "nginx")
        let lanIP = ListeningPortItem(proto: "TCP", bindAddress: "192.168.1.10", port: 9000, pid: 200, processName: "app")

        let loopbackV4 = ListeningPortItem(proto: "TCP", bindAddress: "127.0.0.1", port: 6379, pid: 300, processName: "redis")
        let loopbackDNS = ListeningPortItem(proto: "UDP", bindAddress: "127.0.0.53", port: 53, pid: 301, processName: "resolved")
        let loopbackV6 = ListeningPortItem(proto: "TCP", bindAddress: "::1", port: 5432, pid: 302, processName: "postgres")
        let localhostName = ListeningPortItem(proto: "TCP", bindAddress: "localhost", port: 8080, pid: 303, processName: "uvicorn")

        XCTAssertTrue(wildcardV4.isPubliclyExposed)
        XCTAssertTrue(wildcardStar.isPubliclyExposed)
        XCTAssertTrue(wildcardV6.isPubliclyExposed)
        XCTAssertTrue(lanIP.isPubliclyExposed)

        XCTAssertFalse(loopbackV4.isPubliclyExposed)
        XCTAssertFalse(loopbackDNS.isPubliclyExposed)
        XCTAssertFalse(loopbackV6.isPubliclyExposed)
        XCTAssertFalse(localhostName.isPubliclyExposed)
    }

    // MARK: - TC-PORT-05: Deduplication and Port-Ascending Ordering
    func testDeduplicationAndSorting() {
        let duplicateOutput = """
        tcp LISTEN 0 511 0.0.0.0:443 0.0.0.0:* users:(("nginx",pid=100,fd=6))
        tcp LISTEN 0 511 0.0.0.0:443 0.0.0.0:* users:(("nginx",pid=101,fd=6))
        tcp LISTEN 0 511 0.0.0.0:80  0.0.0.0:* users:(("nginx",pid=100,fd=5))
        """
        let items = ListeningPortParser.parseOutput(duplicateOutput)
        XCTAssertEqual(items.count, 2, "Identical proto+bindAddress+port listening entries across worker processes must be deduplicated")
        XCTAssertEqual(items.map(\.port), [80, 443])
    }

    // MARK: - TC-PORT-06: Search and Exposure Filtering
    func testListeningPortSearchFilter() {
        let sample = [
            ListeningPortItem(proto: "TCP", bindAddress: "0.0.0.0", port: 80, pid: 100, processName: "nginx"),
            ListeningPortItem(proto: "TCP", bindAddress: "127.0.0.1", port: 6379, pid: 200, processName: "redis-server"),
            ListeningPortItem(proto: "UDP", bindAddress: "127.0.0.53", port: 53, pid: 300, processName: "systemd-resolve")
        ]

        XCTAssertEqual(ListeningPortParser.filter(sample, query: "").count, 3)
        XCTAssertEqual(ListeningPortParser.filter(sample, query: "6379").map(\.processName), ["redis-server"])
        XCTAssertEqual(ListeningPortParser.filter(sample, query: "nginx").map(\.port), [80])
        XCTAssertEqual(ListeningPortParser.filter(sample, query: "udp").map(\.port), [53])
        XCTAssertEqual(ListeningPortParser.filter(sample, query: "公网").map(\.port), [80])
        XCTAssertEqual(ListeningPortParser.filter(sample, query: "本地").map(\.port), [6379, 53])
    }

    // MARK: - TC-PORT-08: Multi-OS Probe Command Coverage
    func testListeningPortsProbeCommandIncludesMultiOSFallbacks() {
        let cmd = AgentlessMonitor.listeningPortsProbeCommand
        XCTAssertTrue(cmd.contains("lsof -iTCP -sTCP:LISTEN"))
        XCTAssertTrue(cmd.contains("ss -tulpn"))
        XCTAssertTrue(cmd.contains("netstat -tulpn"))
    }
}

final class LaunchdServiceParserTests: XCTestCase {

    private let sampleLaunchctl = """
    PID	Status	Label
    -	0	com.apple.foo.bar
    501	0	homebrew.mxcl.mysql
    -	78	homebrew.mxcl.redis
    1234	0	com.shellpad.helper
    """

    // MARK: - TC-SVC-01: launchctl list 解析
    func testParseLaunchctlList() {
        let items = LaunchdServiceParser.parse(sampleLaunchctl)
        XCTAssertEqual(items.count, 4, "表头被跳过")

        XCTAssertEqual(items[0].label, "com.apple.foo.bar")
        XCTAssertNil(items[0].pid)
        XCTAssertEqual(items[0].lastExitStatus, 0)
        XCTAssertFalse(items[0].isRunning)
        XCTAssertEqual(items[0].statusText, "已停止")

        let mysql = items[1]
        XCTAssertEqual(mysql.label, "homebrew.mxcl.mysql")
        XCTAssertEqual(mysql.pid, 501)
        XCTAssertTrue(mysql.isRunning)
        XCTAssertEqual(mysql.statusText, "运行中")

        let redis = items[2]
        XCTAssertFalse(redis.isRunning)
        XCTAssertEqual(redis.lastExitStatus, 78)
        XCTAssertEqual(redis.statusText, "已停止（退出码 78）")
    }

    // MARK: - TC-SVC-02: 显示名截取与系统服务过滤
    func testDisplayNameAndSystemFilter() {
        let items = LaunchdServiceParser.parse(sampleLaunchctl)
        XCTAssertEqual(items[1].displayName, "mxcl.mysql", "取最后两段")
        XCTAssertEqual(items[0].displayName, "foo.bar")

        let nonSystem = LaunchdServiceParser.nonSystemServices(items)
        XCTAssertEqual(nonSystem.map(\.label), ["homebrew.mxcl.mysql", "homebrew.mxcl.redis", "com.shellpad.helper"])
    }

    // MARK: - TC-SVC-03: 搜索过滤
    func testFilter() {
        let items = LaunchdServiceParser.parse(sampleLaunchctl)
        XCTAssertEqual(LaunchdServiceParser.filter(items, query: "").count, 4)
        XCTAssertEqual(LaunchdServiceParser.filter(items, query: "mysql").map(\.pid), [501])
        XCTAssertEqual(LaunchdServiceParser.filter(items, query: "运行中").count, 2)
        XCTAssertEqual(LaunchdServiceParser.filter(items, query: "1234").map(\.label), ["com.shellpad.helper"])
    }
}

final class LocalCommandRunnerTests: XCTestCase {

    // MARK: - TC-RUN-01: 本地执行返回 stdout
    func testExecuteEcho() async throws {
        let runner = LocalCommandRunner()
        let output = try await runner.execute("echo ShellPad")
        XCTAssertEqual(output.trimmingCharacters(in: .whitespacesAndNewlines), "ShellPad")
    }

    // MARK: - TC-RUN-02: stderr 一并返回
    func testExecuteCapturesStderr() async throws {
        let runner = LocalCommandRunner()
        let output = try await runner.execute("echo err >&2")
        XCTAssertTrue(output.contains("err"))
    }
}
