import XCTest
import AppKit
import os
@testable import Expandi

/// One test per bug found in the December 2026 audit.
@MainActor
final class MacroRegressionTests: XCTestCase {
    private let evaluator = MacroEvaluator()
    
    private func snippet(_ content: String, abbreviation: String = ";x", type: SnippetType = .plainText) -> Snippet {
        Snippet(title: "T", abbreviation: abbreviation, content: content, groupId: UUID(), type: type)
    }
    
    func testKeysStayInOrderWithText() {
        let result = evaluator.evaluate(snippet: snippet("A{{key:tab}}B{{key:return}}"))
        XCTAssertEqual(result.steps, [.text("A"), .key("tab"), .text("B"), .key("return")])
    }
    
    func testDateFormatMayContainCommas() {
        let text = evaluator.evaluate(snippet: snippet("{{date:offset=+7d,format=MMMM d, YYYY}}")).text
        let year = Calendar.current.component(.year, from: Date().addingTimeInterval(7 * 86_400))
        XCTAssertTrue(text.hasSuffix(", \(year)"), text)
    }
    
    func testChoicesMayContainColons() {
        let field = evaluator.extractFillInFields(from: "{{choice:Time:9:00 AM,2:00 PM:default=2:00 PM}}").first
        XCTAssertEqual(field?.options, ["9:00 AM", "2:00 PM"])
        XCTAssertEqual(field?.defaultValue, "2:00 PM")
    }
    
    func testFillInDefaultMayBeAURL() {
        XCTAssertEqual(evaluator.extractFillInFields(from: "{{fill:Link:default=https://example.com}}").first?.defaultValue, "https://example.com")
    }
    
    func testShellMacroMayContainBraces() {
        XCTAssertEqual(evaluator.evaluate(snippet: snippet("{{shell:echo a b | awk '{print $2}'}}")).text, "b")
    }
    
    func testPercentSignsInCodeAreNotDates() {
        let code = "printf(\"%d items\\n\", n);"
        XCTAssertEqual(evaluator.evaluate(snippet: snippet(code)).text, code)
    }
    
    func testUppercaseAbbreviationDoesNotShout() {
        let s = snippet("New York City", abbreviation: "NYC")
        XCTAssertEqual(evaluator.evaluate(snippet: s, typedTrigger: "NYC").text, "New York City")
    }
    
    func testShellSnippetReceivesFillInValuesAsData() {
        let s = snippet("echo {{fill:Name}}", type: .shellScript)
        XCTAssertEqual(evaluator.fillInFields(for: s, allSnippets: [s], groups: []).map(\.label), ["Name"])
        XCTAssertEqual(evaluator.evaluate(snippet: s, fillInValues: ["fill_Name": "Bob"]).text, "Bob")
        for hostile in ["$(echo pwned)", "`echo pwned`", "; echo pwned", "a'b\"c"] {
            XCTAssertEqual(evaluator.evaluate(snippet: s, fillInValues: ["fill_Name": hostile]).text, hostile)
        }
    }
    
    func testNestedSnippetsAskForTheirFields() {
        let inner = snippet("Dear {{fill:Name}}", abbreviation: ";inner")
        let outer = snippet("{{snippet:;inner}}!", abbreviation: ";outer")
        XCTAssertEqual(evaluator.fillInFields(for: outer, allSnippets: [inner, outer], groups: []).map(\.label), ["Name"])
        XCTAssertEqual(evaluator.evaluate(snippet: outer, fillInValues: ["fill_Name": "Ann"], allSnippets: [inner, outer]).text, "Dear Ann!")
    }
    
    func testSelfReferencingSnippetEnds() {
        let loop = snippet("a{{snippet:;x}}")
        XCTAssertTrue(evaluator.evaluate(snippet: loop, allSnippets: [loop]).text.hasPrefix("a"))
        XCTAssertFalse(evaluator.runsAppleScript(loop, allSnippets: [loop], groups: []))
    }
    
    func testOptionalSectionMayContainMacros() {
        let s = snippet("{{opt:Date:On {{date:yyyy}} ok}}")
        XCTAssertEqual(evaluator.evaluate(snippet: s, fillInValues: ["opt_Date": "false"]).text, "")
    }
}

@MainActor
final class LibraryRegressionTests: XCTestCase {
    private var directory: URL!
    private var store: SnippetStore!
    
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("expandi-\(UUID().uuidString)")
        store = SnippetStore(directory: directory, syncsKeyboardMonitor: false)
        store.loadStarterSnippets()
    }
    
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }
    
    private func match(_ typed: String) -> SnippetMatch? {
        SnippetMatcher(snippets: store.snippets, groups: store.groups, settings: store.settings)
            .match(buffer: typed, lastTyped: String(typed.suffix(1)), frontmostApp: nil)
    }
    
    func testUnfinishedSnippetsNeverFire() {
        store.duplicateSnippet(store.snippets[0])
        XCTAssertNil(match("hello;"))
        store.updateGroup({ var g = store.groups[0]; g.prefix = ";"; return g }())
        let new = store.createSnippet(in: store.groups[0].id)
        XCTAssertEqual(store.trigger(for: new), "")
        XCTAssertNil(match("hello;"))
    }
    
    func testDestructiveActionsKeepARestorableCopy() throws {
        let mine = Snippet(title: "Mine", abbreviation: ";mine", content: "made today", groupId: store.groups[0].id)
        for (name, action) in [("empty", { self.store.startEmptyLibrary() }), ("starter", { self.store.loadStarterSnippets() }),
                               ("delete-all", { self.store.deleteAllSnippets() }), ("reset", { self.store.resetToDefaults() }),
                               ("reset", { self.store.wipeEverything(reOnboard: true) })] as [(String, () -> Void)] {
            store.loadStarterSnippets()
            store.addSnippet(mine)
            let before = Set(store.listSafetyCopies())
            action()
            XCTAssertFalse(store.snippets.contains { $0.abbreviation == ";mine" }, name)
            let copy = try XCTUnwrap(store.listSafetyCopies().first { !before.contains($0) }, name)
            XCTAssertTrue(copy.lastPathComponent.hasPrefix("before-\(name)-"))
            try store.restoreBackup(at: copy)
            XCTAssertTrue(store.snippets.contains { $0.abbreviation == ";mine" }, name)
        }
        XCTAssertLessThanOrEqual(store.listSafetyCopies().count, store.maxSafetyCopies)
    }
    
    func testLoadingSamplesKeepsSettings() {
        store.settings.quickSearchHotkey = "Cmd+Shift+E"
        store.loadStarterSnippets()
        XCTAssertEqual(store.settings.quickSearchHotkey, "Cmd+Shift+E")
    }
    
    func testFillInHistoryIsForgotten() {
        let id = store.snippets[0].id
        store.rememberFillInValues(["fill_Client": "Private"], for: id)
        store.permanentlyDeleteSnippet(id: id)
        XCTAssertTrue(store.lastFillInValues(for: id).isEmpty)
        let other = store.snippets[0].id
        store.rememberFillInValues(["fill_Client": "Private"], for: other)
        store.wipeEverything(reOnboard: false)
        XCTAssertTrue(store.lastFillInValues(for: other).isEmpty)
    }
    
    func testEditsAreSavedTogether() {
        var edited = store.snippets[0]
        edited.content = "changed"
        store.updateSnippet(edited)
        XCTAssertTrue(store.hasPendingSaves)
        store.flushPendingSaves()
        XCTAssertFalse(store.hasPendingSaves)
        let reloaded = SnippetStore(directory: directory, syncsKeyboardMonitor: false)
        XCTAssertEqual(reloaded.snippets.first { $0.id == edited.id }?.content, "changed")
    }
    
    func testDeletingAGroupKeepsWhatIsTyped() {
        store.addGroup(SnippetGroup(name: "Work", prefix: "w."))
        let group = store.groups.last!
        let s = Snippet(title: "A", abbreviation: "addr", content: "x", groupId: group.id)
        store.addSnippet(s)
        XCTAssertEqual(store.trigger(for: s), "w.addr")
        store.deleteGroup(id: group.id)
        let moved = store.snippets.first { $0.id == s.id }!
        XCTAssertTrue(store.trigger(for: moved).hasSuffix("w.addr"))
    }
    
    func testNewSnippetUsesDefaults() {
        store.settings.defaultDelimiterMode = "afterDelimiter"
        store.settings.defaultCaseSensitivity = "exactMatch"
        let s = store.createSnippet()
        XCTAssertEqual(s.delimiterMode, .afterDelimiter(keepDelimiter: true))
        XCTAssertEqual(s.caseSensitivity, .exactMatch)
    }
    
    func testImportedAbbreviationsWorkAsWritten() {
        var groups: [SnippetGroup] = [], snippets: [Snippet] = []
        for _ in 0..<2 {
            _ = Importer.shared.importCSV(csvString: "btw,by the way,BTW\n", into: &groups, existingSnippets: &snippets, resolutionMode: .keepBoth)
        }
        let matcher = SnippetMatcher(snippets: snippets, groups: groups, settings: AppSettings())
        XCTAssertEqual(matcher.match(buffer: "btw", lastTyped: "w", frontmostApp: nil)?.snippet.id, snippets[0].id)
        XCTAssertEqual(matcher.match(buffer: "2btw", lastTyped: "w", frontmostApp: nil)?.snippet.id, snippets[1].id)
    }
    
    func testImportedPopupKeepsItsDefault() {
        let macro = Importer.shared.convertLegacyMacros("%fillpopup:name=Size:Small:default=Medium:Large%")
        let field = MacroEvaluator().extractFillInFields(from: macro).first
        XCTAssertEqual(field?.options, ["Small", "Medium", "Large"])
        XCTAssertEqual(field?.defaultValue, "Medium")
    }
    
    func testReadsUTF16AndLatin1Files() throws {
        XCTAssertEqual(try Importer.decodeText("caffè".data(using: .utf16)!), "caffè")
        XCTAssertEqual(try Importer.decodeText("caffè".data(using: .windowsCP1252)!), "caffè")
        XCTAssertEqual(try Importer.decodeText("caffè".data(using: .utf8)!), "caffè")
    }
    
    func testDailyCountsIncludeEmptyDays() {
        var stats = ExpansionStats()
        stats.dailyExpansions = [ExpansionStats.dayKey(for: Date()): 4]
        let days = stats.recentDays(30)
        XCTAssertEqual(days.count, 30)
        XCTAssertEqual(days.last?.count, 4)
        XCTAssertEqual(days.dropLast().reduce(0) { $0 + $1.count }, 0)
    }
}

@MainActor
final class TypingRegressionTests: XCTestCase {
    /// Stands in for the app being typed in.
    private final class Recorder: KeyboardMonitorDelegate, @unchecked Sendable {
        var matches: [SnippetMatch] = []
        var undos: [PendingUndo] = []
        func keyboardMonitorDidMatchSnippet(_ match: SnippetMatch) { matches.append(match) }
        func keyboardMonitorDidRequestUndo(_ undo: PendingUndo) { undos.append(undo) }
    }
    
    private var monitor: KeyboardMonitor!
    private var recorder: Recorder!
    private var sent = ""
    
    override func setUp() async throws {
        monitor = KeyboardMonitor()
        recorder = Recorder()
        sent = ""
        monitor.delegate = recorder
        monitor.canHoldOverride = true
        monitor.sendKey = { [unowned self] in self.sent += Self.text(of: $0.event) }
        let group = SnippetGroup(name: "G", prefix: "")
        monitor.updateCache(snippets: [
            Snippet(title: "Now", abbreviation: ";a", content: "A", groupId: group.id),
            Snippet(title: "Later", abbreviation: ";b", content: "B", groupId: group.id, delimiterMode: .afterDelimiter(keepDelimiter: true)),
        ], groups: [group], settings: AppSettings())
    }
    
    private static func text(of event: CGEvent) -> String {
        var length = 0
        var chars = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &chars)
        return String(utf16CodeUnits: chars, count: length)
    }
    
    private func key(_ text: String, code: CGKeyCode = 0, flags: CGEventFlags = []) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
        var chars = Array(text.utf16)
        event.keyboardSetUnicodeString(stringLength: chars.count, unicodeString: &chars)
        event.flags = flags
        return event
    }
    
    /// Types like the event tap does: keys are kept back during a hold.
    private func type(_ text: String) {
        for character in text {
            let event = key(String(character))
            if monitor.isHolding { monitor.hold(HeldKey(event: event)) }
            else if monitor.handleKey(event) { sent += String(character) }
        }
    }
    
    func testKeysTypedDuringAnExpansionComeAfterIt() {
        type(";a then")
        XCTAssertEqual(recorder.matches.count, 1)
        XCTAssertEqual(sent, ";a")
        monitor.endHold()
        XCTAssertEqual(sent, ";a then")
        XCTAssertFalse(monitor.isHolding)
    }
    
    func testHeldKeysCanTriggerTheNextExpansion() {
        type(";a;a!")
        monitor.endHold()
        XCTAssertEqual(recorder.matches.count, 2)
        XCTAssertTrue(monitor.isHolding, "the rest waits for the second expansion")
        XCTAssertEqual(sent, ";a;a")
        monitor.endHold()
        XCTAssertEqual(sent, ";a;a!")
    }
    
    func testDelimiterIsHeldAndNotCounted() throws {
        type(";b x")
        XCTAssertEqual(sent, ";b", "the space must not reach the app before the expansion")
        let match = try XCTUnwrap(recorder.matches.first)
        XCTAssertEqual(match.backspaceCount, 2)
        XCTAssertNil(match.delimiterToReinsert)
        monitor.endHold(sending: match.heldDelimiter)
        XCTAssertEqual(sent, ";b x")
    }
    
    func testWithoutAnEventTapTheDelimiterIsDeletedAndPastedBack() throws {
        monitor.canHoldOverride = false
        type(";b ")
        let match = try XCTUnwrap(recorder.matches.first)
        XCTAssertFalse(monitor.isHolding)
        XCTAssertEqual(match.backspaceCount, 3)
        XCTAssertEqual(match.delimiterToReinsert, " ")
    }
    
    func testOptionBackspaceForgetsTheWord() {
        type(";")
        XCTAssertTrue(monitor.handleKey(key("\u{7F}", code: 51, flags: .maskAlternate)))
        type("a")
        XCTAssertTrue(recorder.matches.isEmpty)
    }
    
    func testBackspaceUndoIsArmedBeforeHeldKeysAreSent() {
        type(";a")
        monitor.hold(HeldKey(event: key("\u{7F}", code: 51)))
        monitor.endHold(thenArm: PendingUndo(insertedLength: 1, originalText: ";a", expiresAt: Date().addingTimeInterval(5)))
        XCTAssertEqual(recorder.undos.count, 1)
    }
    
    func testClickDuringAnExpansionIsNoticed() {
        monitor.handleClick()
        type(";a")
        XCTAssertFalse(monitor.clickedWhileHolding, "only clicks after the match count")
        monitor.handleClick()
        monitor.beginHold()
        XCTAssertTrue(monitor.clickedWhileHolding)
        monitor.endHold()
        type(";a")
        XCTAssertFalse(monitor.clickedWhileHolding)
    }
    
    func testInjectionOrder() {
        let pasteboard = NSPasteboard(name: .init("expandi-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        
        let log = OSAllocatedUnfairLock(initialState: [String]())
        // The pasteboard is only read, on the injector's own queue, while the injector waits
        nonisolated(unsafe) let board = pasteboard
        let injector = TextInjector(pasteboard: pasteboard) { event in
            guard event.type == .keyDown, TextInjector.isSynthetic(event) else { return }
            switch event.getIntegerValueField(.keyboardEventKeycode) {
            case 0x33: log.withLock { $0.append("delete") }
            case 0x30: log.withLock { $0.append("tab") }
            case 0x09: log.withLock { $0.append("paste " + (board.string(forType: .string) ?? "")) }
            case 0x7B: log.withLock { $0.append("left") }
            default: break
            }
        }
        let done = expectation(description: "injected")
        injector.inject(steps: [.text("A", rtf: nil), .key("tab"), .text("BC", rtf: nil)], backspaceCount: 2,
                        cursorOffsetFromEnd: 1, clipboardRestoreDelayMs: 100) { done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(log.withLock { $0 }, ["delete", "delete", "paste A", "tab", "paste BC", "left"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(pasteboard.string(forType: .string), "mine")
    }
    
    func testLongUndoIsQuick() {
        let deletes = OSAllocatedUnfairLock(initialState: 0)
        let injector = TextInjector(pasteboard: NSPasteboard(name: .init("expandi-undo"))) { event in
            if event.type == .keyDown { deletes.withLock { $0 += 1 } }
        }
        let done = expectation(description: "undone")
        let start = Date()
        injector.inject(steps: [], backspaceCount: 1_000) { done.fulfill() }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(deletes.withLock { $0 }, 1_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
    
    func testOverlappingExpansionsKeepTheUsersClipboard() {
        let pasteboard = NSPasteboard(name: .init("expandi-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        let keeper = ClipboardKeeper(pasteboard: pasteboard)
        let first = keeper.lend("one")
        let second = keeper.lend("two")
        XCTAssertEqual(keeper.userText(), "mine")
        keeper.giveBack(first)
        XCTAssertEqual(pasteboard.string(forType: .string), "two")
        keeper.giveBack(second)
        XCTAssertEqual(pasteboard.string(forType: .string), "mine")
        
        // Something copied in the meantime wins
        let third = keeper.lend("three")
        pasteboard.clearContents()
        pasteboard.setString("newer", forType: .string)
        keeper.giveBack(third)
        XCTAssertEqual(pasteboard.string(forType: .string), "newer")
    }
}
