import XCTest
@testable import Expandi

@MainActor
final class SnippetStoreTests: XCTestCase {
    func testStoreUsesInjectedDirectory() {
        let dir = TestSupport.makeTempDirectory()
        let store = TestSupport.makeStore(in: dir)
        store.startEmptyLibrary()
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("snippets.json").path))
        XCTAssertNotEqual(dir.standardizedFileURL, SnippetStore.defaultDirectory.standardizedFileURL)
    }

    func testFactoryResetAndDeleteAll() {
        let store = TestSupport.makeStore()
        store.resetToDefaults()
        XCTAssertFalse(store.snippets.isEmpty)
        XCTAssertFalse(store.groups.isEmpty)

        store.deleteAllSnippets()
        XCTAssertTrue(store.snippets.isEmpty)
        XCTAssertFalse(store.groups.isEmpty)

        store.wipeEverything(reOnboard: true)
        XCTAssertTrue(store.snippets.isEmpty)
        XCTAssertTrue(store.groups.isEmpty)
        XCTAssertFalse(store.settings.hasCompletedOnboarding)
    }

    func testOnboardingEmptyAndStarter() {
        let store = TestSupport.makeStore()
        store.startEmptyLibrary()
        XCTAssertTrue(store.snippets.isEmpty)
        XCTAssertEqual(store.groups.count, 1)
        XCTAssertEqual(store.groups.first?.name, "General")
        XCTAssertTrue(store.settings.hasCompletedOnboarding)

        store.loadStarterSnippets()
        XCTAssertGreaterThan(store.snippets.count, 10)
        XCTAssertGreaterThan(store.groups.count, 3)
        XCTAssertTrue(store.settings.hasCompletedOnboarding)
    }

    func testDataPersistsAcrossReload() {
        let dir = TestSupport.makeTempDirectory()
        let store = TestSupport.makeStore(in: dir)
        store.startEmptyLibrary()
        let gid = store.groups[0].id
        store.addSnippet(Snippet(title: "Keep", abbreviation: ";keep", content: "kept", groupId: gid))

        let reloaded = TestSupport.makeStore(in: dir)
        XCTAssertEqual(reloaded.snippets.map(\.abbreviation), [";keep"])
    }
}

final class SettingsDefaultsTests: XCTestCase {
    func testLaunchAtLoginIsOptIn() throws {
        XCTAssertFalse(AppSettings().launchAtLogin)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(decoded.launchAtLogin)
    }
}

@MainActor
final class UsageSaveBatchingTests: XCTestCase {
    func testUsageIsBatchedAndFlushed() throws {
        let dir = TestSupport.makeTempDirectory()
        let store = TestSupport.makeStore(in: dir)
        store.startEmptyLibrary()
        let s = Snippet(title: "a", abbreviation: ";a", content: "abc", groupId: store.groups[0].id)
        store.addSnippet(s)

        for _ in 0..<5 { store.recordSnippetUsage(snippetId: s.id, abbreviationLength: 2, expandedLength: 3) }
        XCTAssertTrue(store.hasPendingSaves)
        XCTAssertEqual(TestSupport.makeStore(in: dir).stats.totalExpansions, 0, "Not written yet")

        store.flushPendingSaves()
        XCTAssertFalse(store.hasPendingSaves)
        let reloaded = TestSupport.makeStore(in: dir)
        XCTAssertEqual(reloaded.stats.totalExpansions, 5)
        XCTAssertEqual(reloaded.snippets.first?.usageCount, 5)
    }
}

@MainActor
final class GroupDeletionTests: XCTestCase {
    func testDeletingLastGroupKeepsSnippetsInAGroup() {
        let store = TestSupport.makeStore()
        store.startEmptyLibrary()
        let only = store.groups[0]
        store.addSnippet(Snippet(title: "a", abbreviation: ";a", content: "", groupId: only.id))
        store.deleteGroup(id: only.id)
        XCTAssertEqual(store.groups.count, 1)
        XCTAssertNotEqual(store.groups[0].id, only.id)
        XCTAssertEqual(store.snippets[0].groupId, store.groups[0].id)
    }
}

@MainActor
final class FillInMemoryTests: XCTestCase {
    func testRemembersNonDateValuesAcrossReload() {
        let dir = TestSupport.makeTempDirectory()
        let store = TestSupport.makeStore(in: dir)
        let id = UUID()
        store.rememberFillInValues(["fill_Name": "Sarah", "date_When": "2026-01-01"], for: id)
        let reloaded = TestSupport.makeStore(in: dir)
        XCTAssertEqual(reloaded.lastFillInValues(for: id), ["fill_Name": "Sarah"])

        reloaded.clearFillInHistory()
        XCTAssertEqual(reloaded.lastFillInValues(for: id), [:])
    }

    func testDisabledSettingRemembersNothing() {
        let store = TestSupport.makeStore()
        store.settings.rememberFillInValues = false
        let id = UUID()
        store.rememberFillInValues(["fill_Name": "x"], for: id)
        store.settings.rememberFillInValues = true
        XCTAssertEqual(store.lastFillInValues(for: id), [:])
    }
}
