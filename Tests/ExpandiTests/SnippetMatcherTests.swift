import XCTest
@testable import Expandi

final class SnippetMatcherTests: XCTestCase {
    let group = SnippetGroup(name: "G", prefix: ";")

    private func matcher(_ snippets: [Snippet], groups: [SnippetGroup]? = nil, settings: AppSettings = AppSettings()) -> SnippetMatcher {
        SnippetMatcher(snippets: snippets, groups: groups ?? [group], settings: settings)
    }

    private func type(_ text: String, into m: SnippetMatcher, app: String? = nil) -> SnippetMatch? {
        var buffer = ""
        for ch in text {
            buffer.append(ch)
            if let hit = m.match(buffer: buffer, lastTyped: String(ch), frontmostApp: app) { return hit }
        }
        return nil
    }

    func testImmediateMatchWithGroupPrefix() {
        let s = Snippet(title: "Sig", abbreviation: "sig", content: "x", groupId: group.id)
        let hit = type("hello ;sig", into: matcher([s]))
        XCTAssertEqual(hit?.snippet.id, s.id)
        XCTAssertEqual(hit?.backspaceCount, 4)
    }

    func testLongestMatchWinsRegardlessOfOrder() {
        let short = Snippet(title: "a", abbreviation: ";ab", content: "1", groupId: group.id, delimiterMode: .afterDelimiter(keepDelimiter: true))
        let long = Snippet(title: "b", abbreviation: ";xab", content: "2", groupId: group.id, delimiterMode: .afterDelimiter(keepDelimiter: true))
        let m = matcher([short, long])
        XCTAssertEqual(type(";xab ", into: m)?.snippet.id, long.id)
        XCTAssertEqual(type(";ab ", into: m)?.snippet.id, short.id)
    }

    func testDelimiterModeBackspaces() {
        let keep = Snippet(title: "k", abbreviation: ";k", content: "K", groupId: group.id, delimiterMode: .afterDelimiter(keepDelimiter: true))
        let drop = Snippet(title: "d", abbreviation: ";d", content: "D", groupId: group.id, delimiterMode: .afterDelimiter(keepDelimiter: false))
        let m = matcher([keep, drop])
        XCTAssertNil(type(";k", into: m))
        let kept = type(";k ", into: m)
        XCTAssertEqual(kept?.backspaceCount, 3, "Delimiter already reached the app, so it is deleted too")
        XCTAssertEqual(kept?.delimiterToReinsert, " ")
        let dropped = type(";d,", into: m)
        XCTAssertEqual(dropped?.backspaceCount, 3)
        XCTAssertNil(dropped?.delimiterToReinsert)
    }

    func testCaseModes() {
        let exact = Snippet(title: "e", abbreviation: ";Ex", content: "", groupId: group.id, caseSensitivity: .exactMatch)
        let loose = Snippet(title: "l", abbreviation: ";lo", content: "", groupId: group.id, caseSensitivity: .adaptCase)
        let m = matcher([exact, loose])
        XCTAssertNil(type(";ex", into: m))
        XCTAssertEqual(type(";Ex", into: m)?.snippet.id, exact.id)
        XCTAssertEqual(type(";LO", into: m)?.typedAbbreviation, ";LO")
    }

    func testDisabledGroupsDeletedSnippetsAndExclusions() {
        var off = SnippetGroup(name: "Off", prefix: "")
        off.isEnabled = false
        var excludedGroup = SnippetGroup(name: "Ex", prefix: "")
        excludedGroup.excludedApps = ["com.example.term"]
        var deleted = Snippet(title: "x", abbreviation: ";del", content: "", groupId: group.id)
        deleted.isDeleted = true
        let inOff = Snippet(title: "o", abbreviation: ";off", content: "", groupId: off.id)
        let inEx = Snippet(title: "e", abbreviation: ";exg", content: "", groupId: excludedGroup.id)
        var settings = AppSettings()
        settings.excludedAppBundleIds = ["com.example.pw"]
        let m = matcher([deleted, inOff, inEx], groups: [group, off, excludedGroup], settings: settings)

        XCTAssertNil(type(";del", into: m))
        XCTAssertNil(type(";off", into: m))
        XCTAssertNil(type(";exg", into: m, app: "com.example.term"))
        XCTAssertNotNil(type(";exg", into: m, app: "com.example.other"))
        XCTAssertNil(type(";exg", into: m, app: "com.example.pw"))
    }

    func testPausedExpansionMatchesNothing() {
        var settings = AppSettings()
        settings.isExpansionEnabled = false
        let s = Snippet(title: "s", abbreviation: ";s", content: "", groupId: group.id)
        XCTAssertNil(type(";s", into: matcher([s], settings: settings)))
    }
}

final class DelimiterNormalizationTests: XCTestCase {
    func testReturnAndEnterActAsNewlineDelimiter() {
        let g = SnippetGroup(name: "G", prefix: "")
        let s = Snippet(title: "r", abbreviation: ";r", content: "", groupId: g.id, delimiterMode: .afterDelimiter(keepDelimiter: true))
        let m = SnippetMatcher(snippets: [s], groups: [g], settings: AppSettings())
        for key in ["\r", "\u{3}"] {
            let typed = SnippetMatcher.normalizeTyped(key)
            XCTAssertEqual(m.match(buffer: ";r" + typed, lastTyped: typed, frontmostApp: nil)?.snippet.id, s.id, "key \(key.debugDescription)")
        }
    }
}

final class UndoTests: XCTestCase {
    func testUndoTriggerRules() {
        let undo = PendingUndo(insertedLength: 10, originalText: ";sig ", expiresAt: Date().addingTimeInterval(30))
        XCTAssertTrue(undo.isUndoTrigger(keyCode: 51, hasModifiers: false))
        XCTAssertFalse(undo.isUndoTrigger(keyCode: 51, hasModifiers: true))
        XCTAssertFalse(undo.isUndoTrigger(keyCode: 0, hasModifiers: false))
        XCTAssertFalse(undo.isUndoTrigger(keyCode: 51, hasModifiers: false, now: Date().addingTimeInterval(60)))
    }

    func testTypedTextIncludesDiscardedDelimiter() {
        let g = SnippetGroup(name: "G", prefix: "")
        let s = Snippet(title: "d", abbreviation: ";d", content: "", groupId: g.id, delimiterMode: .afterDelimiter(keepDelimiter: false))
        let m = SnippetMatcher(snippets: [s], groups: [g], settings: AppSettings())
        let hit = m.match(buffer: ";d.", lastTyped: ".", frontmostApp: nil)
        XCTAssertEqual(hit?.typedText, ";d.")
        XCTAssertNil(hit?.delimiterToReinsert)
    }
}

final class WordStartTests: XCTestCase {
    func testWordStartOption() {
        let g = SnippetGroup(name: "G", prefix: "")
        let s = Snippet(title: "btw", abbreviation: "btw", content: "", groupId: g.id)
        var settings = AppSettings()
        XCTAssertNotNil(SnippetMatcher(snippets: [s], groups: [g], settings: settings)
            .match(buffer: "abtw", lastTyped: "w", frontmostApp: nil), "Off by default")

        settings.requireWordStart = true
        let m = SnippetMatcher(snippets: [s], groups: [g], settings: settings)
        XCTAssertNil(m.match(buffer: "abtw", lastTyped: "w", frontmostApp: nil))
        XCTAssertNotNil(m.match(buffer: "so btw", lastTyped: "w", frontmostApp: nil))
        XCTAssertNotNil(m.match(buffer: "(btw", lastTyped: "w", frontmostApp: nil))
        XCTAssertNotNil(m.match(buffer: "btw", lastTyped: "w", frontmostApp: nil))
    }
}
