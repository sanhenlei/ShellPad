import MarkdownUI
import SwiftUI

// MARK: - 轻量代码高亮（零依赖，注释/字符串/数字/关键字四级着色）

enum NoteCodeTokenKind: Equatable {
    case plain, comment, string, number, keyword
}

enum NoteCodeTokenizer {
    private struct CompiledRule {
        let regex: NSRegularExpression
        let kinds: [NoteCodeTokenKind]
    }

    private static var ruleCache: [String: CompiledRule] = [:]
    private static let cacheLock = NSLock()

    private static func compiledRule(for lang: String) -> CompiledRule? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached = ruleCache[lang] {
            return cached
        }

        // # 注释系（shell/python/yaml…）与 // 注释系（C 家族）分开，避免误伤 swift 的 #if
        let shellLike = ["bash", "sh", "shell", "zsh", "console", "py", "python", "ruby", "perl", "yaml", "toml", "ini", "conf", "r"]
        let cLike = ["swift", "c", "cpp", "objc", "java", "js", "javascript", "ts", "typescript", "go", "rust", "kotlin", "scala", "dart", "php"]
        let commentPattern: String
        if shellLike.contains(lang) {
            commentPattern = "#[^\\n]*"
        } else if cLike.contains(lang) {
            commentPattern = "//[^\\n]*|/\\*[\\s\\S]*?\\*/"
        } else {
            commentPattern = ""
        }

        let keywords: Set<String>
        if shellLike.contains(lang) {
            keywords = [
                "if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "in", "function", "select", "time",
                "return", "exit", "export", "local", "readonly", "shift", "break", "continue", "trap", "true", "false",
            ]
        } else if lang == "swift" {
            keywords = [
                "associatedtype", "class", "deinit", "enum", "extension", "func", "import", "init", "inout", "internal", "let", "operator",
                "private", "protocol", "public", "static", "struct", "subscript", "typealias", "var", "break", "case", "continue",
                "default", "defer", "do", "else", "fallthrough", "for", "guard", "if", "in", "repeat", "return", "switch", "where",
                "while", "as", "any", "catch", "is", "nil", "rethrows", "super", "self", "throw", "throws", "try", "await", "async",
                "true", "false", "some", "each",
            ]
        } else if lang == "py" || lang == "python" {
            keywords = [
                "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif", "else", "except", "False",
                "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "None", "nonlocal", "not", "or", "pass",
                "raise", "return", "True", "try", "while", "with", "yield", "self", "print",
            ]
        } else {
            keywords = ["true", "false", "null", "nil", "True", "False", "None"]
        }

        let stringPattern = "\"\"\"[\\s\\S]*?\"\"\"|\"(?:[^\"\\\\\\n]|\\\\.)*\"|'(?:[^'\\\\\\n]|\\\\.)*'|`[^`\\n]*`"
        let numberPattern = "\\b(?:0[xX][0-9a-fA-F]+|\\d+(?:\\.\\d+)?)\\b"
        let keywordPattern = "\\b(?:\(keywords.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")))\\b"
        // 每类 token 包一层捕获组，供匹配后按组序号取 kind
        var parts: [String] = []
        var kinds: [NoteCodeTokenKind] = []
        if !commentPattern.isEmpty {
            parts.append("(\(commentPattern))")
            kinds.append(.comment)
        }
        parts.append("(\(stringPattern))")
        kinds.append(.string)
        parts.append("(\(numberPattern))")
        kinds.append(.number)
        parts.append("(\(keywordPattern))")
        kinds.append(.keyword)
        let pattern = parts.joined(separator: "|")
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let compiled = CompiledRule(regex: regex, kinds: kinds)
        ruleCache[lang] = compiled
        return compiled
    }

    /// 分词：按 注释 > 字符串 > 数字 > 关键字 顺序单趟正则扫描，先匹配先得
    static func tokens(in code: String, language: String?) -> [(text: String, kind: NoteCodeTokenKind)] {
        let lang = (language ?? "").lowercased()
        guard let rule = compiledRule(for: lang) else { return [(code, .plain)] }

        let ns = code as NSString
        var result: [(text: String, kind: NoteCodeTokenKind)] = []
        var cursor = 0
        for match in rule.regex.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor {
                result.append((ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), .plain))
            }
            let kind = rule.kinds.enumerated().first { match.range(at: $0.offset + 1).location != NSNotFound }?.element ?? .plain
            result.append((ns.substring(with: match.range), kind))
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result.append((ns.substring(from: cursor), .plain))
        }
        return result
    }
}

/// MarkdownUI 高亮器适配：token 着色为 Text
struct NoteCodeHighlighter: CodeSyntaxHighlighter {
    /// 同一代码块的着色结果缓存：避免重绘时重跑分词与拼接
    private final class TextBox: NSObject {
        let text: Text
        init(_ text: Text) { self.text = text }
    }

    private static let cache: NSCache<NSString, TextBox> = {
        let c = NSCache<NSString, TextBox>()
        c.countLimit = 256
        return c
    }()

    func highlightCode(_ code: String, language: String?) -> Text {
        let key = "\(language ?? "")\n\(code)" as NSString
        if let cached = Self.cache.object(forKey: key) { return cached.text }
        let colors: [NoteCodeTokenKind: Color] = [
            .comment: .secondary, .string: .orange, .number: .teal, .keyword: .purple,
        ]
        let text = NoteCodeTokenizer.tokens(in: code, language: language).reduce(Text("")) { partial, token in
            guard let color = colors[token.kind] else { return partial + Text(token.text) }
            var attributed = AttributedString(token.text)
            attributed.foregroundColor = color
            return partial + Text(attributed)
        }
        Self.cache.setObject(TextBox(text), forKey: key)
        return text
    }
}

// MARK: - 代码块容器：顶部语言栏 + 优雅内滚 + 复制按钮

/// 高度预判选分支：短代码自然高度，长代码进入横向可滚容器（不再锁死 280pt 垂直高度，由外层预览 ScrollView 统一纵向滚动，避免双层纵向滚动条打架）
/// （不用 ViewThatFits：它对长文本双分支双份排版，实测每帧布局成本约 40 倍，曾导致 sheet 呈现卡死）
private struct NoteCodeBlock: View {
    let configuration: CodeBlockConfiguration
    @State private var copied = false
    @State private var copyHovered = false

    private var languageLabel: String {
        let raw = (configuration.language ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "text" : raw.lowercased()
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(PadStyle.secondary.opacity(0.75))
            Text(languageLabel)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(PadStyle.secondary)
            Spacer()
            copyButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.10))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(PadStyle.border.opacity(0.45))
                .frame(height: 0.75)
        }
    }

    private var codeBody: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            configuration.label
                .relativeLineSpacing(.em(0.25))
                .markdownTextStyle {
                    FontFamilyVariant(.monospaced)
                    FontSize(.em(0.86))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            codeBody
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.65))
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(PadStyle.border.opacity(0.6), lineWidth: 0.75)
        )
        .markdownMargin(top: 4, bottom: 14)
    }

    private var copyButton: some View {
        Button {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(configuration.content, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(copied ? "已复制" : "复制")
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(copied ? PadStyle.success : (copyHovered ? PadStyle.primary : PadStyle.secondary))
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(copied ? PadStyle.success.opacity(0.12) : (copyHovered ? PadStyle.primary.opacity(0.08) : Color.clear))
            )
        }
        .buttonStyle(.plain)
        .onHover { copyHovered = $0 }
        .help("复制代码")
    }
}

// MARK: - 笔记预览主题

extension Theme {
    /// 笔记预览主题：GitHub 基础上替换代码块（限高滚动 + 复制按钮；着色由 NoteCodeHighlighter 注入）
    static let notePreview: Theme = .gitHub.codeBlock { configuration in
        NoteCodeBlock(configuration: configuration)
    }
}
