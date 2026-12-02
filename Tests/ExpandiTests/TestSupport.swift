import Foundation
@testable import Expandi

enum TestSupport {
    /// A fresh, empty directory under the system temp folder. Never the user's library.
    static func makeTempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExpandiTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    static func makeStore(in directory: URL? = nil) -> SnippetStore {
        SnippetStore(directory: directory ?? makeTempDirectory(), syncsKeyboardMonitor: false)
    }

    static var resourcesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources", isDirectory: true)
    }

    static func formatted(_ date: Date, _ format: String) -> String {
        let f = DateFormatter()
        f.dateFormat = format
        return f.string(from: date)
    }
}
