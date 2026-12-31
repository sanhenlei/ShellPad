import Foundation

/// OpenAI 兼容接口常用预设
public struct AIProviderPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let baseURL: String
    public let model: String
    public let envKeyName: String?

    public static let all: [AIProviderPreset] = [
        AIProviderPreset(
            id: "modelscope",
            title: "ModelScope",
            baseURL: "https://api-inference.modelscope.cn/v1",
            model: "Qwen/Qwen2.5-Coder-32B-Instruct",
            envKeyName: "MODELSCOPE_API_KEY"
        ),
        AIProviderPreset(
            id: "deepseek",
            title: "DeepSeek",
            baseURL: "https://api.deepseek.com/v1",
            model: "deepseek-chat",
            envKeyName: "DEEPSEEK_API_KEY"
        ),
        AIProviderPreset(
            id: "dashscope",
            title: "通义千问",
            baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
            model: "qwen-plus",
            envKeyName: "DASHSCOPE_API_KEY"
        ),
        AIProviderPreset(
            id: "openai",
            title: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4o-mini",
            envKeyName: "OPENAI_API_KEY"
        ),
        AIProviderPreset(
            id: "ollama",
            title: "Ollama",
            baseURL: "http://localhost:11434/v1",
            model: "qwen2.5-coder:7b",
            envKeyName: nil
        ),
    ]
}

/// 自定义本地 CLI 命令常用预设
public struct AICLIPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let command: String

    public static let all: [AICLIPreset] = [
        AICLIPreset(
            id: "agy-helium",
            title: "agy (Helium)",
            command: "agy --model gemini-helium-low --disable-slash-commands --print={{prompt}}"
        ),
        AICLIPreset(
            id: "pi-ephemeral",
            title: "pi (无会话)",
            command: "pi -p --no-session --no-tools {{prompt}}"
        ),
        AICLIPreset(
            id: "ollama",
            title: "Ollama",
            command: "ollama run qwen2.5-coder:7b"
        ),
        AICLIPreset(
            id: "claude",
            title: "Claude",
            command: "claude -p"
        ),
    ]
}

/// 本机独占的 AI API Key 存储（0600 权限，不写入 UserDefaults / 云盘 / Keychain）
@MainActor
public final class AISecretStore: ObservableObject {
    public static let shared = AISecretStore()

    public let fileURL: URL
    private let fileManager = FileManager.default

    @Published public private(set) var apiKey: String = ""

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = appSupport
                .appendingPathComponent("ShellPad", isDirectory: true)
                .appendingPathComponent("ai_secrets.json")
        }
        load()
    }

    public func setAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = trimmed
        if trimmed.isEmpty {
            try? fileManager.removeItem(at: fileURL)
        } else {
            save(trimmed)
        }
    }

    /// 优先返回手动保存的 API Key，否则按 Base URL 自动匹配环境变量
    public func resolvedAPIKey(
        baseURL: String,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> (key: String, sourceEnvName: String?) {
        if !apiKey.isEmpty {
            return (apiKey, nil)
        }
        if let envName = Self.matchedEnvKeyName(for: baseURL),
           let value = environment[envName]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            return (value, envName)
        }
        return ("", nil)
    }

    nonisolated public static func matchedEnvKeyName(for baseURL: String) -> String? {
        let lower = baseURL.lowercased()
        if lower.contains("modelscope.cn") { return "MODELSCOPE_API_KEY" }
        if lower.contains("deepseek.com") { return "DEEPSEEK_API_KEY" }
        if lower.contains("dashscope.aliyuncs.com") { return "DASHSCOPE_API_KEY" }
        if lower.contains("openai.com") { return "OPENAI_API_KEY" }
        return nil
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data),
              let key = dict["apiKey"] else {
            apiKey = ""
            return
        }
        apiKey = key
    }

    private func save(_ key: String) {
        let dir = fileURL.deletingLastPathComponent()
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let payload = ["apiKey": key]
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

/// AI 提交信息生成错误
public enum CommitMessageError: LocalizedError, Equatable {
    case missingConfiguration(String)
    case invalidBaseURL(String)
    case httpError(Int, String)
    case cliFailed(String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .missingConfiguration(let detail):
            return detail
        case .invalidBaseURL(let url):
            return "API Base URL 无效：\(url)"
        case .httpError(let code, let detail):
            return detail.isEmpty ? "接口请求失败（HTTP \(code)）" : "接口请求失败（HTTP \(code)）：\(detail)"
        case .cliFailed(let detail):
            return "CLI 生成失败：\(detail)"
        case .emptyResponse:
            return "模型未返回有效的提交信息。"
        }
    }
}

/// 双模式 AI 提交信息生成器（OpenAI 兼容 HTTP + 自定义本地 CLI）
public enum CommitMessageGenerator {
    // MARK: - 纯辅助函数

    /// 规范化 OpenAI 兼容 `/chat/completions` 请求地址
    nonisolated public static func chatCompletionsURL(from baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if !trimmed.hasSuffix("/chat/completions") {
            trimmed += "/chat/completions"
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url
    }

    /// 清洗模型输出：剥离 `<think>...</think>` 与首尾代码块围栏
    nonisolated public static func cleanGeneratedMessage(_ raw: String) -> String {
        var text = raw.replacingOccurrences(
            of: #"<think>[\s\S]*?</think>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if text.hasPrefix("```") {
            var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
            if !lines.isEmpty && lines[0].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                lines.removeFirst()
            }
            if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                lines.removeLast()
            }
            text = lines.joined(separator: "\n")
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 构建中文 Conventional Commits 提示词
    nonisolated public static func buildPrompt(
        diff: String,
        kind: VCSKind,
        branch: String?
    ) -> (system: String, user: String) {
        let system = """
        你是一个资深软件工程师，擅长撰写精准简洁的中文代码提交信息。
        请严格遵循 Conventional Commits 格式：
        - 首行格式：<type>(<scope>): <简明中文摘要>（scope 可选；首行不超过 50 字）
        - type 仅使用：feat、fix、refactor、docs、style、test、chore、perf
        - 如果改动涉及多个要点，空一行后用 "- " 列出最多 4 条简洁说明
        - 只输出提交信息正文，不要包含任何解释、引号或 markdown 代码块围栏
        """
        let vcsLabel = kind == .git ? (branch.map { "Git (\($0))" } ?? "Git") : "SVN"
        let user = "版本控制：\(vcsLabel)\n请根据以下变更内容生成提交信息：\n\n\(diff)"
        return (system, user)
    }

    // MARK: - 生成入口

    /// 调用 OpenAI 兼容 HTTP 接口生成提交信息
    public static func generateWithOpenAI(
        baseURL: String,
        apiKey: String,
        model: String,
        diff: String,
        kind: VCSKind,
        branch: String?
    ) async throws -> String {
        guard !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CommitMessageError.missingConfiguration("请先配置 API Base URL。")
        }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else {
            throw CommitMessageError.missingConfiguration("请先配置模型名称。")
        }
        guard let url = chatCompletionsURL(from: baseURL) else {
            throw CommitMessageError.invalidBaseURL(baseURL)
        }

        let prompt = buildPrompt(diff: diff, kind: kind, branch: branch)
        let payload: [String: Any] = [
            "model": cleanModel,
            "messages": [
                ["role": "system", "content": prompt.system],
                ["role": "user", "content": prompt.user],
            ],
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CommitMessageError.httpError(0, "未收到有效 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let errDetail = extractErrorMessage(from: data)
            throw CommitMessageError.httpError(http.statusCode, errDetail)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw CommitMessageError.emptyResponse
        }

        let cleaned = cleanGeneratedMessage(content)
        guard !cleaned.isEmpty else {
            throw CommitMessageError.emptyResponse
        }
        return cleaned
    }

    /// 轻量测试 OpenAI 兼容 HTTP 接口连通性与鉴权
    public static func testOpenAI(
        baseURL: String,
        apiKey: String,
        model: String
    ) async throws -> String {
        guard !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CommitMessageError.missingConfiguration("请先配置 API Base URL。")
        }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else {
            throw CommitMessageError.missingConfiguration("请先配置模型名称。")
        }
        guard let url = chatCompletionsURL(from: baseURL) else {
            throw CommitMessageError.invalidBaseURL(baseURL)
        }

        let payload: [String: Any] = [
            "model": cleanModel,
            "messages": [
                ["role": "user", "content": "Reply with OK"],
            ],
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CommitMessageError.httpError(0, "未收到有效 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            let errDetail = extractErrorMessage(from: data)
            throw CommitMessageError.httpError(http.statusCode, errDetail)
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw CommitMessageError.emptyResponse
        }

        let rawContent = (message["content"] as? String)
            ?? (message["reasoning_content"] as? String)
            ?? ""
        let cleaned = cleanGeneratedMessage(rawContent)
        guard !cleaned.isEmpty else {
            throw CommitMessageError.emptyResponse
        }
        return cleaned
    }

    /// 轻量测试自定义本地 CLI 命令可用性
    public static func testCLI(command: String) async throws -> String {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCommand.isEmpty else {
            throw CommitMessageError.missingConfiguration("请先配置本地 CLI 命令。")
        }

        let resolved = resolveCLICommand(
            template: trimmedCommand,
            fullPrompt: "请仅回复 OK，不要包含其他内容。",
            diffOnly: "+ test"
        )

        return try await Task.detached(priority: .utility) {
            guard let result = DirectoryVCSProbe.runProcess(
                executable: "/bin/zsh",
                arguments: ["-lc", resolved.command],
                stdinData: resolved.stdinData,
                currentDirectory: nil,
                timeoutSeconds: 30
            ) else {
                throw CommitMessageError.cliFailed("命令执行超时或无法启动。")
            }

            guard result.exitCode == 0 else {
                let errText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw CommitMessageError.cliFailed(errText.isEmpty ? "退出码 \(result.exitCode)" : errText)
            }

            let cleaned = cleanGeneratedMessage(result.stdout)
            guard !cleaned.isEmpty else {
                throw CommitMessageError.emptyResponse
            }
            return cleaned
        }.value
    }

    /// POSIX 单引号安全转义
    nonisolated public static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 解析本地 CLI 命令模板：
    /// - 含 `{{prompt}}` / `{{diff}}` 占位符时替换为单引号转义后的参数值，不再重复传入 stdin
    /// - 不含占位符时保持命令原样，并通过 stdin 传入完整提示词与 diff
    nonisolated public static func resolveCLICommand(
        template: String,
        fullPrompt: String,
        diffOnly: String
    ) -> (command: String, stdinData: Data?) {
        let hasPrompt = template.contains("{{prompt}}")
        let hasDiff = template.contains("{{diff}}")
        guard hasPrompt || hasDiff else {
            return (template, fullPrompt.data(using: .utf8))
        }
        var resolved = template
        if hasPrompt {
            resolved = resolved.replacingOccurrences(of: "{{prompt}}", with: shellSingleQuote(fullPrompt))
        }
        if hasDiff {
            resolved = resolved.replacingOccurrences(of: "{{diff}}", with: shellSingleQuote(diffOnly))
        }
        return (resolved, nil)
    }

    /// 调用自定义本地 CLI 命令生成提交信息
    public static func generateWithCLI(
        command: String,
        diff: String,
        kind: VCSKind,
        branch: String?,
        workingDirectory: String? = nil
    ) async throws -> String {
        let trimmedCommand = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCommand.isEmpty else {
            throw CommitMessageError.missingConfiguration("请先配置本地 CLI 命令。")
        }

        let prompt = buildPrompt(diff: diff, kind: kind, branch: branch)
        let inputText = prompt.system + "\n\n" + prompt.user
        let resolved = resolveCLICommand(template: trimmedCommand, fullPrompt: inputText, diffOnly: diff)

        return try await Task.detached(priority: .utility) {
            guard let result = DirectoryVCSProbe.runProcess(
                executable: "/bin/zsh",
                arguments: ["-lc", resolved.command],
                stdinData: resolved.stdinData,
                currentDirectory: workingDirectory,
                timeoutSeconds: 60
            ) else {
                throw CommitMessageError.cliFailed("命令执行超时或无法启动。")
            }

            guard result.exitCode == 0 else {
                let errText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw CommitMessageError.cliFailed(errText.isEmpty ? "退出码 \(result.exitCode)" : errText)
            }

            let cleaned = cleanGeneratedMessage(result.stdout)
            guard !cleaned.isEmpty else {
                throw CommitMessageError.emptyResponse
            }
            return cleaned
        }.value
    }

    private static func extractErrorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errorObj = json["error"] as? [String: Any],
               let msg = errorObj["message"] as? String {
                return msg
            }
            if let msg = json["message"] as? String {
                return msg
            }
        }
        return String(data: data.prefix(240), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
