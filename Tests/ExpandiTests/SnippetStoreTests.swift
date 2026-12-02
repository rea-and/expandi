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
