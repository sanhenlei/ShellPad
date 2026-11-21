import XCTest
@testable import ShellPadCore

final class AppInfoTests: XCTestCase {
    func testConstants() {
        XCTAssertEqual(AppInfo.name, "ShellPad")
        XCTAssertEqual(AppInfo.bundleID, "com.shellpad.app")
    }
}
