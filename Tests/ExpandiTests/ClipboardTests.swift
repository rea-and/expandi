import XCTest
import AppKit
@testable import Expandi

final class ClipboardTests: XCTestCase {
    var pasteboard: NSPasteboard!

    override func setUp() {
        pasteboard = NSPasteboard(name: NSPasteboard.Name("expandi-test-\(UUID().uuidString)"))
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
    }

    func testSnapshotRestoresNonTextContent() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setString("alt", forType: .string)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])

        let snap = ClipboardSnapshot.capture(from: pasteboard)
        ClipboardSnapshot.writeTransient("expanded", to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "expanded")
        XCTAssertNotNil(pasteboard.data(forType: ClipboardSnapshot.transientType))

        snap.restore(to: pasteboard)
        XCTAssertEqual(pasteboard.data(forType: .png), png)
        XCTAssertEqual(pasteboard.string(forType: .string), "alt")
        XCTAssertNil(pasteboard.data(forType: ClipboardSnapshot.transientType))
    }

    func testEmptyClipboardIsRestoredAsEmpty() {
        pasteboard.clearContents()
        let snap = ClipboardSnapshot.capture(from: pasteboard)
        XCTAssertTrue(snap.isEmpty)
        ClipboardSnapshot.writeTransient("secret", to: pasteboard)
        snap.restore(to: pasteboard)
        XCTAssertNil(pasteboard.string(forType: .string))
    }
}
