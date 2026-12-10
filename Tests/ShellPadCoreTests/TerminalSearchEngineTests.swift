import XCTest
@testable import ShellPadCore

final class TerminalSearchEngineTests: XCTestCase {
    private func makeRow(_ text: String, bufferRow: Int, isWrapped: Bool = false) -> TerminalSearchRow {
        var cells: [TerminalSearchCell] = []
        for ch in text {
            let s = String(ch)
            let isWide = ch.unicodeScalars.contains { scalar in
                scalar.value >= 0x4E00 && scalar.value <= 0x9FFF || scalar.value >= 0x1F300
            }
            if isWide {
                cells.append(TerminalSearchCell(text: s, width: 2))
                cells.append(TerminalSearchCell(text: "", width: 0))
            } else {
                cells.append(TerminalSearchCell(text: s, width: 1))
            }
        }
        return TerminalSearchRow(bufferRow: bufferRow, isWrapped: isWrapped, cells: cells)
    }

    func testCaseInsensitiveAndSensitiveMultipleMatches() {
        let rows = [
            makeRow("error: Error occurred and ERROR again", bufferRow: 0),
            makeRow("ok line", bufferRow: 1),
            makeRow("last error here", bufferRow: 2),
        ]

        let insensitive = TerminalSearchEngine.search(query: "error", in: rows, caseSensitive: false)
        XCTAssertFalse(insensitive.truncated)
        XCTAssertEqual(insensitive.matches.count, 4)
        XCTAssertEqual(
            insensitive.matches.map(\.segments.first),
            [
                TerminalSearchSegment(bufferRow: 0, startCol: 0, colSpan: 5),
                TerminalSearchSegment(bufferRow: 0, startCol: 7, colSpan: 5),
                TerminalSearchSegment(bufferRow: 0, startCol: 26, colSpan: 5),
                TerminalSearchSegment(bufferRow: 2, startCol: 5, colSpan: 5),
            ]
        )

        let sensitive = TerminalSearchEngine.search(query: "Error", in: rows, caseSensitive: true)
        XCTAssertEqual(sensitive.matches.count, 1)
        XCTAssertEqual(sensitive.matches[0].segments, [
            TerminalSearchSegment(bufferRow: 0, startCol: 7, colSpan: 5),
        ])
    }

    func testWideCharactersAndEmojiColumnSpans() {
        // "中文abc😀xyz" -> 中(0..1), 文(2..3), a(4), b(5), c(6), 😀(7..8), x(9), y(10), z(11)
        let rows = [
            makeRow("中文abc😀xyz", bufferRow: 0),
        ]

        let cnOutcome = TerminalSearchEngine.search(query: "中文", in: rows)
        XCTAssertEqual(cnOutcome.matches.count, 1)
        XCTAssertEqual(cnOutcome.matches[0].segments, [
            TerminalSearchSegment(bufferRow: 0, startCol: 0, colSpan: 4),
        ])

        let asciiAfterCn = TerminalSearchEngine.search(query: "abc", in: rows)
        XCTAssertEqual(asciiAfterCn.matches[0].segments, [
            TerminalSearchSegment(bufferRow: 0, startCol: 4, colSpan: 3),
        ])

        let emojiOutcome = TerminalSearchEngine.search(query: "😀xy", in: rows)
        XCTAssertEqual(emojiOutcome.matches[0].segments, [
            TerminalSearchSegment(bufferRow: 0, startCol: 7, colSpan: 4),
        ])
    }

    func testWrappedLinesSplitIntoMultipleSegments() {
        let rows = [
            makeRow("prefix_long", bufferRow: 4, isWrapped: false),
            makeRow("token_end", bufferRow: 5, isWrapped: true),
        ]

        let outcome = TerminalSearchEngine.search(query: "longtoken", in: rows)
        XCTAssertEqual(outcome.matches.count, 1)
        XCTAssertEqual(outcome.matches[0].segments, [
            TerminalSearchSegment(bufferRow: 4, startCol: 7, colSpan: 4),
            TerminalSearchSegment(bufferRow: 5, startCol: 0, colSpan: 5),
        ])
    }

    func testMaxMatchesTruncation() {
        let rows = [makeRow("a a a a a", bufferRow: 0)]
        let outcome = TerminalSearchEngine.search(query: "a", in: rows, maxMatches: 3)
        XCTAssertEqual(outcome.matches.count, 3)
        XCTAssertTrue(outcome.truncated)
    }

    func testInitialNextPreviousAndScrollTargetHelpers() {
        let matches = [
            TerminalSearchMatch(segments: [TerminalSearchSegment(bufferRow: 2, startCol: 0, colSpan: 3)]),
            TerminalSearchMatch(segments: [TerminalSearchSegment(bufferRow: 12, startCol: 1, colSpan: 3)]),
            TerminalSearchMatch(segments: [TerminalSearchSegment(bufferRow: 30, startCol: 2, colSpan: 3)]),
        ]

        XCTAssertEqual(TerminalSearchEngine.initialMatchIndex(in: matches, viewportRowRange: 10..<20), 1)
        XCTAssertEqual(TerminalSearchEngine.initialMatchIndex(in: matches, viewportRowRange: 40..<50), 2)
        XCTAssertNil(TerminalSearchEngine.initialMatchIndex(in: [], viewportRowRange: 0..<10))

        XCTAssertEqual(TerminalSearchEngine.nextMatchIndex(current: 0, count: 3, forward: true), 1)
        XCTAssertEqual(TerminalSearchEngine.nextMatchIndex(current: 2, count: 3, forward: true), 0)
        XCTAssertEqual(TerminalSearchEngine.nextMatchIndex(current: 0, count: 3, forward: false), 2)
        XCTAssertEqual(TerminalSearchEngine.nextMatchIndex(current: 1, count: 3, forward: false), 0)

        XCTAssertNil(TerminalSearchEngine.scrollTargetRow(forMatchRow: 15, viewportRow: 10, visibleRows: 20, totalRows: 100))
        XCTAssertEqual(TerminalSearchEngine.scrollTargetRow(forMatchRow: 50, viewportRow: 10, visibleRows: 20, totalRows: 100), 40)
        XCTAssertEqual(TerminalSearchEngine.scrollTargetRow(forMatchRow: 95, viewportRow: 10, visibleRows: 20, totalRows: 100), 80)
    }
}
