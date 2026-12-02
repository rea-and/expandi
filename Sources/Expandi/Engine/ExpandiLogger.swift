import Foundation
import os

/// Logging goes to the unified system log (Console.app, subsystem "app.expandi.Expandi").
/// Debug-level messages are not persisted by macOS, so per-keystroke logging costs nothing in
/// normal use and nothing about what the user types is written to disk.
public enum ExpandiLog {
    static let logger = Logger(subsystem: "app.expandi.Expandi", category: "general")

    /// Removes the world-readable /tmp log written by earlier versions, if it is ours.
    public static func removeLegacyLogFile() {
        let path = "/tmp/expandi_debug.log"
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { return }
        try? FileManager.default.removeItem(atPath: path)
    }
}

public func logExpandi(_ message: String) {
    ExpandiLog.logger.debug("\(message, privacy: .public)")
}

public func logExpandiError(_ message: String) {
    ExpandiLog.logger.error("\(message, privacy: .public)")
}
