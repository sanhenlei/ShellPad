import AppKit
import SwiftUI
import XCTest
@testable import ShellPad

/// 铺满主窗口的窗口几何回调回归测试：应报告父主窗口内容区尺寸，而非 sheet 自身
@MainActor
final class SheetResizerTests: XCTestCase {

    func testReportsParentWindowContentSize() throws {
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        parent.contentView = NSView()

        var reported: CGSize?
        let content = NSHostingView(rootView: Color.clear.background(SheetResizer(onWindowGeometry: { reported = $0 })))
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.borderless], backing: .buffered, defer: false)
        sheet.contentView = content

        parent.beginSheet(sheet) { _ in }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        XCTAssertEqual(reported, CGSize(width: 1200, height: 800),
                       "应报告父主窗口内容区尺寸，而非 sheet 自身（300x200）")
        sheet.orderOut(nil)
    }
}
