import XCTest
@testable import Expandi

@MainActor
final class PersistenceSafetyTests: XCTestCase {
    func testCorruptSnippetsFileIsQuarantinedNotOverwritten() throws {
        let dir = TestSupport.makeTempDirectory()
        let store = TestSupport.makeStore(in: dir)
        store.startEmptyLibrary()

        let snippetsURL = dir.appendingPathComponent("snippets.json")
        let garbage = Data("{ not json".utf8)
        try garbage.write(to: snippetsURL)

        let reloaded = TestSupport.makeStore(in: dir)
        XCTAssertEqual(reloaded.quarantinedFiles.count, 1)
        let moved = try XCTUnwrap(reloaded.quarantinedFiles.first)
        XCTAssertEqual(try Data(contentsOf: moved), garbage, "Original bytes must be preserved")
        XCTAssertTrue(reloaded.snippets.isEmpty, "Must not replace the library with the starter pack")
        XCTAssertFalse(reloaded.groups.isEmpty)
    }

    func testSnippetWithMissingAndUnknownFieldsStillLoads() throws {
        let json = #"[{"title":"Old","abbreviation":";old","content":"hi","futureField":42}]"#
        let decoded = try JSONDecoder().decode([Snippet].self, from: Data(json.utf8))
        XCTAssertEqual(decoded.first?.abbreviation, ";old")
        XCTAssertEqual(decoded.first?.type, .plainText)
        XCTAssertEqual(decoded.first?.delimiterMode, .immediate)
    }

    func testDailyBackupIsWrittenAndPruned() throws {
        let store = TestSupport.makeStore()
        store.loadStarterSnippets()
        XCTAssertEqual(store.listBackups().count, 1)

        let day: TimeInterval = 86_400
        for i in 1...20 {
            store.backUpLibraryIfNeeded(now: Date().addingTimeInterval(Double(i) * day))
        }
        XCTAssertEqual(store.listBackups().count, store.maxBackups)
    }

    func testRestoreBackupReplacesLibrary() throws {
        let store = TestSupport.makeStore()
        store.loadStarterSnippets()
        let original = store.snippets.count
        let backup = try XCTUnwrap(store.listBackups().first)

        store.deleteAllSnippets()
        XCTAssertTrue(store.snippets.isEmpty)
        try store.restoreBackup(at: backup)
        XCTAssertEqual(store.snippets.count, original)
    }
}
