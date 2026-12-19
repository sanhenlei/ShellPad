import Foundation

/// 终端可见单行的轻量快照（用于计算鼠标单击定位光标所需的方向键步数）
public struct TerminalCursorRow: Equatable, Sendable {
    public let isWrapped: Bool
    public let cells: [TerminalSearchCell]

    public init(isWrapped: Bool, cells: [TerminalSearchCell]) {
        self.isWrapped = isWrapped
        self.cells = cells
    }
}

/// 根据鼠标点击坐标与当前光标坐标计算方向键控制序列（兼容本机 zsh/bash 与远端 SSH 会话，无需 OSC 133）
public enum TerminalCursorClickPlanner {
    public static let defaultMaxSteps = 2000

    public static func arrowKeyBytes(
        clickCol: Int,
        clickScreenRow: Int,
        cursorCol: Int,
        cursorScreenRow: Int,
        visibleRows: [TerminalCursorRow],
        applicationCursor: Bool,
        maxSteps: Int = defaultMaxSteps
    ) -> [UInt8]? {
        guard maxSteps > 0,
              clickCol >= 0,
              cursorCol >= 0,
              cursorScreenRow >= 0,
              cursorScreenRow < visibleRows.count,
              clickScreenRow >= 0,
              clickScreenRow < visibleRows.count else {
            return nil
        }

        // 计算包含当前光标的连续软换行逻辑行范围
        var logicalStart = cursorScreenRow
        while logicalStart > 0 && visibleRows[logicalStart].isWrapped {
            logicalStart -= 1
        }
        var logicalEnd = cursorScreenRow
        while logicalEnd + 1 < visibleRows.count && visibleRows[logicalEnd + 1].isWrapped {
            logicalEnd += 1
        }

        // 点击了非当前输入逻辑行（如历史输出行），不误发方向键
        guard clickScreenRow >= logicalStart, clickScreenRow <= logicalEnd else {
            return nil
        }

        let trimmedEndCol = effectiveEndCol(of: visibleRows[logicalEnd])
        let clampedClickCol: Int
        if clickScreenRow == logicalEnd && clickCol > trimmedEndCol {
            clampedClickCol = max(trimmedEndCol, cursorScreenRow == logicalEnd ? cursorCol : 0)
        } else {
            clampedClickCol = clickCol
        }

        var cursorSteps: Int?
        var targetSteps: Int?
        var runningSteps = 0

        for rowIdx in logicalStart...logicalEnd {
            let row = visibleRows[rowIdx]
            let isLast = (rowIdx == logicalEnd)
            let nextRowFirstWidth: Int = (!isLast && !visibleRows[rowIdx + 1].cells.isEmpty)
                ? visibleRows[rowIdx + 1].cells[0].width
                : 1

            let rowEndLimit = rowEndCellLimit(
                for: row,
                isLast: isLast,
                nextRowFirstWidth: nextRowFirstWidth,
                forceIncludeUpTo: max(
                    rowIdx == cursorScreenRow ? cursorCol : 0,
                    rowIdx == clickScreenRow ? clampedClickCol : 0
                )
            )

            // 逐格推进步数：宽字符续格（width == 0）不计步，落在续格上映射回其首格步数
            var activeSteps = runningSteps
            var col = 0
            while col < rowEndLimit {
                let cellWidth: Int
                if col < row.cells.count {
                    cellWidth = row.cells[col].width
                } else {
                    cellWidth = 1
                }

                let cellStep = (cellWidth == 0 && activeSteps > runningSteps) ? (activeSteps - 1) : activeSteps
                if rowIdx == cursorScreenRow && col == cursorCol {
                    cursorSteps = cellStep
                }
                if rowIdx == clickScreenRow && col == clampedClickCol {
                    targetSteps = cellStep
                }

                if cellWidth != 0 {
                    activeSteps += 1
                }
                col += 1
            }

            if rowIdx == cursorScreenRow && cursorSteps == nil {
                cursorSteps = activeSteps
            }
            if rowIdx == clickScreenRow && targetSteps == nil {
                targetSteps = activeSteps
            }
            runningSteps = activeSteps
        }

        guard let from = cursorSteps, let to = targetSteps else {
            return nil
        }

        let delta = to - from
        guard delta != 0 else { return nil }

        let steps = min(abs(delta), maxSteps)
        let lead: UInt8 = applicationCursor ? 0x4F : 0x5B // 'O' / '['
        let dir: UInt8 = delta > 0 ? 0x43 : 0x44           // 'C' (右) / 'D' (左)

        var bytes: [UInt8] = []
        bytes.reserveCapacity(steps * 3)
        for _ in 0..<steps {
            bytes.append(0x1B)
            bytes.append(lead)
            bytes.append(dir)
        }
        return bytes
    }

    private static func isBlank(_ cell: TerminalSearchCell) -> Bool {
        cell.text.isEmpty || cell.text == "\u{0}"
    }

    private static func effectiveEndCol(of row: TerminalCursorRow) -> Int {
        guard let lastIdx = row.cells.lastIndex(where: { !isBlank($0) }) else {
            return 0
        }
        return lastIdx + max(1, row.cells[lastIdx].width)
    }

    private static func rowEndCellLimit(
        for row: TerminalCursorRow,
        isLast: Bool,
        nextRowFirstWidth: Int,
        forceIncludeUpTo: Int
    ) -> Int {
        if isLast {
            return max(effectiveEndCol(of: row), forceIncludeUpTo)
        }
        var count = row.cells.count
        // 宽字符在行尾折行时，行尾可能有一个空占位 spacer 格，跳过它避免多发 1 步
        if count > 0, isBlank(row.cells[count - 1]), nextRowFirstWidth == 2 {
            count -= 1
        }
        return count
    }
}
