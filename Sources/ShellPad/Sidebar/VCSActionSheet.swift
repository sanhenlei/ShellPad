import AppKit
import ShellPadCore
import SwiftUI

/// 可复用的 AI 提交信息生成配置编辑器（同时用于 `VCSActionSheet` 内联区和 `SettingsView` 的 AI 标签页）
struct AIConfigEditorView: View {
    @ObservedObject private var settings = ShellPadSettings.shared
    @ObservedObject private var secretStore = AISecretStore.shared
    @State private var apiKeyInput: String = ""
    @State private var isTesting = false
    @State private var testResult: (succeeded: Bool, message: String)?

    private var detectedEnvName: String? {
        guard secretStore.apiKey.isEmpty else { return nil }
        return secretStore.resolvedAPIKey(baseURL: settings.aiAPIBaseURL).sourceEnvName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("生成模式", selection: $settings.aiProviderMode) {
                Text("OpenAI 兼容接口").tag("openai")
                Text("自定义本地 CLI").tag("cli")
            }
            .pickerStyle(.segmented)

            if settings.aiProviderMode == "openai" {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("预设")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.secondary)
                            .frame(width: 56, alignment: .trailing)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(AIProviderPreset.all) { preset in
                                    Button(preset.title) {
                                        settings.aiAPIBaseURL = preset.baseURL
                                        settings.aiModelName = preset.model
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        Text("Base URL")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.secondary)
                            .frame(width: 56, alignment: .trailing)
                        TextField(
                            "",
                            text: $settings.aiAPIBaseURL,
                            prompt: Text("https://api-inference.modelscope.cn/v1")
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity)
                    }

                    HStack(spacing: 6) {
                        Text("模型")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.secondary)
                            .frame(width: 56, alignment: .trailing)
                        TextField(
                            "",
                            text: $settings.aiModelName,
                            prompt: Text("Qwen/Qwen2.5-Coder-32B-Instruct")
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity)
                    }

                    HStack(spacing: 6) {
                        Text("API Key")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.secondary)
                            .frame(width: 56, alignment: .trailing)
                        SecureField(
                            "",
                            text: $apiKeyInput,
                            prompt: Text(detectedEnvName.map { "留空则使用环境变量 \($0)" } ?? "可选（Ollama 无需填写）")
                        )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .onChange(of: apiKeyInput) { _, newValue in
                            secretStore.setAPIKey(newValue)
                            testResult = nil
                        }
                    }

                    if let envName = detectedEnvName {
                        HStack(spacing: 4) {
                            Spacer().frame(width: 60)
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(PadStyle.success)
                            Text("已自动检测到环境变量 \(envName)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(PadStyle.success)
                        }
                    } else {
                        Text("API Key 仅保存在本机 0600 权限文件中，不会写入云盘或 UserDefaults。")
                            .font(.system(size: 10))
                            .foregroundStyle(PadStyle.tertiary)
                            .padding(.leading, 62)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("预设")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.secondary)
                            .frame(width: 42, alignment: .trailing)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(AICLIPreset.all) { preset in
                                    Button(preset.title) {
                                        settings.aiCLICommand = preset.command
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }

                    HStack(alignment: .top, spacing: 6) {
                        Text("命令")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.secondary)
                            .frame(width: 42, alignment: .trailing)
                            .padding(.top, 5)
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $settings.aiCLICommand)
                                .font(.system(size: 11, design: .monospaced))
                                .scrollContentBackground(.hidden)
                                .padding(4)
                                .frame(height: 56)
                                .background(PadStyle.elevatedSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(PadStyle.border.opacity(0.6), lineWidth: 0.75)
                                )
                            if settings.aiCLICommand.isEmpty {
                                Text("点击上方预设，或输入自定义 CLI 命令…")
                                    .font(.system(size: 11))
                                    .foregroundStyle(PadStyle.tertiary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 8)
                                    .allowsHitTesting(false)
                            }
                        }
                    }

                    Text("支持 {{prompt}}（完整提示词+diff）或 {{diff}} 占位符；未写占位符时内容通过 stdin 传入，工作目录为当前仓库。")
                        .font(.system(size: 10))
                        .foregroundStyle(PadStyle.tertiary)
                        .padding(.leading, 48)
                }
            }

            Divider()
                .padding(.top, 2)

            HStack(spacing: 8) {
                Button {
                    Task { await runConnectionTest() }
                } label: {
                    HStack(spacing: 5) {
                        if isTesting {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "bolt.horizontal.fill")
                                .font(.system(size: 10.5))
                        }
                        Text(settings.aiProviderMode == "cli" ? "测试命令" : "测试连接")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isTesting)

                if let testResult {
                    HStack(alignment: .top, spacing: 4) {
                        Image(systemName: testResult.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(testResult.succeeded ? PadStyle.success : PadStyle.error)
                            .padding(.top, 1)
                        Text(testResult.message)
                            .font(.system(size: 10.5))
                            .foregroundStyle(testResult.succeeded ? PadStyle.success : PadStyle.error)
                            .lineLimit(2)
                            .help(testResult.message)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .onAppear {
            apiKeyInput = secretStore.apiKey
        }
        .onChange(of: settings.aiProviderMode) { _, _ in
            testResult = nil
        }
        .onChange(of: settings.aiAPIBaseURL) { _, _ in
            testResult = nil
        }
        .onChange(of: settings.aiModelName) { _, _ in
            testResult = nil
        }
        .onChange(of: settings.aiCLICommand) { _, _ in
            testResult = nil
        }
    }

    private func runConnectionTest() async {
        isTesting = true
        testResult = nil
        let start = Date()
        defer { isTesting = false }

        do {
            if settings.aiProviderMode == "cli" {
                _ = try await CommitMessageGenerator.testCLI(command: settings.aiCLICommand)
                let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
                testResult = (true, "命令可用 (\(elapsed)s)")
            } else {
                let resolvedKey = secretStore.resolvedAPIKey(baseURL: settings.aiAPIBaseURL).key
                _ = try await CommitMessageGenerator.testOpenAI(
                    baseURL: settings.aiAPIBaseURL,
                    apiKey: resolvedKey,
                    model: settings.aiModelName
                )
                let elapsed = String(format: "%.1f", Date().timeIntervalSince(start))
                testResult = (true, "连接成功 (\(elapsed)s)")
            }
        } catch {
            testResult = (false, error.localizedDescription)
        }
    }
}

/// Git / SVN 详情与操作弹窗（拉取 / 推送 / 提交 + AI 生成提交信息）
struct VCSActionSheet: View {
    let repoPath: String
    let repoName: String
    let initialTab: VCSActionTab
    let status: DirectoryVCSStatus
    let onDidExecuteAction: () -> Void
    let onDismiss: () -> Void

    @ObservedObject private var settings = ShellPadSettings.shared
    @ObservedObject private var secretStore = AISecretStore.shared

    @State private var activeTab: VCSActionTab
    @State private var detail: VCSActionDetail?
    @State private var isLoadingDetail = true
    @State private var selectedFilePaths: Set<String> = []
    @State private var commitMessage = ""
    @State private var isGeneratingMessage = false
    @State private var aiError: String?
    @State private var showAIConfig = false
    @State private var isExecuting = false
    @State private var commandResult: VCSCommandResult?
    @State private var resultPanelHeight: CGFloat = defaultResultPanelHeight
    @State private var completedTabs: Set<VCSActionTab> = []

    static let defaultResultPanelHeight: CGFloat = 128
    static let expandedResultPanelHeight: CGFloat = 240

    static func resultPanelHeightRange(showsCommitMessageEditor: Bool) -> ClosedRange<CGFloat> {
        showsCommitMessageEditor ? 84...160 : 90...260
    }

    static func clampedResultPanelHeight(_ height: CGFloat, showsCommitMessageEditor: Bool) -> CGFloat {
        let range = resultPanelHeightRange(showsCommitMessageEditor: showsCommitMessageEditor)
        return min(max(height, range.lowerBound), range.upperBound)
    }

    init(
        repoPath: String,
        repoName: String,
        initialTab: VCSActionTab,
        status: DirectoryVCSStatus,
        onDidExecuteAction: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.repoPath = repoPath
        self.repoName = repoName
        self.initialTab = initialTab
        self.status = status
        self.onDidExecuteAction = onDidExecuteAction
        self.onDismiss = onDismiss
        _activeTab = State(initialValue: (status.kind == .svn && initialTab == .push) ? .commit : initialTab)
    }

    private var availableTabs: [VCSActionTab] {
        status.kind == .git ? [.pull, .push, .commit] : [.pull, .commit]
    }

    private var currentBranch: String? {
        detail?.branch ?? status.branch
    }

    private var selectedFiles: [VCSChangeFile] {
        guard let detail else { return [] }
        return detail.changedFiles.filter { selectedFilePaths.contains($0.path) }
    }

    private var canCommit: Bool {
        !selectedFiles.isEmpty && !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isExecuting
    }

    private var showsCommitMessageEditor: Bool {
        activeTab == .commit
            && (!(detail?.changedFiles.isEmpty ?? true)
                || !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var currentResultHeightRange: ClosedRange<CGFloat> {
        Self.resultPanelHeightRange(showsCommitMessageEditor: showsCommitMessageEditor)
    }

    private var effectiveResultPanelHeight: CGFloat {
        Self.clampedResultPanelHeight(resultPanelHeight, showsCommitMessageEditor: showsCommitMessageEditor)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .fixedSize(horizontal: false, vertical: true)
            Divider()

            tabPickerBar
                .fixedSize(horizontal: false, vertical: true)
            Divider()

            contentArea
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()

            if let commandResult {
                VCSResultResizeHandle(
                    height: Binding(
                        get: { effectiveResultPanelHeight },
                        set: { newValue in
                            resultPanelHeight = Self.clampedResultPanelHeight(
                                newValue,
                                showsCommitMessageEditor: showsCommitMessageEditor
                            )
                        }
                    ),
                    range: currentResultHeightRange
                )
                resultBar(commandResult)
                    .frame(height: effectiveResultPanelHeight)
            }

            Divider()
            footerBar
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 620, height: 540)
        .background(PadStyle.surface)
        .sheet(isPresented: $showAIConfig) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label("AI 提交信息设置", systemImage: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .fixedSize(horizontal: false, vertical: true)
                Divider()

                ScrollView {
                    AIConfigEditorView()
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)

                Divider()
                HStack {
                    Spacer()
                    Button("完成") {
                        showAIConfig = false
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 520, height: 380)
            .background(PadStyle.surface)
        }
        .task {
            await reloadDetail(resetSelection: true)
        }
    }

    // MARK: - 头部

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill")
                .font(.system(size: 16))
                .foregroundStyle(PadStyle.accent)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(repoName)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                    Text(status.kind == .git ? (currentBranch.map { "Git · \($0)" } ?? "Git") : "SVN")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PadStyle.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(PadStyle.accent.opacity(0.12), in: Capsule())
                }
                Text(FavoriteDirectoriesStore.abbreviatePath(repoPath))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(PadStyle.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            PadIconButton(
                icon: "sparkles",
                label: "配置 AI 提交信息生成",
                size: 26,
                iconSize: 12,
                isActive: showAIConfig
            ) {
                withAnimation(PadStyle.springSnappy) {
                    showAIConfig.toggle()
                }
            }

            PadIconButton(
                icon: "arrow.clockwise",
                label: "重新加载详情",
                size: 26,
                iconSize: 11.5
            ) {
                completedTabs.removeAll()
                Task { await reloadDetail(resetSelection: false) }
            }

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(PadStyle.secondary.opacity(0.7))
            }
            .buttonStyle(.plain)
            .help("关闭")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var tabPickerBar: some View {
        HStack {
            Picker("", selection: $activeTab) {
                ForEach(availableTabs, id: \.self) { tab in
                    Text(tabTitle(tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func tabTitle(_ tab: VCSActionTab) -> String {
        switch tab {
        case .pull:
            let count = detail.map { $0.kind == .git ? $0.incomingCommits.count : $0.incomingFiles.count } ?? status.pullCount
            return count > 0 ? "拉取 (\(count))" : "拉取"
        case .push:
            let count = detail?.outgoingCommits.count ?? status.pushCount
            return count > 0 ? "推送 (\(count))" : "推送"
        case .commit:
            let count = detail?.changedFiles.count ?? status.dirtyCount
            return count > 0 ? "未提交 (\(count))" : "未提交"
        }
    }

    // MARK: - 主体内容

    @ViewBuilder
    private var contentArea: some View {
        if isLoadingDetail && detail == nil {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在加载仓库详情…")
                    .font(.system(size: 12))
                    .foregroundStyle(PadStyle.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch activeTab {
            case .pull:
                pullTabContent
            case .push:
                pushTabContent
            case .commit:
                commitTabContent
            }
        }
    }

    @ViewBuilder
    private var pullTabContent: some View {
        if let detail {
            if detail.kind == .git {
                if detail.incomingCommits.isEmpty {
                    emptyState(icon: "checkmark.circle", title: "当前没有待拉取的提交", subtitle: "本地分支已与上游同步，或尚未执行 fetch。你仍可点击下方按钮执行 git pull。")
                } else {
                    commitListView(detail.incomingCommits, header: "待拉取提交（\(detail.incomingCommits.count)）")
                }
            } else {
                if detail.incomingFiles.isEmpty {
                    emptyState(icon: "checkmark.circle", title: "远端暂无待更新文件", subtitle: "你仍可点击下方按钮执行 svn update。")
                } else {
                    readOnlyFileListView(detail.incomingFiles, header: "远端待更新文件（\(detail.incomingFiles.count)）")
                }
            }
        }
    }

    @ViewBuilder
    private var pushTabContent: some View {
        if let detail {
            VStack(spacing: 0) {
                if !detail.changedFiles.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(nsColor: .systemOrange))
                        Text("检测到 \(detail.changedFiles.count) 个未提交改动，如需一并提交请切换到「未提交」页签。")
                            .font(.system(size: 11))
                            .foregroundStyle(PadStyle.secondary)
                        Spacer()
                        Button("去提交") {
                            activeTab = .commit
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color(nsColor: .systemOrange).opacity(0.08))
                    Divider()
                }

                if detail.outgoingCommits.isEmpty {
                    emptyState(icon: "checkmark.circle", title: "没有待推送的本地提交", subtitle: "所有本地提交均已推送至远端，或当前分支未关联上游。")
                } else {
                    commitListView(detail.outgoingCommits, header: "待推送提交（\(detail.outgoingCommits.count)）")
                }
            }
        }
    }

    @ViewBuilder
    private var commitTabContent: some View {
        if let detail {
            VStack(spacing: 0) {
                // 文件勾选区
                HStack(spacing: 8) {
                    Text("变更文件（已选 \(selectedFiles.count) / \(detail.changedFiles.count)）")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PadStyle.primary)
                    Spacer()
                    if !detail.changedFiles.isEmpty {
                        Button("全选") {
                            selectedFilePaths = Set(detail.changedFiles.map(\.path))
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(PadStyle.accent)

                        Button("取消全选") {
                            selectedFilePaths.removeAll()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(PadStyle.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(PadStyle.subtleSurface)

                Divider()

                if detail.changedFiles.isEmpty {
                    emptyState(icon: "checkmark.circle", title: "工作区干净", subtitle: "当前没有可提交的本地改动。")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(detail.changedFiles) { file in
                                let checked = Binding<Bool>(
                                    get: { selectedFilePaths.contains(file.path) },
                                    set: { isOn in
                                        if isOn {
                                            selectedFilePaths.insert(file.path)
                                        } else {
                                            selectedFilePaths.remove(file.path)
                                        }
                                    }
                                )
                                HStack(spacing: 8) {
                                    Toggle("", isOn: checked)
                                        .toggleStyle(.checkbox)
                                        .labelsHidden()
                                    statusCodeBadge(file.statusCode)
                                    Text(file.originalPath.map { "\($0) → \(file.path)" } ?? file.path)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(PadStyle.primary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    checked.wrappedValue.toggle()
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if showsCommitMessageEditor {
                    Divider()

                    // 提交信息输入区
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("提交信息")
                                .font(.system(size: 11.5, weight: .semibold))
                            Spacer()
                            if isGeneratingMessage {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini)
                                    Text("正在生成…")
                                        .font(.system(size: 11))
                                        .foregroundStyle(PadStyle.secondary)
                                }
                            } else {
                                Button {
                                    Task { await generateCommitMessage() }
                                } label: {
                                    Label("AI 生成", systemImage: "sparkles")
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(selectedFiles.isEmpty || isExecuting)
                            }
                        }

                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $commitMessage)
                                .font(.system(size: 12, design: .monospaced))
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .frame(height: 88)
                                .background(PadStyle.elevatedSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(PadStyle.border.opacity(0.6), lineWidth: 0.75)
                                )

                            if commitMessage.isEmpty {
                                Text("输入提交信息，或点击右上角「AI 生成」…")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(PadStyle.tertiary)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 10)
                                    .allowsHitTesting(false)
                            }
                        }

                        if let aiError {
                            HStack(spacing: 5) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(PadStyle.error)
                                Text(aiError)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(PadStyle.error)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: - 列表辅助视图

    private func commitListView(_ commits: [VCSCommitEntry], header: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(header)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(PadStyle.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PadStyle.subtleSurface)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(commits) { commit in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(commit.hash)
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(PadStyle.accent)
                                Text(commit.summary)
                                    .font(.system(size: 12))
                                    .foregroundStyle(PadStyle.primary)
                                    .lineLimit(2)
                                Spacer()
                            }
                            HStack(spacing: 8) {
                                Text(commit.author)
                                Text("·")
                                Text(commit.relativeTime)
                            }
                            .font(.system(size: 10.5))
                            .foregroundStyle(PadStyle.tertiary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        Divider()
                            .padding(.leading, 16)
                    }
                }
            }
        }
    }

    private func readOnlyFileListView(_ files: [VCSChangeFile], header: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(header)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(PadStyle.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PadStyle.subtleSurface)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(files) { file in
                        HStack(spacing: 8) {
                            statusCodeBadge(file.statusCode)
                            Text(file.path)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(PadStyle.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func statusCodeBadge(_ code: String) -> some View {
        let color: Color
        switch code {
        case "A", "?": color = PadStyle.success
        case "D", "!", "C": color = PadStyle.error
        case "U": color = PadStyle.accent
        case "R": color = .purple
        default: color = Color(nsColor: .systemOrange)
        }
        return Text(code)
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .frame(width: 18, height: 16)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
    }

    private func emptyState(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundStyle(PadStyle.secondary.opacity(0.5))
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(PadStyle.primary)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(PadStyle.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resultBar(_ result: VCSCommandResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(result.succeeded ? PadStyle.success : PadStyle.error)
                Text("\(result.commandSummary) \(result.succeeded ? "成功" : "失败")")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(result.succeeded ? PadStyle.success : PadStyle.error)
                Spacer()
                Button("清除") {
                    commandResult = nil
                    resultPanelHeight = Self.defaultResultPanelHeight
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(PadStyle.secondary)
            }
            ScrollView {
                Text(result.output)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(PadStyle.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(6)
            .background(PadStyle.subtleSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - 底部操作栏

    private var footerBar: some View {
        HStack(spacing: 8) {
            if isExecuting {
                ProgressView().controlSize(.small)
                Text("正在后台执行…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(PadStyle.secondary)
            }

            Spacer()

            Button("关闭") {
                onDismiss()
            }
            .keyboardShortcut(.cancelAction)

            switch activeTab {
            case .pull:
                Button(status.kind == .git ? "确认拉取 (git pull)" : "确认更新 (svn update)") {
                    Task { await executePull() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isExecuting || completedTabs.contains(.pull))

            case .push:
                Button("确认推送 (git push)") {
                    Task { await executePush() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isExecuting || completedTabs.contains(.push) || (detail?.outgoingCommits.isEmpty ?? true))

            case .commit:
                if status.kind == .git {
                    Button("仅提交") {
                        Task { await executeCommit(andPush: false) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canCommit)

                    Button("提交并推送") {
                        Task { await executeCommit(andPush: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCommit)
                } else {
                    Button("确认提交 (svn commit)") {
                        Task { await executeCommit(andPush: false) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCommit)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - 动作逻辑

    private func reloadDetail(resetSelection: Bool) async {
        isLoadingDetail = true
        let loaded = await VCSActionService.loadDetail(atPath: repoPath, kind: status.kind)
        detail = loaded
        if resetSelection {
            selectedFilePaths = Set(loaded.changedFiles.map(\.path))
        } else {
            let validPaths = Set(loaded.changedFiles.map(\.path))
            selectedFilePaths.formIntersection(validPaths)
            if selectedFilePaths.isEmpty && !loaded.changedFiles.isEmpty {
                selectedFilePaths = validPaths
            }
        }
        isLoadingDetail = false
    }

    private func adjustResultPanelHeight(for tab: VCSActionTab, succeeded: Bool) {
        let isTopEmpty: Bool
        switch tab {
        case .pull:
            isTopEmpty = detail.map { $0.incomingCommits.isEmpty && $0.incomingFiles.isEmpty } ?? true
        case .push:
            isTopEmpty = detail?.outgoingCommits.isEmpty ?? true
        case .commit:
            isTopEmpty = detail?.changedFiles.isEmpty ?? true
        }
        if succeeded && isTopEmpty {
            let targetHeight = Self.clampedResultPanelHeight(
                max(resultPanelHeight, Self.expandedResultPanelHeight),
                showsCommitMessageEditor: showsCommitMessageEditor
            )
            withAnimation(PadStyle.springSnappy) {
                resultPanelHeight = targetHeight
            }
        }
    }

    private func executePull() async {
        isExecuting = true
        let result = await VCSActionService.pull(atPath: repoPath, kind: status.kind)
        commandResult = result
        isExecuting = false
        if result.succeeded {
            completedTabs.insert(.pull)
            onDidExecuteAction()
            await reloadDetail(resetSelection: true)
            adjustResultPanelHeight(for: .pull, succeeded: true)
        }
    }

    private func executePush() async {
        isExecuting = true
        let result = await VCSActionService.push(atPath: repoPath)
        commandResult = result
        isExecuting = false
        if result.succeeded {
            completedTabs.insert(.push)
            onDidExecuteAction()
            await reloadDetail(resetSelection: false)
            adjustResultPanelHeight(for: .push, succeeded: true)
        }
    }

    private func executeCommit(andPush: Bool) async {
        isExecuting = true
        let filesToCommit = selectedFiles
        let message = commitMessage
        let result = await VCSActionService.commit(
            atPath: repoPath,
            kind: status.kind,
            files: filesToCommit,
            message: message,
            andPush: andPush
        )
        commandResult = result
        isExecuting = false
        if result.succeeded {
            completedTabs.insert(.commit)
            if andPush {
                completedTabs.insert(.push)
            }
            commitMessage = ""
            aiError = nil
            onDidExecuteAction()
            await reloadDetail(resetSelection: true)
            adjustResultPanelHeight(for: .commit, succeeded: true)
        }
    }

    private func generateCommitMessage() async {
        guard !selectedFiles.isEmpty else { return }
        aiError = nil
        isGeneratingMessage = true
        defer { isGeneratingMessage = false }

        let diff = await VCSActionService.collectDiffForCommit(
            atPath: repoPath,
            kind: status.kind,
            selectedFiles: selectedFiles
        )

        do {
            let generated: String
            if settings.aiProviderMode == "cli" {
                generated = try await CommitMessageGenerator.generateWithCLI(
                    command: settings.aiCLICommand,
                    diff: diff,
                    kind: status.kind,
                    branch: currentBranch,
                    workingDirectory: repoPath
                )
            } else {
                let resolvedKey = secretStore.resolvedAPIKey(baseURL: settings.aiAPIBaseURL).key
                generated = try await CommitMessageGenerator.generateWithOpenAI(
                    baseURL: settings.aiAPIBaseURL,
                    apiKey: resolvedKey,
                    model: settings.aiModelName,
                    diff: diff,
                    kind: status.kind,
                    branch: currentBranch
                )
            }
            commitMessage = generated
        } catch let err as CommitMessageError {
            aiError = err.localizedDescription
            if case .missingConfiguration = err {
                showAIConfig = true
            }
        } catch {
            aiError = error.localizedDescription
        }
    }
}

/// 命令结果区顶部的上下拖拽调高分割手柄
private struct VCSResultResizeHandle: View {
    @Binding var height: CGFloat
    let range: ClosedRange<CGFloat>
    @State private var dragStartHeight: CGFloat?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(hovering || dragStartHeight != nil ? PadStyle.accent.opacity(0.6) : PadStyle.border)
                .frame(height: hovering || dragStartHeight != nil ? 1.5 : 1)
            Capsule()
                .fill(hovering || dragStartHeight != nil ? PadStyle.accent : PadStyle.secondary.opacity(0.45))
                .frame(width: 32, height: 3)
        }
        .frame(height: 7)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { isHovering in
            hovering = isHovering
            if isHovering {
                NSCursor.resizeUpDown.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartHeight == nil {
                        dragStartHeight = height
                    }
                    if let start = dragStartHeight {
                        let next = start - value.translation.height
                        height = min(max(next, range.lowerBound), range.upperBound)
                    }
                }
                .onEnded { _ in
                    dragStartHeight = nil
                }
        )
    }
}
