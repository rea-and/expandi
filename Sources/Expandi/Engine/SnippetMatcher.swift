import Foundation

/// Precomputed lookup used on every keystroke. Built once whenever snippets, groups or settings
/// change, so the event tap does a dictionary lookup instead of scanning every snippet.
public struct SnippetMatcher: Sendable {
    struct Entry: Sendable {
        let snippet: Snippet
        let fullAbbreviation: String
        let excludedApps: Set<String>
    }

    /// Entries keyed by the lowercased last character of their full abbreviation, longest first.
    private let immediateIndex: [String: [Entry]]
    private let delimiterIndex: [String: [Entry]]
    private let delimiters: Set<String>
    public let isEnabled: Bool
    private let requireWordStart: Bool
    public let excludedApps: Set<String>

    public init(snippets: [Snippet] = [], groups: [SnippetGroup] = [], settings: AppSettings = AppSettings()) {
        let groupsById = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var immediate: [String: [Entry]] = [:]
        var delimited: [String: [Entry]] = [:]

        for snippet in snippets where !snippet.isDeleted {
            let group = groupsById[snippet.groupId]
            // If group exists, ensure it is enabled; if group doesn't exist, allow fallback
            if let group, !group.isEnabled { continue }
            // Empty for unfinished snippets, which must never fire
            let full = snippet.trigger(withGroupPrefix: group?.prefix ?? "")
            guard let last = full.last else { continue }
            let entry = Entry(snippet: snippet, fullAbbreviation: full, excludedApps: Set(group?.excludedApps ?? []))
            let key = last.lowercased()
            if snippet.delimiterMode.isImmediate {
                immediate[key, default: []].append(entry)
            } else {
                delimited[key, default: []].append(entry)
            }
        }
        // Longest abbreviation wins when several match (";sig2" beats ";sig" no matter the list order).
        let longestFirst: ([Entry]) -> [Entry] = { $0.sorted { $0.fullAbbreviation.count > $1.fullAbbreviation.count } }
        self.immediateIndex = immediate.mapValues(longestFirst)
        self.delimiterIndex = delimited.mapValues(longestFirst)
        self.delimiters = Set(settings.delimiters)
        self.isEnabled = settings.isExpansionEnabled
        self.requireWordStart = settings.requireWordStart
        self.excludedApps = Set(settings.excludedAppBundleIds)
    }

    /// Keyboard events report Return as "\r" and keypad Enter as U+0003, while delimiter lists use "\n".
    public static func normalizeTyped(_ typed: String) -> String {
        switch typed {
        case "\r", "\r\n", "\u{3}": return "\n"
        default: return typed
        }
    }
    
    public func match(buffer: String, lastTyped: String, frontmostApp: String?) -> SnippetMatch? {
        guard isEnabled else { return nil }
        if let app = frontmostApp, excludedApps.contains(app) { return nil }

        // Immediate snippets: the abbreviation ends with what was just typed.
        if let last = buffer.last {
            for entry in immediateIndex[last.lowercased()] ?? [] {
                guard allowed(entry, in: frontmostApp),
                      let matched = Self.suffixMatch(entry, in: buffer),
                      startsWord(matched, in: buffer) else { continue }
                return SnippetMatch(snippet: entry.snippet, typedAbbreviation: matched,
                                    backspaceCount: matched.count, keepDelimiter: false)
            }
        }

        // Delimiter snippets: a delimiter was just typed right after the abbreviation.
        if delimiters.contains(lastTyped) {
            let beforeDelimiter = String(buffer.dropLast(lastTyped.count))
            if let last = beforeDelimiter.last {
                for entry in delimiterIndex[last.lowercased()] ?? [] {
                    guard allowed(entry, in: frontmostApp),
                          let matched = Self.suffixMatch(entry, in: beforeDelimiter),
                          startsWord(matched, in: beforeDelimiter),
                          case .afterDelimiter(let keep) = entry.snippet.delimiterMode else { continue }
                    // The delimiter is already in the document, so it is always deleted with the
                    // abbreviation and typed again after the expansion when it should be kept.
                    return SnippetMatch(snippet: entry.snippet, typedAbbreviation: matched,
                                        backspaceCount: matched.count + lastTyped.count,
                                        keepDelimiter: keep,
                                        typedDelimiter: lastTyped)
                }
            }
        }
        return nil
    }

    /// With "word start" on, the character before the abbreviation must be a space, punctuation,
    /// or nothing (the buffer resets on clicks and app switches, so its start counts as a boundary).
    private func startsWord(_ matched: String, in buffer: String) -> Bool {
        guard requireWordStart else { return true }
        let before = buffer.dropLast(matched.count)
        guard let previous = before.last else { return true }
        return !(previous.isLetter || previous.isNumber)
    }
    
    private func allowed(_ entry: Entry, in app: String?) -> Bool {
        guard let app else { return true }
        return !entry.excludedApps.contains(app)
    }

    private static func suffixMatch(_ entry: Entry, in buffer: String) -> String? {
        let abbr = entry.fullAbbreviation
        guard buffer.count >= abbr.count else { return nil }
        let suffix = String(buffer.suffix(abbr.count))
        switch entry.snippet.caseSensitivity {
        case .exactMatch:
            return suffix == abbr ? suffix : nil
        case .adaptCase, .ignoreCase:
            return suffix.caseInsensitiveCompare(abbr) == .orderedSame ? suffix : nil
        }
    }
}
