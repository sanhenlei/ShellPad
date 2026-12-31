import XCTest
@testable import ShellPad

final class VCSActionSheetLayoutTests: XCTestCase {
    func testResultPanelHeightRangeAndClampingWithCommitEditor() {
        let range = VCSActionSheet.resultPanelHeightRange(showsCommitMessageEditor: true)
        XCTAssertEqual(range, 84...160)
        XCTAssertEqual(VCSActionSheet.clampedResultPanelHeight(40, showsCommitMessageEditor: true), 84)
        XCTAssertEqual(VCSActionSheet.clampedResultPanelHeight(128, showsCommitMessageEditor: true), 128)
        XCTAssertEqual(VCSActionSheet.clampedResultPanelHeight(240, showsCommitMessageEditor: true), 160)
        // 提交编辑区 (~138pt) + 变更栏 (~30pt) + 结果区上限 (160pt) 须小于 540pt 弹窗可用高度 (~393pt)
        XCTAssertLessThanOrEqual(range.upperBound + 168, 393)
    }

    func testResultPanelHeightRangeAndClampingWithoutCommitEditor() {
        let range = VCSActionSheet.resultPanelHeightRange(showsCommitMessageEditor: false)
        XCTAssertEqual(range, 90...260)
        XCTAssertEqual(VCSActionSheet.clampedResultPanelHeight(50, showsCommitMessageEditor: false), 90)
        XCTAssertEqual(VCSActionSheet.clampedResultPanelHeight(VCSActionSheet.expandedResultPanelHeight, showsCommitMessageEditor: false), 240)
        XCTAssertEqual(VCSActionSheet.clampedResultPanelHeight(340, showsCommitMessageEditor: false), 260)
        // 空状态仍需留出至少 130pt 展示空间，确保不超过 540pt 弹窗可用高度 (~393pt)
        XCTAssertLessThanOrEqual(range.upperBound + 130, 393)
    }
}
