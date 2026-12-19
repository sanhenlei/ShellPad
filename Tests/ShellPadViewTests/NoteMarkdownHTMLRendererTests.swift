import ShellPadCore
import XCTest
@testable import ShellPad

final class NoteMarkdownHTMLRendererTests: XCTestCase {
    func testRendersGFMElements() {
        let md = """
        # 标题一

        - [x] 已完成
        - [ ] 待办 ~~删除线~~ [链接](https://example.com)

        | 名称 | 状态 |
        | --- | --- |
        | ShellPad | OK |
        """
        let html = NoteMarkdownHTMLRenderer.renderBodyHTML(markdown: md)
        XCTAssertTrue(html.contains("<h1>标题一</h1>"))
        XCTAssertTrue(html.contains("type=\"checkbox\""))
        XCTAssertTrue(html.contains("<del>删除线</del>"))
        XCTAssertTrue(html.contains("<a href=\"https://example.com\">链接</a>"))
        XCTAssertTrue(html.contains("<table>"))
        XCTAssertTrue(html.contains("<td>ShellPad</td>"))
    }

    func testDecoratesCodeBlockWithTokenizerAndCopyButton() {
        let md = """
        ```swift
        let count = 42 // 注释
        ```
        """
        let html = NoteMarkdownHTMLRenderer.renderBodyHTML(markdown: md)
        XCTAssertTrue(html.contains("class=\"code-card\""))
        XCTAssertTrue(html.contains("<span class=\"code-lang\">swift</span>"))
        XCTAssertTrue(html.contains("class=\"code-copy-btn\""))
        XCTAssertTrue(html.contains("class=\"tok-keyword\">let</span>"))
        XCTAssertTrue(html.contains("class=\"tok-number\">42</span>"))
        XCTAssertTrue(html.contains("class=\"tok-comment\">// 注释</span>"))
    }

    func testSanitizesScriptTagAndEnablesTextSelection() {
        let md = """
        普通段落

        <script>alert(1)</script>
        """
        let body = NoteMarkdownHTMLRenderer.renderBodyHTML(markdown: md)
        XCTAssertFalse(body.contains("<script>"))

        let doc = NoteMarkdownHTMLRenderer.renderDocumentHTML(bodyHTML: body)
        XCTAssertTrue(doc.contains("user-select: text"))
        XCTAssertTrue(doc.contains("-webkit-user-select: text"))
    }

    func testDocumentIncludesSelectionCopyButtonAndScript() {
        let doc = NoteMarkdownHTMLRenderer.renderDocumentHTML(bodyHTML: "<p>hello world</p>")
        XCTAssertTrue(doc.contains("id=\"selection-copy-btn\""))
        XCTAssertTrue(doc.contains("window.getSelection()"))
        XCTAssertTrue(doc.contains("selectionchange"))
        XCTAssertTrue(doc.contains("copyCode.postMessage"))
    }

    @MainActor
    func testNotePreviewWidthDefaultsAndClamping() {
        let suiteName = "NotePreviewWidthTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = ShellPadSettings(defaults: defaults)
        XCTAssertEqual(settings.notePreviewWidth, 400)

        settings.notePreviewWidth = 100
        XCTAssertEqual(settings.notePreviewWidth, ShellPadSettings.notePreviewWidthRange.lowerBound)

        settings.notePreviewWidth = 1200
        XCTAssertEqual(settings.notePreviewWidth, ShellPadSettings.notePreviewWidthRange.upperBound)

        settings.notePreviewWidth = 460
        XCTAssertEqual(settings.notePreviewWidth, 460)
    }
}
