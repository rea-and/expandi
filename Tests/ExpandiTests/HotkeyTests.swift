import XCTest
import Carbon
@testable import Expandi

final class HotkeyTests: XCTestCase {
    func testParsesPresetsAndArbitraryKeys() throws {
        let opt = try XCTUnwrap(HotkeyManager.parseShortcut("Option+Space"))
        XCTAssertEqual(opt.keyCode, UInt32(kVK_Space))
        XCTAssertEqual(opt.modifiers, UInt32(optionKey))

        let f5 = try XCTUnwrap(HotkeyManager.parseShortcut("Ctrl+Shift+F5"))
        XCTAssertEqual(f5.keyCode, UInt32(kVK_F5))
        XCTAssertEqual(f5.modifiers, UInt32(controlKey | shiftKey))

        XCTAssertEqual(HotkeyManager.parseShortcut("Cmd+J")?.keyCode, UInt32(kVK_ANSI_J))
    }

    func testRejectsUnknownKeysInsteadOfFallingBackToSpace() {
        XCTAssertNil(HotkeyManager.parseShortcut("Cmd+Banana"))
        XCTAssertNil(HotkeyManager.parseShortcut("Cmd+Shift"))
        XCTAssertNil(HotkeyManager.parseShortcut("Cmd+A+B"))
    }

    func testDisplayString() {
        XCTAssertEqual(HotkeyManager.displayString(for: "Cmd+Shift+E"), "⇧⌘E")
        XCTAssertEqual(HotkeyManager.displayString(for: "Option+Space"), "⌥Space")
    }
}
