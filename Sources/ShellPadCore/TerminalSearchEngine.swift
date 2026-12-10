import Foundation

/// 终端缓冲区单个单元格的轻量快照（用于脱离 SwiftTerm 独立测试与查找）
public struct TerminalSearchCell: Equatable, Sendable {
    public let text: String
    public let width: Int

    public init(text: String, width: Int) {
        self.text = text
        self.width = width
    }
}

/// 终端缓冲区一行的轻量快照
public struct TerminalSearchRow: Equatable, Sendable {
    public let bufferRow: Int
    public let isWrapped: Bool
    public let cells: [TerminalSearchCell]

    public init(bufferRow: Int, isWrapped: Bool, cells: [TerminalSearchCell]) {
        self.bufferRow = bufferRow
        self.isWrapped = isWrapped
        self.cells = cells
    }
}

/// 单个匹配项在某一物理行上的高亮片段（0-based 列索引与列跨度）
public struct TerminalSearchSegment: Equatable, Sendable {
    public let bufferRow: Int
    public let startCol: Int
    public let colSpan: Int

    public init(bufferRow: Int, startCol: Int, colSpan: Int) {
        self.bufferRow = bufferRow
        self.startCol = startCol
        self.colSpan = colSpan
    }
}

/// 终端内的一次文本匹配结果（跨软换行时包含多段）
public struct TerminalSearchMatch: Equatable, Sendable {
    public let segments: [TerminalSearchSegment]

    public init(segments: [TerminalSearchSegment]) {
        self.segments = segments
    }

    public var primaryRow: Int {
        segments.first?.bufferRow ?? 0
    }

    public var startCol: Int {
        segments.first?.startCol ?? 0
    }
}

/// 终端全量查找结果
public struct TerminalSearchOutcome: Equatable, Sendable {
    public let matches: [TerminalSearchMatch]
    public let truncated: Bool

    public init(matches: [TerminalSearchMatch], truncated: Bool) {
        self.matches = matches
        self.truncated = truncated
    }
}

/// 终端缓冲区纯文本搜索引擎（支持宽字符列映射、跨软换行合并、视口定位与滚动计算）
public enum TerminalSearchEngine {
    public static let defaultMaxMatches = 5000

    private struct CellCoord: Equatable {
        let bufferRow: Int
        let col: Int
        let colWidth: Int
    }

    public static func search(
        query: String,
        in rows: [TerminalSearchRow],
        caseSensitive: Bool = false,
        maxMatches: Int = defaultMaxMatches
    ) -> TerminalSearchOutcome {
        guard !query.isEmpty, !rows.isEmpty, maxMatches > 0 else {
            return TerminalSearchOutcome(matches: [], truncated: false)
        }

        let logicalGroups = groupWrappedRows(rows)
        let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]

        var matches: [TerminalSearchMatch] = []
        var truncated = false

        for group in logicalGroups {
            let (logicalString, utf16Map) = buildLogicalLine(from: group)
            guard !logicalString.isEmpty, utf16Map.count == logicalString.utf16.count else {
                continue
            }

            let nsText = logicalString as NSString
            let totalLength = nsText.length
            var searchRange = NSRange(location: 0, length: totalLength)

            while searchRange.location < totalLength {
                let found = nsText.range(of: query, options: options, range: searchRange)
                guard found.location != NSNotFound, found.length > 0 else {
                    break
                }

                if matches.count >= maxMatches {
                    truncated = true
                    break
                }

                if found.location >= 0, found.location + found.length <= utf16Map.count {
                    let segments = buildSegments(for: found, utf16Map: utf16Map)
                    if !segments.isEmpty {
                        matches.append(TerminalSearchMatch(segments: segments))
                    }
                }

                let nextLocation = found.location + max(found.length, 1)
                searchRange = NSRange(location: nextLocation, length: max(0, totalLength - nextLocation))
            }

            if truncated {
                break
            }
        }

        return TerminalSearchOutcome(matches: matches, truncated: truncated)
    }

    /// 首次打开或输入变化后优先选中当前视口内的第一条匹配，否则选中最后一条（最新输出附近）
    public static func initialMatchIndex(
        in matches: [TerminalSearchMatch],
        viewportRowRange: Range<Int>
    ) -> Int? {
        guard !matches.isEmpty else { return nil }
        if let visibleIndex = matches.firstIndex(where: { viewportRowRange.contains($0.primaryRow) }) {
            return visibleIndex
        }
        return matches.count - 1
    }

    /// 前后切换匹配项索引（支持环绕）
    public static func nextMatchIndex(current: Int?, count: Int, forward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current else {
            return forward ? 0 : count - 1
        }
        let clamped = max(0, min(current, count - 1))
        if forward {
            return (clamped + 1) % count
        } else {
            return (clamped - 1 + count) % count
        }
    }

    /// 计算将指定匹配行滚入视口的 targetRow；已在视口内则返回 nil
    public static func scrollTargetRow(
        forMatchRow matchRow: Int,
        viewportRow: Int,
        visibleRows: Int,
        totalRows: Int
    ) -> Int? {
        guard visibleRows > 0, totalRows > visibleRows else { return nil }
        if matchRow >= viewportRow && matchRow < viewportRow + visibleRows {
            return nil
        }
        let maxScrollback = totalRows - visibleRows
        return max(0, min(matchRow - visibleRows / 2, maxScrollback))
    }

    // MARK: - 内部辅助

    private static func groupWrappedRows(_ rows: [TerminalSearchRow]) -> [[TerminalSearchRow]] {
        var groups: [[TerminalSearchRow]] = []
        for row in rows {
            if row.isWrapped, !groups.isEmpty {
                groups[groups.count - 1].append(row)
            } else {
                groups.append([row])
            }
        }
        return groups
    }

    private static func buildLogicalLine(from group: [TerminalSearchRow]) -> (String, [CellCoord]) {
        var result = ""
        var utf16Map: [CellCoord] = []

        for (groupIdx, row) in group.enumerated() {
            let isLastInGroup = (groupIdx == group.count - 1)
            let limitCount: Int
            if isLastInGroup {
                if let lastNonEmpty = row.cells.lastIndex(where: { !$0.text.isEmpty && $0.text != "\u{0}" }) {
                    limitCount = lastNonEmpty + 1
                } else {
                    limitCount = 0
                }
            } else {
                limitCount = row.cells.count
            }

            guard limitCount > 0 else { continue }

            for col in 0..<limitCount {
                let cell = row.cells[col]
                if cell.width == 0 {
                    continue
                }
                let piece = (cell.text.isEmpty || cell.text == "\u{0}") ? " " : cell.text
                let colWidth = max(1, cell.width)
                let coord = CellCoord(bufferRow: row.bufferRow, col: col, colWidth: colWidth)
                result.append(piece)
                let utf16Count = piece.utf16.count
                if utf16Count > 0 {
                    utf16Map.append(contentsOf: repeatElement(coord, count: utf16Count))
                }
            }
        }

        return (result, utf16Map)
    }

    private static func buildSegments(for range: NSRange, utf16Map: [CellCoord]) -> [TerminalSearchSegment] {
        var uniqueCells: [CellCoord] = []
        uniqueCells.reserveCapacity(range.length)

        for idx in range.location..<(range.location + range.length) {
            let coord = utf16Map[idx]
            if uniqueCells.last != coord {
                uniqueCells.append(coord)
            }
        }

        guard !uniqueCells.isEmpty else { return [] }

        var segments: [TerminalSearchSegment] = []
        var activeRow = uniqueCells[0].bufferRow
        var startCol = uniqueCells[0].col
        var endCol = uniqueCells[0].col + uniqueCells[0].colWidth

        for coord in uniqueCells.dropFirst() {
            if coord.bufferRow == activeRow && coord.col <= endCol {
                endCol = max(endCol, coord.col + coord.colWidth)
            } else {
                segments.append(
                    TerminalSearchSegment(
                        bufferRow: activeRow,
                        startCol: startCol,
                        colSpan: max(1, endCol - startCol)
                    )
                )
                activeRow = coord.bufferRow
                startCol = coord.col
                endCol = coord.col + coord.colWidth
            }
        }

        segments.append(
            TerminalSearchSegment(
                bufferRow: activeRow,
                startCol: startCol,
                colSpan: max(1, endCol - startCol)
            )
        )
        return segments
    }
}
