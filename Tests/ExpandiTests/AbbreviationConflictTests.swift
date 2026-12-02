import XCTest
@testable import Expandi

final class AbbreviationConflictTests: XCTestCase {
    let g = SnippetGroup(name: "G", prefix: ";")

    private func issues(_ s: Snippet, _ all: [Snippet]) -> [AbbreviationIssue] {
        AbbreviationConflicts.issues(for: s, among: all, groups: [g])
    }

    func testImmediatePrefixShadowsLongerAbbreviation() {
        let sig = Snippet(title: "Sig", abbreviation: ";sig", content: "", groupId: g.id)
        let sig2 = Snippet(title: "Sig2", abbreviation: ";sig2", content: "", groupId: g.id)
        XCTAssertEqual(issues(sig2, [sig, sig2]), [.shadowed(by: sig)])
        XCTAssertEqual(issues(sig, [sig, sig2]), [])
    }

    func testSuffixInsideAbbreviationAlsoShadows() {
        let ig = Snippet(title: "ig", abbreviation: "ig", content: "", groupId: UUID()) // no group: no prefix
        let sign = Snippet(title: "sign", abbreviation: ";sign", content: "", groupId: g.id)
        XCTAssertEqual(issues(sign, [ig, sign]), [.shadowed(by: ig)])
    }

    func testLongerAbbreviationEndingWithShorterIsFine() {
        let sig = Snippet(title: "Sig", abbreviation: ";sig", content: "", groupId: g.id)
        let xsig = Snippet(title: "X", abbreviation: ";x;sig", content: "", groupId: g.id)
        XCTAssertEqual(issues(xsig, [sig, xsig]), [], "Longest match wins when both complete together")
    }

    func testDelimiterSnippetIsShadowedByEqualLengthSuffix() {
        let sig = Snippet(title: "Sig", abbreviation: "ig", content: "", groupId: UUID())
        let d = Snippet(title: "D", abbreviation: ";sig", content: "", groupId: g.id, delimiterMode: .afterDelimiter(keepDelimiter: true))
        XCTAssertEqual(issues(d, [sig, d]), [.shadowed(by: sig)])
    }

    func testDuplicateAndEmpty() {
        let a = Snippet(title: "A", abbreviation: "sig", content: "", groupId: g.id)
        let b = Snippet(title: "B", abbreviation: ";SIG", content: "", groupId: g.id)
        XCTAssertEqual(issues(b, [a, b]), [.duplicate(of: a)])
        let empty = Snippet(title: "E", abbreviation: "", content: "", groupId: g.id)
        XCTAssertEqual(issues(empty, [a, empty]), [.empty])
    }

    @MainActor
    func testDuplicateSnippetDoesNotCreateShadowedAbbreviation() {
        let store = TestSupport.makeStore()
        store.startEmptyLibrary()
        let original = Snippet(title: "Sig", abbreviation: ";sig", content: "x", groupId: store.groups[0].id)
        store.addSnippet(original)
        let copy = store.duplicateSnippet(original)
        XCTAssertEqual(copy.abbreviation, "")
    }
}

final class AbbreviationConflictWordStartTests: XCTestCase {
    func testMidWordSuffixIsNotAConflictWithWordStart() {
        let ig = Snippet(title: "ig", abbreviation: "ig", content: "", groupId: UUID())
        let sign = Snippet(title: "sign", abbreviation: "sign", content: "", groupId: UUID())
        XCTAssertEqual(AbbreviationConflicts.issues(for: sign, among: [ig, sign], groups: []), [.shadowed(by: ig)])
        XCTAssertEqual(AbbreviationConflicts.issues(for: sign, among: [ig, sign], groups: [], requireWordStart: true), [])
    }
}
