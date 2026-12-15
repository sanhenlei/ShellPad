import AppKit
import SwiftUI
import WebKit

/// 离线 Markdown 富文本预览视图（基于 WKWebView）：
/// 支持鼠标跨段落/跨代码块任意拖选文本复制，并在编辑弹窗实时输入时保持滚动位置不闪烁。
struct NoteMarkdownPreviewView: NSViewRepresentable {
    let markdown: String
    var documentID: String = ""

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        let scriptProxy = WeakScriptMessageHandler(target: context.coordinator)
        contentController.add(scriptProxy, name: Coordinator.copyHandlerName)

        let config = WKWebViewConfiguration()
        config.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator

        let coordinator = context.coordinator
        coordinator.webView = webView
        coordinator.lastMarkdown = markdown
        coordinator.lastDocumentID = documentID

        let bodyHTML = NoteMarkdownHTMLRenderer.renderBodyHTML(markdown: markdown)
        let fullHTML = NoteMarkdownHTMLRenderer.renderDocumentHTML(bodyHTML: bodyHTML)
        webView.loadHTMLString(fullHTML, baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        let docChanged = coordinator.lastDocumentID != documentID
        let contentChanged = coordinator.lastMarkdown != markdown
        guard docChanged || contentChanged else { return }

        coordinator.lastDocumentID = documentID
        coordinator.lastMarkdown = markdown

        let bodyHTML = NoteMarkdownHTMLRenderer.renderBodyHTML(markdown: markdown)
        coordinator.applyBodyHTML(bodyHTML, resetScroll: docChanged)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Coordinator.copyHandlerName)
        webView.navigationDelegate = nil
    }

    // MARK: - 协调器

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let copyHandlerName = "copyCode"

        weak var webView: WKWebView?
        var lastMarkdown: String = ""
        var lastDocumentID: String = ""

        private var isLoaded = false
        private var pendingUpdate: (bodyHTML: String, resetScroll: Bool)?

        func applyBodyHTML(_ bodyHTML: String, resetScroll: Bool) {
            guard isLoaded, let webView else {
                pendingUpdate = (bodyHTML, resetScroll)
                return
            }
            evaluateUpdate(on: webView, bodyHTML: bodyHTML, resetScroll: resetScroll)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoaded = true
            if let pending = pendingUpdate {
                pendingUpdate = nil
                evaluateUpdate(on: webView, bodyHTML: pending.bodyHTML, resetScroll: pending.resetScroll)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .other {
                decisionHandler(.allow)
                return
            }
            if let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" || scheme == "mailto" {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == Self.copyHandlerName,
                  let code = message.body as? String else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(code, forType: .string)
        }

        private func evaluateUpdate(on webView: WKWebView, bodyHTML: String, resetScroll: Bool) {
            guard let jsonData = try? JSONSerialization.data(withJSONObject: [bodyHTML], options: []),
                  let jsonArrayString = String(data: jsonData, encoding: .utf8),
                  jsonArrayString.count >= 2 else {
                return
            }
            // 取 JSON 数组内部单个字符串字面量，安全转义所有换行/引号/反斜杠
            let innerStart = jsonArrayString.index(after: jsonArrayString.startIndex)
            let innerEnd = jsonArrayString.index(before: jsonArrayString.endIndex)
            let escapedHTML = String(jsonArrayString[innerStart..<innerEnd])
            let script = "window.__setContent(\(escapedHTML), \(resetScroll ? "true" : "false"));"
            webView.evaluateJavaScript(script, completionHandler: nil)
        }
    }

    /// 弱引用转发代理，避免 WKUserContentController 强持有 Coordinator 造成内存泄漏
    private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?

        init(target: WKScriptMessageHandler) {
            self.target = target
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(userContentController, didReceive: message)
        }
    }
}
