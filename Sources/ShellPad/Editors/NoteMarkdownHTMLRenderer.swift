import cmark_gfm
import cmark_gfm_extensions
import Foundation

/// 离线 GFM Markdown → HTML 渲染器：
/// 使用 cmark-gfm + GFM 扩展解析并安全转义 HTML，
/// 并复用 NoteCodeTokenizer 为代码块注入语法高亮与一键复制按钮。
enum NoteMarkdownHTMLRenderer {
    private static let codeBlockRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"<pre><code(?:\s+class="language-([^"]*)")?>([\s\S]*?)</code></pre>"#,
        options: []
    )

    static func renderBodyHTML(markdown: String) -> String {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else {
            return escapeHTML(markdown)
        }
        defer { cmark_parser_free(parser) }

        for extName in ["table", "strikethrough", "autolink", "tasklist", "tagfilter"] {
            if let ext = cmark_find_syntax_extension(extName) {
                cmark_parser_attach_syntax_extension(parser, ext)
            }
        }

        let utf8 = Array(markdown.utf8)
        utf8.withUnsafeBytes { rawBuffer in
            if let base = rawBuffer.bindMemory(to: Int8.self).baseAddress {
                cmark_parser_feed(parser, base, rawBuffer.count)
            }
        }

        guard let document = cmark_parser_finish(parser) else {
            return ""
        }
        defer { cmark_node_free(document) }

        let extensions = cmark_parser_get_syntax_extensions(parser)
        guard let rawCString = cmark_render_html(document, CMARK_OPT_DEFAULT, extensions) else {
            return ""
        }
        defer { free(rawCString) }

        let html = String(cString: rawCString)
        return decorateCodeBlocks(in: html)
    }

    static func renderDocumentHTML(bodyHTML: String) -> String {
        """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
        :root {
            color-scheme: light dark;
            --fg: #1f2328;
            --fg-muted: #656d76;
            --bg: transparent;
            --card-bg: rgba(127, 127, 127, 0.08);
            --header-bg: rgba(127, 127, 127, 0.12);
            --border: rgba(127, 127, 127, 0.28);
            --inline-code-bg: rgba(175, 184, 193, 0.22);
            --link: #0969da;
            --quote-border: #d0d7de;
            --tok-comment: #6e7781;
            --tok-string: #cf5b16;
            --tok-number: #057a7a;
            --tok-keyword: #8250df;
            --selection-bg: rgba(9, 105, 218, 0.22);
        }
        @media (prefers-color-scheme: dark) {
            :root {
                --fg: #e6edf3;
                --fg-muted: #8b949e;
                --card-bg: rgba(255, 255, 255, 0.05);
                --header-bg: rgba(255, 255, 255, 0.08);
                --border: rgba(255, 255, 255, 0.16);
                --inline-code-bg: rgba(110, 118, 129, 0.35);
                --link: #58a6ff;
                --quote-border: #3b434b;
                --tok-comment: #8b949e;
                --tok-string: #ffa657;
                --tok-number: #56d4dd;
                --tok-keyword: #d2a8ff;
                --selection-bg: rgba(88, 166, 255, 0.28);
            }
        }
        * {
            box-sizing: border-box;
        }
        html, body {
            margin: 0;
            padding: 0;
            background: var(--bg);
            color: var(--fg);
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Helvetica Neue", sans-serif;
            font-size: 13.5px;
            line-height: 1.65;
            -webkit-font-smoothing: antialiased;
            user-select: text;
            -webkit-user-select: text;
            cursor: text;
        }
        ::selection {
            background: var(--selection-bg);
        }
        #content {
            padding: 16px 18px 28px 18px;
            word-wrap: break-word;
            overflow-wrap: anywhere;
        }
        #content > :first-child {
            margin-top: 0;
        }
        h1, h2, h3, h4, h5, h6 {
            margin: 1.15em 0 0.55em;
            font-weight: 600;
            line-height: 1.3;
        }
        h1 { font-size: 1.55em; padding-bottom: 0.28em; border-bottom: 1px solid var(--border); }
        h2 { font-size: 1.3em; padding-bottom: 0.22em; border-bottom: 1px solid var(--border); }
        h3 { font-size: 1.12em; }
        h4 { font-size: 1.0em; }
        p { margin: 0 0 0.8em; }
        a { color: var(--link); text-decoration: none; }
        a:hover { text-decoration: underline; }
        ul, ol { margin: 0 0 0.85em; padding-left: 1.6em; }
        li + li { margin-top: 0.25em; }
        li > input[type="checkbox"] {
            margin: 0 0.45em 0 -1.25em;
            vertical-align: middle;
        }
        blockquote {
            margin: 0 0 0.9em;
            padding: 0.2em 0 0.2em 0.95em;
            color: var(--fg-muted);
            border-left: 3px solid var(--quote-border);
        }
        blockquote > :last-child { margin-bottom: 0; }
        hr {
            border: 0;
            border-top: 1px solid var(--border);
            margin: 1.1em 0;
        }
        code {
            font-family: "SF Mono", ui-monospace, Menlo, Monaco, monospace;
            font-size: 0.88em;
            background: var(--inline-code-bg);
            padding: 0.14em 0.38em;
            border-radius: 4px;
        }
        table {
            border-collapse: collapse;
            width: 100%;
            margin: 0 0 0.95em;
            font-size: 0.94em;
            display: block;
            overflow-x: auto;
        }
        th, td {
            border: 1px solid var(--border);
            padding: 6px 10px;
            text-align: left;
        }
        th {
            background: var(--card-bg);
            font-weight: 600;
        }
        img {
            max-width: 100%;
            border-radius: 6px;
        }
        .code-card {
            margin: 0.35em 0 1em;
            border: 1px solid var(--border);
            border-radius: 8px;
            background: var(--card-bg);
            overflow: hidden;
        }
        .code-header {
            display: flex;
            align-items: center;
            justify-content: space-between;
            padding: 5px 11px;
            background: var(--header-bg);
            border-bottom: 1px solid var(--border);
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 11px;
            color: var(--fg-muted);
            user-select: none;
            -webkit-user-select: none;
            cursor: default;
        }
        .code-lang {
            font-weight: 600;
            text-transform: lowercase;
        }
        .code-copy-btn {
            appearance: none;
            border: 1px solid var(--border);
            background: transparent;
            color: var(--fg-muted);
            border-radius: 5px;
            padding: 2px 8px;
            font-size: 10.5px;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
            cursor: pointer;
        }
        .code-copy-btn:hover {
            color: var(--fg);
            background: var(--inline-code-bg);
        }
        .code-card pre {
            margin: 0;
            padding: 11px 13px;
            overflow-x: auto;
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 12px;
            line-height: 1.5;
            user-select: text;
            -webkit-user-select: text;
        }
        .code-card pre code {
            background: transparent;
            padding: 0;
            border-radius: 0;
            font-size: inherit;
        }
        .tok-comment { color: var(--tok-comment); }
        .tok-string { color: var(--tok-string); }
        .tok-number { color: var(--tok-number); }
        .tok-keyword { color: var(--tok-keyword); }
        </style>
        </head>
        <body>
        <main id="content">\(bodyHTML)</main>
        <script>
        window.__setContent = function(html, resetScroll) {
            var el = document.getElementById('content');
            if (el) {
                el.innerHTML = html;
            }
            if (resetScroll) {
                window.scrollTo(0, 0);
            }
        };
        document.addEventListener('click', function(event) {
            var btn = event.target.closest('.code-copy-btn');
            if (!btn) return;
            var card = btn.closest('.code-card');
            var codeEl = card ? card.querySelector('pre code') : null;
            if (!codeEl) return;
            var text = codeEl.textContent || '';
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.copyCode) {
                window.webkit.messageHandlers.copyCode.postMessage(text);
            }
            btn.textContent = '已复制';
            setTimeout(function() { btn.textContent = '复制'; }, 1200);
        });
        </script>
        </body>
        </html>
        """
    }

    // MARK: - 代码块装饰与转义

    private static func decorateCodeBlocks(in html: String) -> String {
        guard let regex = codeBlockRegex else { return html }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }

        var output = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                output.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            }
            let rawLang: String? = match.range(at: 1).location != NSNotFound
                ? decodeHTMLEntities(ns.substring(with: match.range(at: 1))).trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
            let langLabel = (rawLang?.isEmpty == false) ? rawLang!.lowercased() : "text"
            let rawCodeHTML = ns.substring(with: match.range(at: 2))
            let decodedCode = decodeHTMLEntities(rawCodeHTML)

            let highlightedCodeHTML = NoteCodeTokenizer.tokens(in: decodedCode, language: rawLang)
                .map { token -> String in
                    let escaped = escapeHTML(token.text)
                    switch token.kind {
                    case .plain: return escaped
                    case .comment: return "<span class=\"tok-comment\">\(escaped)</span>"
                    case .string: return "<span class=\"tok-string\">\(escaped)</span>"
                    case .number: return "<span class=\"tok-number\">\(escaped)</span>"
                    case .keyword: return "<span class=\"tok-keyword\">\(escaped)</span>"
                    }
                }
                .joined()

            output.append(
                """
                <div class="code-card"><div class="code-header"><span class="code-lang">\(escapeHTML(langLabel))</span><button type="button" class="code-copy-btn">复制</button></div><pre><code>\(highlightedCodeHTML)</code></pre></div>
                """
            )
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            output.append(ns.substring(from: cursor))
        }
        return output
    }

    static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
