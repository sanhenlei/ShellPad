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

    func testSelectionKeyActionClassification() {
        XCTAssertEqual(
            FocusAwareTerminalView.selectionKeyAction(
                keyCode: UInt16(kVK_Delete), modifiers: [], characters: "\u{7f}", hasMarkedText: false),
            .deleteOnly
        )
        XCTAssertEqual(
            FocusAwareTerminalView.selectionKeyAction(
                keyCode: UInt16(kVK_ForwardDelete), modifiers: [], characters: nil, hasMarkedText: false),
            .deleteOnly
        )
        XCTAssertEqual(
            FocusAwareTerminalView.selectionKeyAction(
                keyCode: UInt16(kVK_ANSI_A), modifiers: [], characters: "a", hasMarkedText: false),
            .replaceBeforeTyping
        )
        XCTAssertEqual(
            FocusAwareTerminalView.selectionKeyAction(
                keyCode: UInt16(kVK_ANSI_A), modifiers: [], characters: "中", hasMarkedText: false),
            .replaceBeforeTyping
        )
        XCTAssertEqual(
            FocusAwareTerminalView.selectionKeyAction(
                keyCode: UInt16(kVK_ANSI_C), modifiers: [.command], characters: "c", hasMarkedText: false),
            .none
        )
        XCTAssertEqual(
            FocusAwareTerminalView.selectionKeyAction(
                keyCode: UInt16(kVK_ANSI_A), modifiers: [], characters: "a", hasMarkedText: true),
            .none
        )
        XCTAssertEqual(
            FocusAwareTerminalView.selectionKeyAction(
                keyCode: UInt16(kVK_LeftArrow), modifiers: [], characters: nil, hasMarkedText: false),
            .clearTracking
        )
        XCTAssertEqual(
            FocusAwareTerminalView.selectionKeyAction(
                keyCode: UInt16(kVK_Return), modifiers: [], characters: "\r", hasMarkedText: false),
            .clearTracking
        )
        XCTAssertEqual(
            FocusAwareTerminalView.selectionKeyAction(
                keyCode: UInt16(kVK_ANSI_C), modifiers: [.control], characters: "\u{03}", hasMarkedText: false),
            .clearTracking
        )
    }
}
