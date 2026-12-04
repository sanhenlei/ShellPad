import AppKit
import Carbon.HIToolbox
import XCTest
@testable import ShellPad

final class TerminalShortcutTests: XCTestCase {
    func testCommandArrowAndBackspaceMapToReadlineControlBytes() {
        XCTAssertEqual(
            FocusAwareTerminalView.commandShortcutBytes(
                keyCode: UInt16(kVK_LeftArrow),
                modifiers: [.command],
                hasMarkedText: false
            ),
            [0x01]
        )
        XCTAssertEqual(
            FocusAwareTerminalView.commandShortcutBytes(
                keyCode: UInt16(kVK_RightArrow),
                modifiers: [.command],
                hasMarkedText: false
            ),
            [0x05]
        )
        XCTAssertEqual(
            FocusAwareTerminalView.commandShortcutBytes(
                keyCode: UInt16(kVK_Delete),
                modifiers: [.command],
                hasMarkedText: false
            ),
            [0x15]
        )
    }

    func testIgnoresExtraModifiersAndMarkedTextAndOtherKeys() {
        XCTAssertNil(
            FocusAwareTerminalView.commandShortcutBytes(
                keyCode: UInt16(kVK_LeftArrow),
                modifiers: [.command, .shift],
                hasMarkedText: false
            )
        )
        XCTAssertNil(
            FocusAwareTerminalView.commandShortcutBytes(
                keyCode: UInt16(kVK_LeftArrow),
                modifiers: [.command],
                hasMarkedText: true
            )
        )
        XCTAssertNil(
            FocusAwareTerminalView.commandShortcutBytes(
                keyCode: UInt16(kVK_LeftArrow),
                modifiers: [.option],
                hasMarkedText: false
            )
        )
        XCTAssertNil(
            FocusAwareTerminalView.commandShortcutBytes(
                keyCode: UInt16(kVK_UpArrow),
                modifiers: [.command],
                hasMarkedText: false
            )
        )
    }
}
