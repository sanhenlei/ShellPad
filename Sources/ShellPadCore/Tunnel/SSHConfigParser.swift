import Foundation

/// 解析自 `~/.ssh/config` 的单条 Host 配置记录
public struct SSHConfigHost: Identifiable, Sendable, Equatable, Hashable {
    public let id: UUID
    public let hostPattern: String
    public let hostName: String
    public let user: String
    public let port: Int
    public let identityFile: String?
    public let certificateFile: String?
    public let forwardAgent: Bool
    public let compression: Bool
    public let proxyCommand: String?
    public let proxyJump: [String]

    public init(
        id: UUID = UUID(),
        hostPattern: String,
        hostName: String,
        user: String,
        port: Int = 22,
        identityFile: String? = nil,
        certificateFile: String? = nil,
        forwardAgent: Bool = false,
        compression: Bool = false,
        proxyCommand: String? = nil,
        proxyJump: [String] = []
    ) {
        self.id = id
        self.hostPattern = hostPattern
        self.hostName = hostName
        self.user = user
        self.port = port
        self.identityFile = identityFile
        self.certificateFile = certificateFile
        self.forwardAgent = forwardAgent
        self.compression = compression
        self.proxyCommand = proxyCommand
        self.proxyJump = proxyJump
    }
}

/// 标准 OpenSSH 配置文件（`~/.ssh/config`）解析器
public enum SSHConfigParser {
    public static let standardConfigURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh", isDirectory: true)
            .appendingPathComponent("config")
    }()

    /// 读取并解析本机默认的 `~/.ssh/config`
    public static func parseDefaultConfig(at url: URL = standardConfigURL) -> [SSHConfigHost] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        return parse(content: content)
    }

    /// 解析 OpenSSH config 文本内容（遵循首值优先、Match 块隔离、通配符过滤）
    public static func parse(content: String) -> [SSHConfigHost] {
        var results: [SSHConfigHost] = []
        let lines = content.components(separatedBy: .newlines)

        var currentHostPatterns: [String] = []
        var currentHostName = ""
        var currentUser = ""
        var currentPort = 22
        var currentIdentityFile: String? = nil
        var currentCertificateFile: String? = nil
        var currentForwardAgent: Bool? = nil
        var currentCompression: Bool? = nil
        var currentProxyCommand: String? = nil
        var currentProxyJump: [String] = []
        var portWasSet = false
        var insideMatchBlock = false

        func flushCurrent() {
            guard !currentHostPatterns.isEmpty else { return }
            for pattern in currentHostPatterns {
                let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed == "*" || trimmed.contains("*") || trimmed.contains("?") || trimmed.hasPrefix("!") {
                    continue
                }
                let targetHost = currentHostName.isEmpty ? trimmed : currentHostName
                results.append(SSHConfigHost(
                    hostPattern: trimmed,
                    hostName: targetHost,
                    user: currentUser,
                    port: currentPort,
                    identityFile: currentIdentityFile,
                    certificateFile: currentCertificateFile,
                    forwardAgent: currentForwardAgent ?? false,
                    compression: currentCompression ?? false,
                    proxyCommand: currentProxyCommand,
                    proxyJump: currentProxyJump
                ))
            }
            currentHostPatterns = []
            currentHostName = ""
            currentUser = ""
            currentPort = 22
            currentIdentityFile = nil
            currentCertificateFile = nil
            currentForwardAgent = nil
            currentCompression = nil
            currentProxyCommand = nil
            currentProxyJump = []
            portWasSet = false
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }

            let directive: String
            let rawValue: String

            if let eqIndex = line.firstIndex(of: "="),
               line[..<eqIndex].trimmingCharacters(in: .whitespaces).allSatisfy({ !$0.isWhitespace }) {
                directive = line[..<eqIndex].trimmingCharacters(in: .whitespaces).lowercased()
                rawValue = line[line.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
            } else if let spaceIndex = line.firstIndex(where: { $0.isWhitespace }) {
                directive = line[..<spaceIndex].trimmingCharacters(in: .whitespaces).lowercased()
                rawValue = line[line.index(after: spaceIndex)...].trimmingCharacters(in: .whitespaces)
            } else {
                directive = line.lowercased()
                rawValue = ""
            }

            guard !directive.isEmpty else { continue }

            var cleanValue = rawValue
            if (cleanValue.hasPrefix("\"") && cleanValue.hasSuffix("\"")) ||
               (cleanValue.hasPrefix("'") && cleanValue.hasSuffix("'")) {
                cleanValue = String(cleanValue.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            }

            if directive == "match" {
                flushCurrent()
                insideMatchBlock = true
                continue
            }
            if insideMatchBlock && directive != "host" { continue }

            switch directive {
            case "host":
                flushCurrent()
                insideMatchBlock = false
                currentHostPatterns = tokenizeQuoteAware(rawValue)

            case "hostname":
                if currentHostName.isEmpty { currentHostName = cleanValue }

            case "user":
                if currentUser.isEmpty { currentUser = cleanValue }

            case "port":
                if !portWasSet, let p = Int(cleanValue), p > 0 && p <= 65535 {
                    currentPort = p
                    portWasSet = true
                }

            case "identityfile":
                if currentIdentityFile == nil && !cleanValue.isEmpty {
                    currentIdentityFile = (cleanValue as NSString).expandingTildeInPath
                }

            case "certificatefile":
                if currentCertificateFile == nil && !cleanValue.isEmpty {
                    currentCertificateFile = (cleanValue as NSString).expandingTildeInPath
                }

            case "forwardagent":
                if currentForwardAgent == nil {
                    let lower = cleanValue.lowercased()
                    if ["yes", "true", "1"].contains(lower) {
                        currentForwardAgent = true
                    } else if ["no", "false", "0"].contains(lower) {
                        currentForwardAgent = false
                    }
                }

            case "compression":
                if currentCompression == nil {
                    let lower = cleanValue.lowercased()
                    if ["yes", "true", "1"].contains(lower) {
                        currentCompression = true
                    } else if ["no", "false", "0"].contains(lower) {
                        currentCompression = false
                    }
                }

            case "proxycommand":
                if currentProxyCommand == nil && cleanValue.lowercased() != "none" && !cleanValue.isEmpty {
                    currentProxyCommand = cleanValue
                }

            case "proxyjump":
                if currentProxyJump.isEmpty && cleanValue.lowercased() != "none" && !cleanValue.isEmpty {
                    currentProxyJump = cleanValue
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                }

            default:
                break
            }
        }

        flushCurrent()
        return results
    }

    /// 保留单/双引号内空白的分词工具
    private static func tokenizeQuoteAware(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character? = nil
        var hadTokenChars = false

        for ch in text {
            if let q = quote {
                if ch == q {
                    quote = nil
                } else {
                    current.append(ch)
                }
                hadTokenChars = true
            } else if ch == "\"" || ch == "'" {
                quote = ch
                hadTokenChars = true
            } else if ch.isWhitespace {
                if hadTokenChars {
                    tokens.append(current)
                    current = ""
                    hadTokenChars = false
                }
            } else {
                current.append(ch)
                hadTokenChars = true
            }
        }
        if hadTokenChars {
            tokens.append(current)
        }
        return tokens.filter { !$0.isEmpty }
    }
}
