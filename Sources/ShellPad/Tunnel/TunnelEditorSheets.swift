import AppKit
import ShellPadCore
import SwiftUI

/// 新建/编辑端口转发隧道弹窗（支持直接选用已保存服务器或 ~/.ssh/config 别名，也可就地快速新建服务器）
struct AddOrEditTunnelSheet: View {
    let existingTunnel: SSHTunnel?
    let sshConfigHosts: [SSHConfigHost]
    let onSaved: () -> Void
    let onCancel: () -> Void

    @ObservedObject private var tunnelManager = SSHTunnelManager.shared

    @State private var name = ""
    @State private var selection: HostSelection?
    @State private var type: SSHTunnelType = .local
    @State private var bindHost = "127.0.0.1"
    @State private var bindPortString = "3306"
    @State private var targetHost = "localhost"
    @State private var targetPortString = "3306"
    @State private var autoReconnect = false
    @State private var saveErrorMessage: String?
    @State private var showQuickHostSheet = false
    @State private var copiedCommand = false

    enum HostSelection: Hashable {
        case saved(UUID)
        case sshConfigAlias(String)
    }

    private var previewHostProfile: TunnelHostProfile? {
        switch selection {
        case .saved(let id):
            return tunnelManager.host(for: id)
        case .sshConfigAlias(let alias):
            if let entry = sshConfigHosts.first(where: { $0.hostPattern == alias }) {
                return TunnelHostProfile.fromSSHConfig(entry, asAlias: true)
            }
            return TunnelHostProfile(name: alias, source: .sshConfig, sshConfigAlias: alias)
        case nil:
            return nil
        }
    }

    private var draftTunnel: SSHTunnel {
        let trim: (String) -> String = { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let bPort = Int(trim(bindPortString)) ?? 0
        let tPort = Int(trim(targetPortString)) ?? 0
        return SSHTunnel(
            id: existingTunnel?.id ?? UUID(),
            name: trim(name),
            type: type,
            hostId: previewHostProfile?.id ?? UUID(),
            bindHost: trim(bindHost),
            bindPort: bPort,
            targetHost: trim(targetHost),
            targetPort: tPort,
            autoReconnect: autoReconnect
        )
    }

    private var validationMessage: String? {
        if selection == nil {
            return "请选择或新建一台远程 SSH 服务器"
        }
        let d = draftTunnel
        if !(1...65535).contains(d.bindPort) {
            return bindPortString.trimmingCharacters(in: .whitespaces).isEmpty ? "请填写监听端口" : "监听端口须为 1–65535"
        }
        if d.type != .dynamic && !(1...65535).contains(d.targetPort) {
            return targetPortString.trimmingCharacters(in: .whitespaces).isEmpty ? "请填写目标端口" : "目标端口须为 1–65535"
        }
        return d.isValid ? nil : "隧道参数无效，请检查地址与端口"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.swap")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(PadStyle.accent)
                Text(existingTunnel == nil ? "新建端口转发隧道" : "编辑端口转发隧道")
                    .font(.headline)
                Spacer()
            }

            // 隧道名称
            VStack(alignment: .leading, spacing: 4) {
                Text("隧道名称（留空则自动按端口命名）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PadStyle.secondary)
                TextField("例如：生产库 MySQL 映射", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            // 远程服务器（已保存列表 + 直接选用 ~/.ssh/config + 就地新建）
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("远程 SSH 服务器")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PadStyle.secondary)
                    Spacer()
                    PadActionButton("快捷新建服务器", icon: "plus", tint: PadStyle.accent) {
                        showQuickHostSheet = true
                    }
                }

                if tunnelManager.hosts.isEmpty && sshConfigHosts.isEmpty {
                    Text("暂无可用服务器，请点击右侧「快捷新建服务器」添加")
                        .font(.caption)
                        .foregroundStyle(PadStyle.warning)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
                } else {
                    Picker("远程服务器", selection: $selection) {
                        if selection == nil {
                            Text("请选择服务器…").tag(Optional<HostSelection>.none)
                        }
                        if !tunnelManager.hosts.isEmpty {
                            Section("已保存服务器") {
                                ForEach(tunnelManager.hosts) { host in
                                    Text("\(host.name) — \(host.displayEndpoint)")
                                        .tag(Optional(HostSelection.saved(host.id)))
                                }
                            }
                        }
                        let unimportedConfig = sshConfigHosts.filter { entry in
                            !tunnelManager.hosts.contains {
                                $0.source == .sshConfig && $0.sshConfigAlias?.caseInsensitiveCompare(entry.hostPattern) == .orderedSame
                            }
                        }
                        if !unimportedConfig.isEmpty {
                            Section("~/.ssh/config 直选（选中即自动关联）") {
                                ForEach(unimportedConfig) { entry in
                                    let userPart = entry.user.isEmpty ? "" : "\(entry.user)@"
                                    Text("\(entry.hostPattern) (\(userPart)\(entry.hostName):\(entry.port))")
                                        .tag(Optional(HostSelection.sshConfigAlias(entry.hostPattern)))
                                }
                            }
                        }
                    }
                    .labelsHidden()
                }
            }

            // 转发类型
            VStack(alignment: .leading, spacing: 5) {
                Text("转发类型")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PadStyle.secondary)
                Picker("类型", selection: $type) {
                    ForEach(SSHTunnelType.allCases) { item in
                        Text(item.shortLabel).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text("\(type.displayName)：\(type.shortDescription)")
                    .font(.caption2)
                    .foregroundStyle(PadStyle.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 地址与端口配置
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(type == .remote ? "远程绑定地址与端口" : "本地监听地址与端口")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PadStyle.secondary)
                    HStack(spacing: 6) {
                        TextField("127.0.0.1", text: $bindHost)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 130, maxWidth: .infinity)
                        Text(":")
                        TextField("端口", text: $bindPortString)
                            .textFieldStyle(.roundedBorder)
                            .monospacedDigit()
                            .frame(width: 72)
                    }
                }

                if type != .dynamic {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(type == .remote ? "本地目标地址与端口" : "远程目标地址与端口")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PadStyle.secondary)
                        HStack(spacing: 6) {
                            TextField("localhost", text: $targetHost)
                                .textFieldStyle(.roundedBorder)
                                .frame(minWidth: 130, maxWidth: .infinity)
                            Text(":")
                            TextField("端口", text: $targetPortString)
                                .textFieldStyle(.roundedBorder)
                                .monospacedDigit()
                                .frame(width: 72)
                        }
                    }
                }
            }

            // 等效命令预览
            if let host = previewHostProfile, validationMessage == nil {
                let cmd = SSHTunnelManager.displaySSHCommand(tunnel: draftTunnel, host: host)
                HStack(spacing: 8) {
                    Text(cmd)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(PadStyle.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(cmd, forType: .string)
                        copiedCommand = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedCommand = false }
                    } label: {
                        Image(systemName: copiedCommand ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                            .foregroundStyle(copiedCommand ? PadStyle.success : PadStyle.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("复制等效 SSH 命令")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Toggle("断线自动重连（异常退出 255 时指数退避重试，最多 5 次）", isOn: $autoReconnect)
                .font(.caption)

            Divider()

            HStack(spacing: 10) {
                if let err = saveErrorMessage ?? validationMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(saveErrorMessage != nil ? PadStyle.error : PadStyle.warning)
                        .lineLimit(2)
                }
                Spacer()
                Button("取消", role: .cancel, action: onCancel)
                Button("保存", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validationMessage != nil)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onChange(of: bindHost) { _, _ in saveErrorMessage = nil }
        .onChange(of: bindPortString) { _, _ in saveErrorMessage = nil }
        .onChange(of: targetHost) { _, _ in saveErrorMessage = nil }
        .onChange(of: targetPortString) { _, _ in saveErrorMessage = nil }
        .onChange(of: type) { _, _ in saveErrorMessage = nil }
        .onChange(of: selection) { _, _ in saveErrorMessage = nil }
        .onAppear {
            if let existing = existingTunnel {
                name = existing.name
                type = existing.type
                bindHost = existing.bindHost
                bindPortString = String(existing.bindPort)
                targetHost = existing.targetHost
                targetPortString = String(existing.targetPort)
                autoReconnect = existing.autoReconnect
                if tunnelManager.host(for: existing.hostId) != nil {
                    selection = .saved(existing.hostId)
                }
            } else if let firstSaved = tunnelManager.hosts.first {
                selection = .saved(firstSaved.id)
            } else if let firstConfig = sshConfigHosts.first {
                selection = .sshConfigAlias(firstConfig.hostPattern)
            }
        }
        .sheet(isPresented: $showQuickHostSheet) {
            AddOrEditHostSheet(
                existingHost: nil,
                sshConfigHosts: sshConfigHosts,
                onSaved: { newHost in
                    selection = .saved(newHost.id)
                    showQuickHostSheet = false
                },
                onCancel: {
                    showQuickHostSheet = false
                }
            )
        }
    }

    private func save() {
        guard let selection else { return }
        let resolvedHostId: UUID
        switch selection {
        case .saved(let id):
            resolvedHostId = id
        case .sshConfigAlias(let alias):
            if let entry = sshConfigHosts.first(where: { $0.hostPattern == alias }) {
                resolvedHostId = tunnelManager.ensureHostFromSSHConfig(entry, asAlias: true).id
            } else {
                let manual = TunnelHostProfile(name: alias, source: .sshConfig, sshConfigAlias: alias)
                do {
                    try tunnelManager.addHost(manual)
                    resolvedHostId = manual.id
                } catch {
                    saveErrorMessage = error.localizedDescription
                    return
                }
            }
        }

        var finalTunnel = draftTunnel
        finalTunnel.hostId = resolvedHostId

        do {
            if existingTunnel != nil {
                let wasRunning = tunnelManager.state(for: finalTunnel.id).canStop
                try tunnelManager.updateTunnel(finalTunnel)
                if wasRunning {
                    tunnelManager.stopTunnel(id: finalTunnel.id)
                    try? tunnelManager.startTunnel(id: finalTunnel.id)
                }
            } else {
                try tunnelManager.addTunnel(finalTunnel)
            }
            onSaved()
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }
}

/// 新建/编辑远程 SSH 服务器配置弹窗
struct AddOrEditHostSheet: View {
    let existingHost: TunnelHostProfile?
    let sshConfigHosts: [SSHConfigHost]
    let onSaved: (TunnelHostProfile) -> Void
    let onCancel: () -> Void

    @ObservedObject private var tunnelManager = SSHTunnelManager.shared

    @State private var source: TunnelHostSource = .custom
    @State private var name = ""
    @State private var sshConfigAlias = ""
    @State private var host = ""
    @State private var portString = "22"
    @State private var username = NSUserName()
    @State private var authMethod: TunnelHostAuthMethod = .agent
    @State private var identityFilePath = ""
    @State private var password = ""
    @State private var persistPassword = true
    @State private var proxyJump = ""
    @State private var forwardAgent = false
    @State private var keepAliveSeconds = 15
    @State private var showAdvanced = false

    @State private var testStatus: TunnelManagerSheet.HostTestStatus?
    @State private var saveErrorMessage: String?

    private var draftProfile: TunnelHostProfile {
        let portVal = Int(portString.trimmingCharacters(in: .whitespaces)) ?? 22
        let matchedConfig = sshConfigHosts.first {
            $0.hostPattern.caseInsensitiveCompare(sshConfigAlias.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        }
        return TunnelHostProfile(
            id: existingHost?.id ?? UUID(),
            name: name,
            source: source,
            sshConfigAlias: source == .sshConfig ? sshConfigAlias : nil,
            host: source == .sshConfig ? (matchedConfig?.hostName ?? host) : host,
            port: source == .sshConfig ? (matchedConfig?.port ?? portVal) : portVal,
            username: source == .sshConfig ? (matchedConfig?.user ?? username) : username,
            authMethod: source == .sshConfig ? .agent : authMethod,
            identityFilePath: authMethod == .privateKey ? identityFilePath : nil,
            proxyJump: proxyJump,
            forwardAgent: forwardAgent,
            keepAliveIntervalSeconds: keepAliveSeconds
        )
    }

    private var validationError: String? {
        switch source {
        case .sshConfig:
            let cleanAlias = sshConfigAlias.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanAlias.isEmpty { return "请选择或填写 ~/.ssh/config 中的 Host 别名" }
            if cleanAlias.contains(where: \.isWhitespace) { return "SSH 别名不能包含空白字符" }
            return nil
        case .custom:
            let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanHost.isEmpty { return "请填写服务器 IP 或域名" }
            if cleanHost.contains(where: \.isWhitespace) { return "主机地址不能包含空白字符" }
            guard let p = Int(portString.trimmingCharacters(in: .whitespaces)), (1...65535).contains(p) else {
                return "SSH 端口须为 1–65535"
            }
            if authMethod == .privateKey && identityFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "请选择私钥文件路径"
            }
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "server.rack")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(PadStyle.accent)
                Text(existingHost == nil ? "新建远程服务器" : "编辑远程服务器")
                    .font(.headline)
                Spacer()
            }

            Picker("配置方式", selection: $source) {
                ForEach(TunnelHostSource.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if source == .sshConfig {
                sshConfigForm
            } else {
                customForm
            }

            DisclosureGroup("高级选项（跳板机 / Agent 转发 / 心跳）", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    if source == .custom {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("跳板机 ProxyJump (-J)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PadStyle.secondary)
                            TextField("例如：bastion 或 user@jump1:22,user@jump2", text: $proxyJump)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    HStack(spacing: 16) {
                        Toggle("启用 Agent 转发 (ForwardAgent)", isOn: $forwardAgent)
                            .font(.caption)

                        Spacer()

                        HStack(spacing: 6) {
                            Text("心跳间隔")
                                .font(.caption)
                                .foregroundStyle(PadStyle.secondary)
                            Picker("", selection: $keepAliveSeconds) {
                                Text("10s").tag(10)
                                Text("15s").tag(15)
                                Text("30s").tag(30)
                                Text("60s").tag(60)
                            }
                            .labelsHidden()
                            .frame(width: 72)
                        }
                    }
                }
                .padding(.top, 6)
            }
            .font(.caption.weight(.medium))

            Divider()

            HStack(spacing: 10) {
                PadActionButton("测试连通性", icon: "bolt.horizontal", tint: PadStyle.secondary) {
                    runConnectionTest()
                }
                .disabled(validationError != nil)

                switch testStatus {
                case .testing:
                    ProgressView().controlSize(.small)
                case .success(let msg):
                    Text(msg)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(PadStyle.success)
                case .failure(let msg):
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundStyle(PadStyle.error)
                        .lineLimit(1)
                        .help(msg)
                case nil:
                    if let err = saveErrorMessage ?? validationError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(saveErrorMessage != nil ? PadStyle.error : PadStyle.warning)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Button("取消", role: .cancel, action: onCancel)
                Button("保存", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validationError != nil)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear(perform: populateInitialValues)
    }

    private var sshConfigForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !sshConfigHosts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("快速选取 ~/.ssh/config 主机")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PadStyle.secondary)
                    Picker("SSH Config 主机", selection: Binding(
                        get: { sshConfigAlias },
                        set: { newAlias in
                            sshConfigAlias = newAlias
                            if name.trimmingCharacters(in: .whitespaces).isEmpty || sshConfigHosts.contains(where: { $0.hostPattern == name }) {
                                name = newAlias
                            }
                        }
                    )) {
                        Text("请选择…").tag("")
                        ForEach(sshConfigHosts) { entry in
                            let userPrefix = entry.user.isEmpty ? "" : "\(entry.user)@"
                            Text("\(entry.hostPattern) (\(userPrefix)\(entry.hostName):\(entry.port))")
                                .tag(entry.hostPattern)
                        }
                    }
                    .labelsHidden()
                }
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Host 别名（传给 ssh）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PadStyle.secondary)
                    TextField("例如：prod-bastion", text: $sshConfigAlias)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("显示名称")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PadStyle.secondary)
                    TextField("留空默认同别名", text: $name)
                        .textFieldStyle(.roundedBorder)
                }
            }

            if let matched = sshConfigHosts.first(where: { $0.hostPattern.caseInsensitiveCompare(sshConfigAlias) == .orderedSame }) {
                let userPart = matched.user.isEmpty ? "(系统默认)" : matched.user
                let keyPart = matched.identityFile ?? "默认密钥 / Agent"
                Text("解析结果：\(userPart)@\(matched.hostName):\(matched.port) · 密钥 \(keyPart)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(PadStyle.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
            } else {
                Text("直接复用本机 ~/.ssh/config 中的 HostName、User、Port、IdentityFile 与 ProxyJump。")
                    .font(.caption2)
                    .foregroundStyle(PadStyle.secondary)
            }
        }
    }

    private var customForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("显示名称（留空默认同主机地址）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PadStyle.secondary)
                TextField("例如：阿里云生产机", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("主机 IP / 域名")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PadStyle.secondary)
                    TextField("例如：10.0.1.25", text: $host)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("端口")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PadStyle.secondary)
                    TextField("22", text: $portString)
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .frame(width: 72)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("用户名")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PadStyle.secondary)
                    TextField("root", text: $username)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("认证方式")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PadStyle.secondary)
                Picker("认证方式", selection: $authMethod) {
                    ForEach(TunnelHostAuthMethod.allCases) { method in
                        Text(method.displayName).tag(method)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if authMethod == .privateKey {
                    HStack(spacing: 8) {
                        TextField("~/.ssh/id_ed25519", text: $identityFilePath)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                        Button("选择…") {
                            browsePrivateKey()
                        }
                    }
                } else if authMethod == .password {
                    SecureField(
                        existingHost != nil && tunnelManager.hasSavedPassword(for: existingHost!.id)
                            ? "已保存本机密码（留空保持不变）"
                            : "输入 SSH 登录密码（留空则启动时询问）",
                        text: $password
                    )
                    .textFieldStyle(.roundedBorder)
                    Toggle("记住密码到本机（仅存本机 0600 文件，不同步到资料库）", isOn: $persistPassword)
                        .font(.caption2)
                        .foregroundStyle(PadStyle.secondary)
                }
            }
        }
    }

    private func populateInitialValues() {
        if let existing = existingHost {
            source = existing.source
            name = existing.name
            sshConfigAlias = existing.sshConfigAlias ?? ""
            host = existing.host
            portString = String(existing.port)
            username = existing.username
            authMethod = existing.authMethod
            identityFilePath = existing.identityFilePath ?? ""
            proxyJump = existing.proxyJump ?? ""
            forwardAgent = existing.forwardAgent
            keepAliveSeconds = existing.keepAliveIntervalSeconds
            persistPassword = tunnelManager.hasPersistedPassword(for: existing.id)
            showAdvanced = (existing.proxyJump != nil) || existing.forwardAgent || existing.keepAliveIntervalSeconds != 15
        } else if sshConfigHosts.isEmpty {
            source = .custom
        }
    }

    private func browsePrivateKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        let sshDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh", isDirectory: true)
        if FileManager.default.fileExists(atPath: sshDir.path) {
            panel.directoryURL = sshDir
        }
        panel.message = "选择 SSH 私钥文件"
        if panel.runModal() == .OK, let url = panel.url {
            identityFilePath = url.path
        }
    }

    private func runConnectionTest() {
        testStatus = .testing
        let snapshot = draftProfile
        Task {
            let result = await tunnelManager.testHostConnection(snapshot)
            await MainActor.run {
                testStatus = result.reachable ? .success(result.message) : .failure(result.message)
            }
        }
    }

    private func save() {
        let profile = draftProfile
        do {
            if existingHost != nil {
                try tunnelManager.updateHost(
                    profile,
                    password: password.isEmpty ? nil : password,
                    persistPassword: authMethod == .password ? persistPassword : nil
                )
            } else {
                try tunnelManager.addHost(
                    profile,
                    password: password.isEmpty ? nil : password,
                    persistPassword: persistPassword
                )
            }
            onSaved(profile)
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - 链路诊断与实时日志视图

struct TunnelDiagnosticsSheet: View {
    let tunnel: SSHTunnel
    let host: TunnelHostProfile?
    @ObservedObject var tunnelManager: SSHTunnelManager
    @Environment(\.dismiss) private var dismiss

    @State private var report: SSHTunnelDiagnosticReport?
    @State private var isRunning = false
    @State private var statusBanner: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "stethoscope")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(PadStyle.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("隧道链路诊断 · \(tunnel.name)")
                        .font(.headline)
                    Text(tunnel.openSSHSpecifier)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(PadStyle.secondary)
                }
                Spacer()
                if isRunning {
                    ProgressView().controlSize(.small)
                }
                PadActionButton("重新检测", icon: "arrow.clockwise", tint: PadStyle.accent) {
                    runDiagnostics()
                }
                .disabled(isRunning)
                PadIconButton(icon: "xmark", label: "关闭", size: 24, iconSize: 11) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            Divider()

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(PadStyle.success)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PadStyle.success.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }

            if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        diagnosticRow(
                            title: "本地监听端口",
                            ok: report.isLocalPortAvailable,
                            detail: report.localPortMessage
                        )
                        diagnosticRow(
                            title: "SSH Agent (SSH_AUTH_SOCK)",
                            ok: report.isSSHAuthSockAvailable || !report.forwardAgentEnabled,
                            detail: report.isSSHAuthSockAvailable
                                ? "可用：\(report.sshAuthSockPath ?? "")"
                                : (report.forwardAgentEnabled ? "未检测到有效的 SSH_AUTH_SOCK，Agent 转发可能失败" : "未设置 SSH_AUTH_SOCK（当前未开启 ForwardAgent）")
                        )

                        VStack(alignment: .leading, spacing: 6) {
                            Text("跳板链路与目标可达性（\(report.hopResults.count) 跳）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PadStyle.secondary)
                            ForEach(report.hopResults) { hop in
                                diagnosticRow(
                                    title: "\(hop.label) · \(hop.host):\(hop.port)",
                                    ok: hop.isReachable && !hop.hasHostKeyConflict,
                                    detail: hop.message
                                )
                            }
                        }

                        if report.hasHostKeyConflict, let cHost = report.conflictHost, let cPort = report.conflictPort {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(PadStyle.error)
                                Text("检测到 \(cHost):\(cPort) 主机指纹冲突")
                                    .font(.caption)
                                    .foregroundStyle(PadStyle.error)
                                Spacer()
                                PadActionButton("移除旧指纹", icon: "trash", tint: PadStyle.warning) {
                                    do {
                                        try SSHTunnelManager.clearHostKeyConflict(host: cHost, port: cPort)
                                        statusBanner = "已从 known_hosts 移除冲突记录，正在重新诊断…"
                                        runDiagnostics()
                                    } catch {
                                        statusBanner = "清理失败：\(error.localizedDescription)"
                                    }
                                }
                            }
                            .padding(10)
                            .background(PadStyle.error.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            } else if host == nil {
                Text("未找到关联的远程服务器配置，无法诊断远端链路。")
                    .font(.caption)
                    .foregroundStyle(PadStyle.error)
                Spacer()
            } else {
                VStack {
                    Spacer()
                    ProgressView("正在检查本地端口与跳板链路…")
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }

            Divider()
            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(PadStyle.s4)
        .frame(width: 560, height: 420)
        .onAppear { runDiagnostics() }
    }

    private func diagnosticRow(title: String, ok: Bool, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.system(size: 13))
                .foregroundStyle(ok ? PadStyle.success : PadStyle.error)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PadStyle.primary)
                Text(detail)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(PadStyle.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
        }
        .padding(8)
        .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6))
    }

    private func runDiagnostics() {
        guard let host else { return }
        isRunning = true
        Task {
            let result = await tunnelManager.diagnoseTunnel(tunnel, host: host)
            await MainActor.run {
                report = result
                isRunning = false
            }
        }
    }
}

struct TunnelLogViewerSheet: View {
    let tunnel: SSHTunnel
    @ObservedObject var tunnelManager: SSHTunnelManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let lines = tunnelManager.stderrLogs[tunnel.id] ?? []
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "text.alignleft")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(PadStyle.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("隧道实时诊断日志 · \(tunnel.name)")
                        .font(.headline)
                    Text("显示最近 \(lines.count) 行 stderr / 自动重连记录")
                        .font(.caption)
                        .foregroundStyle(PadStyle.secondary)
                }
                Spacer()
                PadActionButton("复制", icon: "doc.on.doc", tint: PadStyle.secondary) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(tunnelManager.stderrLogText(for: tunnel.id), forType: .string)
                }
                .disabled(lines.isEmpty)
                PadActionButton("清空", icon: "trash", tint: PadStyle.secondary) {
                    tunnelManager.clearStderrLog(for: tunnel.id)
                }
                .disabled(lines.isEmpty)
                PadIconButton(icon: "xmark", label: "关闭", size: 24, iconSize: 11) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            Divider()

            ScrollView {
                Text(lines.isEmpty ? "（暂无 stderr 日志输出）" : lines.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(PadStyle.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6))

            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(PadStyle.s4)
        .frame(width: 620, height: 420)
    }
}
