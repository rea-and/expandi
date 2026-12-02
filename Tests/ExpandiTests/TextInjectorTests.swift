import XCTest
import CoreGraphics
@testable import Expandi

final class TextInjectorTests: XCTestCase {
    func testSyntheticMarkerRoundTrip() throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        XCTAssertFalse(TextInjector.isSynthetic(event))
        event.setIntegerValueField(.eventSourceUserData, value: TextInjector.syntheticEventMarker)
        XCTAssertTrue(TextInjector.isSynthetic(event))
    }
}
