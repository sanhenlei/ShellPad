import XCTest
@testable import ShellPad

/// 笔记预览轻量代码高亮的分词回归测试
final class NoteCodeHighlighterTests: XCTestCase {

    func testSwiftTokens() {
        let tokens = NoteCodeTokenizer.tokens(in: "let x = 42 // init", language: "swift")
        XCTAssertEqual(tokens.map(\.kind),
                       [.keyword, .plain, .number, .plain, .comment])
        XCTAssertEqual(tokens[0].text, "let")
        XCTAssertEqual(tokens[2].text, "42")
        XCTAssertEqual(tokens[4].text, "// init", "swift 的 // 注释整段着色，不把 init 当关键字")
    }

    func testBashTokens() {
        let tokens = NoteCodeTokenizer.tokens(in: "for f in *.txt; do\n  echo \"$f\" # done 循环\n", language: "bash")
        XCTAssertEqual(tokens[0].text, "for")
        XCTAssertEqual(tokens[0].kind, .keyword)
        XCTAssertTrue(tokens.contains(where: { $0.kind == .string && $0.text == "\"$f\"" }))
        XCTAssertTrue(tokens.contains(where: { $0.kind == .comment && $0.text.contains("done 循环") }),
                      "# 注释里的 done 不再按关键字处理")
    }

    func testUnknownLanguageKeepsCommonLiterals() {
        let tokens = NoteCodeTokenizer.tokens(in: "value = true # x", language: nil)
        XCTAssertEqual(tokens[0].text, "value = ")
        XCTAssertEqual(tokens[0].kind, .plain)
        XCTAssertEqual(tokens[1].text, "true")
        XCTAssertEqual(tokens[1].kind, .keyword)
        XCTAssertEqual(tokens[2].text, " # x")
        XCTAssertEqual(tokens[2].kind, .plain, "未知语言不用 # 注释规则")
    }

    func testMultilineSwiftString() {
        let tokens = NoteCodeTokenizer.tokens(in: "let s = \"\"\"\nline1\nline2\n\"\"\"", language: "swift")
        XCTAssertEqual(tokens.last?.kind, .string, "三引号多行字符串整体作为一个 token")
    }

    func testHexNumber() {
        let tokens = NoteCodeTokenizer.tokens(in: "let mask = 0xFF", language: "swift")
        XCTAssertTrue(tokens.contains(where: { $0.kind == .number && $0.text == "0xFF" }))
    }
}
