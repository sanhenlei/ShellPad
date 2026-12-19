import XCTest
@testable import ShellPadCore

final class TerminalCursorClickPlannerTests: XCTestCase {
    private func makeRow(_ text: String, isWrapped: Bool = false, padToCols: Int? = nil) -> TerminalCursorRow {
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
        if let padToCols, cells.count < padToCols {
            cells.append(contentsOf: repeatElement(TerminalSearchCell(text: "", width: 1), count: padToCols - cells.count))
        }
        return TerminalCursorRow(isWrapped: isWrapped, cells: cells)
    }

    private func repeatArrow(_ byte: UInt8, appCursor: Bool, count: Int) -> [UInt8] {
        let lead: UInt8 = appCursor ? 0x4F : 0x5B
        return Array(repeating: [0x1B, lead, byte], count: count).flatMap { $0 }
    }

    func testSameRowLeftAndRightNormalAndApplicationModes() {
        let rows = [
            makeRow("$ echo hello world", padToCols: 30),
        ]

        // 从 col 18 (末尾) 左移到 col 7 ('e' in "echo" 后的 'h' at 7) -> 11 步
        let leftNormal = TerminalCursorClickPlanner.arrowKeyBytes(
            clickCol: 7,
            clickScreenRow: 0,
            cursorCol: 18,
            cursorScreenRow: 0,
            visibleRows: rows,
            applicationCursor: false
        )
        XCTAssertEqual(leftNormal, repeatArrow(0x44, appCursor: false, count: 11))

        // 从 col 7 右移到 col 13 -> 6 步（applicationCursor 模式）
        let rightApp = TerminalCursorClickPlanner.arrowKeyBytes(
            clickCol: 13,
            clickScreenRow: 0,
            cursorCol: 7,
            cursorScreenRow: 0,
            visibleRows: rows,
            applicationCursor: true
        )
        XCTAssertEqual(rightApp, repeatArrow(0x43, appCursor: true, count: 6))

        // 点击当前光标所在位置返回 nil
        XCTAssertNil(
            TerminalCursorClickPlanner.arrowKeyBytes(
                clickCol: 7,
                clickScreenRow: 0,
                cursorCol: 7,
                cursorScreenRow: 0,
                visibleRows: rows,
                applicationCursor: false
            )
        )
    }

    func testWideCharactersLeadingAndTrailingCells() {
        // "$ 中文ab" -> $(0) ' '(1) 中(2,3) 文(4,5) a(6) b(7), 末尾 col=8
        let rows = [makeRow("$ 中文ab", padToCols: 20)]

        // 点击 '中' 的续格 col=3 与首格 col=2 均需从 col=8 左移 4 步（b, a, 文, 中）
        let toLeading = TerminalCursorClickPlanner.arrowKeyBytes(
            clickCol: 2,
            clickScreenRow: 0,
            cursorCol: 8,
            cursorScreenRow: 0,
            visibleRows: rows,
            applicationCursor: false
        )
        let toTrailing = TerminalCursorClickPlanner.arrowKeyBytes(
            clickCol: 3,
            clickScreenRow: 0,
            cursorCol: 8,
            cursorScreenRow: 0,
            visibleRows: rows,
            applicationCursor: false
        )
        XCTAssertEqual(toLeading, repeatArrow(0x44, appCursor: false, count: 4))
        XCTAssertEqual(toTrailing, repeatArrow(0x44, appCursor: false, count: 4))

        // 点击 'a'(col=6) 从 '文'(col=4) 右移 1 步（跳过 '文' 的续格）
        let rightAcrossWide = TerminalCursorClickPlanner.arrowKeyBytes(
            clickCol: 6,
            clickScreenRow: 0,
            cursorCol: 4,
            cursorScreenRow: 0,
            visibleRows: rows,
            applicationCursor: false
        )
        XCTAssertEqual(rightAcrossWide, repeatArrow(0x43, appCursor: false, count: 1))
    }

    func testClickPastEndClampsToEndOfCommand() {
        // "$ ls -la" 长度 8，点击 col=25 应从 col=4 右移 4 步到行尾 col=8
        let rows = [makeRow("$ ls -la", padToCols: 30)]
        let bytes = TerminalCursorClickPlanner.arrowKeyBytes(
            clickCol: 25,
            clickScreenRow: 0,
            cursorCol: 4,
            cursorScreenRow: 0,
            visibleRows: rows,
            applicationCursor: false
        )
        XCTAssertEqual(bytes, repeatArrow(0x43, appCursor: false, count: 4))
    }

    func testWrappedMultilineMovementAndHistoryIgnored() {
        let rows = [
            makeRow("history output line", isWrapped: false, padToCols: 20),
            makeRow("0123456789", isWrapped: false),
            makeRow("abcdef", isWrapped: true, padToCols: 10),
        ]

        // 点击历史行 row=0 返回 nil
        XCTAssertNil(
            TerminalCursorClickPlanner.arrowKeyBytes(
                clickCol: 5,
                clickScreenRow: 0,
                cursorCol: 3,
                cursorScreenRow: 2,
                visibleRows: rows,
                applicationCursor: false
            )
        )

        // 从续行 row=2 col=3 左移到首行 row=1 col=8 -> 跳过 row=1 的 col=8,9 和 row=2 的 col=0,1,2，共 5 步
        let leftAcrossWrap = TerminalCursorClickPlanner.arrowKeyBytes(
            clickCol: 8,
            clickScreenRow: 1,
            cursorCol: 3,
            cursorScreenRow: 2,
            visibleRows: rows,
            applicationCursor: false
        )
        XCTAssertEqual(leftAcrossWrap, repeatArrow(0x44, appCursor: false, count: 5))

        // 反向右移 5 步
        let rightAcrossWrap = TerminalCursorClickPlanner.arrowKeyBytes(
            clickCol: 3,
            clickScreenRow: 2,
            cursorCol: 8,
            cursorScreenRow: 1,
            visibleRows: rows,
            applicationCursor: false
        )
        XCTAssertEqual(rightAcrossWrap, repeatArrow(0x43, appCursor: false, count: 5))
    }
}
