import XCTest
@testable import Expandi

final class QuickSearchRankingTests: XCTestCase {
    let g = UUID()

    func testExactAbbreviationBeatsContentMatches() {
        let content = Snippet(title: "Email", abbreviation: ";mail", content: "see sig below", groupId: g)
        let titled = Snippet(title: "Signature block", abbreviation: ";sb", content: "x", groupId: g)
        let exact = Snippet(title: "Short", abbreviation: "sig", content: "x", groupId: g)
        let ranked = QuickSearchRanking.rank([content, titled, exact], query: "sig")
        XCTAssertEqual(ranked.map(\.abbreviation), ["sig", ";sb", ";mail"])
    }

    func testTiesGoToMostUsedAndNonMatchesAreDropped() {
        var a = Snippet(title: "Alpha one", abbreviation: ";a1", content: "", groupId: g)
        var b = Snippet(title: "Alpha two", abbreviation: ";a2", content: "", groupId: g)
        a.usageCount = 1
        b.usageCount = 9
        let other = Snippet(title: "Zed", abbreviation: ";z", content: "", groupId: g)
        XCTAssertEqual(QuickSearchRanking.rank([a, b, other], query: "alpha").map(\.abbreviation), [";a2", ";a1"])
    }

    func testDeletedSnippetsNeverShow() {
        var d = Snippet(title: "Gone", abbreviation: ";gone", content: "", groupId: g)
        d.isDeleted = true
        XCTAssertTrue(QuickSearchRanking.rank([d], query: "").isEmpty)
        XCTAssertTrue(QuickSearchRanking.rank([d], query: "gone").isEmpty)
    }
}

@MainActor
final class QuickSearchModelTests: XCTestCase {
    func testSelectionMovesWithinBoundsAndResetsOnQuery() {
        let store = TestSupport.makeStore()
        store.startEmptyLibrary()
        let gid = store.groups[0].id
        for i in 0..<3 { store.addSnippet(Snippet(title: "Item \(i)", abbreviation: ";i\(i)", content: "", groupId: gid)) }
        let model = QuickSearchModel(store: store)
        model.moveSelection(by: 5)
        XCTAssertEqual(model.selectedIndex, 2)
        model.moveSelection(by: -10)
        XCTAssertEqual(model.selectedIndex, 0)
        model.moveSelection(by: 1)
        model.query = "item"
        XCTAssertEqual(model.selectedIndex, 0)
        XCTAssertEqual(model.results.count, 3)
    }
}
