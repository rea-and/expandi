import XCTest

final class BundleConfigTests: XCTestCase {
    func testInfoPlistDeclaresRequiredUsageDescriptions() throws {
        let url = TestSupport.resourcesDirectory.appendingPathComponent("Info.plist")
        let plist = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: Any])
        for key in ["NSAccessibilityUsageDescription", "NSAppleEventsUsageDescription"] {
            let value = plist[key] as? String
            XCTAssertFalse(value?.isEmpty ?? true, "\(key) missing")
        }
    }
}
