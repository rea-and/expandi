import XCTest
import AppKit
@testable import Expandi

final class RichTextTests: XCTestCase {
    func testMarkdownRendersToRTFWithBoldAndLinks() throws {
        let out = RichText.render(markdown: "Hi **Bob**,\nsee [docs](https://example.com) and `x`.")
        XCTAssertEqual(out.plain, "Hi Bob,\nsee docs and x.")
        let rtf = try XCTUnwrap(out.rtf)
        let back = try NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        XCTAssertEqual(back.string, out.plain)
        let ns = back.string as NSString
        let boldFont = back.attribute(.font, at: ns.range(of: "Bob").location, effectiveRange: nil) as? NSFont
        XCTAssertTrue(boldFont?.fontDescriptor.symbolicTraits.contains(.bold) ?? false)
        XCTAssertNotNil(back.attribute(.link, at: ns.range(of: "docs").location, effectiveRange: nil))
    }

    func testPlainTextPassesThrough() {
        XCTAssertEqual(RichText.render(markdown: "line1\n\nline2").plain, "line1\n\nline2")
    }
}

final class RichTextHTMLTests: XCTestCase {
    func testLegacyHTMLContentRenders() {
        let out = RichText.render(markdown: "<span style=\"font-weight:bold\">Hello</span><br>World")
        XCTAssertEqual(out.plain, "Hello\nWorld")
        XCTAssertNotNil(out.rtf)
    }
}
