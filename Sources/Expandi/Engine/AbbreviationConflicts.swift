import Foundation

/// Problems that stop an abbreviation from ever expanding, or make it ambiguous.
public enum AbbreviationIssue: Equatable, Sendable {
    case empty
    /// Another active snippet has the same full abbreviation.
    case duplicate(of: Snippet)
    /// An immediate snippet fires while this abbreviation is still being typed (";sig" blocks ";sig2").
    case shadowed(by: Snippet)

    public var message: String {
        switch self {
        case .empty:
            return "Set an abbreviation to enable this snippet."
        case .duplicate(let other):
            return "Same abbreviation as “\(other.title)”."
        case .shadowed(let other):
            return "Never expands: “\(other.abbreviation)” (\(other.title)) expands first while you type this."
        }
    }
}

public enum AbbreviationConflicts {
    public static func issues(
        for snippet: Snippet,
        among snippets: [Snippet],
        groups: [SnippetGroup],
        requireWordStart: Bool = false
    ) -> [AbbreviationIssue] {
        let groupsById = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func full(_ s: Snippet) -> String {
            s.effectiveAbbreviation(withGroupPrefix: groupsById[s.groupId]?.prefix ?? "").lowercased()
        }
        func isActive(_ s: Snippet) -> Bool {
            !s.isDeleted && (groupsById[s.groupId]?.isEnabled ?? true)
        }

        guard !snippet.abbreviation.isEmpty else { return [.empty] }
        let mine = full(snippet)
        var issues: [AbbreviationIssue] = []

        for other in snippets where other.id != snippet.id && isActive(other) && !other.abbreviation.isEmpty {
            let theirs = full(other)
            if theirs == mine {
                issues.append(.duplicate(of: other))
                continue
            }
            guard other.delimiterMode.isImmediate, theirs.count <= mine.count else { continue }
            // Typed text after each keystroke of `mine`; delimiter snippets also wait for the delimiter
            // after the last character, so the complete abbreviation is exposed too.
            let lastPrefixLength = snippet.delimiterMode.isImmediate ? mine.count - 1 : mine.count
            guard lastPrefixLength >= theirs.count else { continue }
            for length in theirs.count...lastPrefixLength where String(mine.prefix(length)).hasSuffix(theirs) {
                if requireWordStart, length > theirs.count {
                    // With word-start matching, a match in the middle of a word doesn't fire.
                    let before = mine[mine.index(mine.startIndex, offsetBy: length - theirs.count - 1)]
                    if before.isLetter || before.isNumber { continue }
                }
                issues.append(.shadowed(by: other))
                break
            }
        }
        return issues
    }
}
