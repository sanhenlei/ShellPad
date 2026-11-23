import MarkdownUI
import SwiftUI

// MARK: - 轻量代码高亮（零依赖，注释/字符串/数字/关键字四级着色）

enum NoteCodeTokenKind: Equatable {
    case plain, comment, string, number, keyword
}

enum NoteCodeTokenizer {
    /// 分词：按 注释 > 字符串 > 数字 > 关键字 顺序单趟正则扫描，先匹配先得
    static func tokens(in code: String, language: String?) -> [(text: String, kind: NoteCodeTokenKind)] {
        let lang = (language ?? "").lowercased()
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
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [(code, .plain)] }

        let ns = code as NSString
        var result: [(text: String, kind: NoteCodeTokenKind)] = []
        var cursor = 0
        for match in regex.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor {
                result.append((ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), .plain))
            }
            let kind = kinds.enumerated().first { match.range(at: $0.offset + 1).location != NSNotFound }?.element ?? .plain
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
    func highlightCode(_ code: String, language: String?) -> Text {
        let colors: [NoteCodeTokenKind: Color] = [
            .comment: .secondary, .string: .orange, .number: .teal, .keyword: .purple,
        ]
        return NoteCodeTokenizer.tokens(in: code, language: language).reduce(Text("")) { partial, token in
            guard let color = colors[token.kind] else { return partial + Text(token.text) }
            var attributed = AttributedString(token.text)
            attributed.foregroundColor = color
            return partial + Text(attributed)
        }
    }
}

// MARK: - 代码块容器：最大高度限制 + 内部滚动 + 复制按钮

/// ViewThatFits 让短代码保持自然高度，超高代码进入 ≤280pt 的内部滚动
private struct NoteCodeBlock: View {
    let configuration: CodeBlockConfiguration
    @State private var copied = false

    private var content: some View {
        configuration.label
            .relativeLineSpacing(.em(0.2))
            .markdownTextStyle {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.85))
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView([.horizontal, .vertical]) {
                content.fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 280)
        }
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(.quaternary.opacity(0.3))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(.separator.opacity(0.5))
        )
        .overlay(alignment: .topTrailing) { copyButton.padding(6) }
        .markdownMargin(top: 0, bottom: 16)
    }

    private var copyButton: some View {
        Button {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(configuration.content, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 10))
                .padding(5)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(copied ? Color.green : Color.secondary)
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
