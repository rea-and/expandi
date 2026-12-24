import Foundation
import Combine

/// Ranks snippets for Quick Search: exact abbreviation first, then abbreviation and title prefixes,
/// then matches anywhere. Ties go to the most used, then most recently used.
public enum QuickSearchRanking {
    public static func score(_ snippet: Snippet, trigger: String? = nil, query q: String) -> Int {
        let abbr = (trigger ?? snippet.abbreviation).lowercased()
        let title = snippet.title.lowercased()
        if abbr == q || snippet.abbreviation.lowercased() == q { return 100 }
        if abbr.hasPrefix(q) { return 80 }
        if title.hasPrefix(q) { return 60 }
        if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { return 50 }
        if abbr.contains(q) { return 40 }
        if title.contains(q) { return 30 }
        if snippet.tags.contains(where: { $0.lowercased().contains(q) }) { return 20 }
        if snippet.content.lowercased().contains(q) { return 10 }
        return 0
    }

    public static func rank(_ snippets: [Snippet], groups: [SnippetGroup] = [], query: String) -> [Snippet] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let active = snippets.filter { !$0.isDeleted }
        guard !q.isEmpty else {
            return active.sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
        }
        let prefixes = Dictionary(groups.map { ($0.id, $0.prefix) }, uniquingKeysWith: { a, _ in a })
        return active
            .map { ($0, score($0, trigger: $0.trigger(withGroupPrefix: prefixes[$0.groupId] ?? ""), query: q)) }
            .filter { $0.1 > 0 }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                if a.0.usageCount != b.0.usageCount { return a.0.usageCount > b.0.usageCount }
                return (a.0.lastUsedAt ?? .distantPast) > (b.0.lastUsedAt ?? .distantPast)
            }
            .map(\.0)
    }
}

/// State of the Quick Search panel, shared with AppDelegate so keyboard navigation works
/// even while the search field has focus.
@MainActor
public final class QuickSearchModel: ObservableObject {
    @Published public var query: String = "" { didSet { selectedIndex = 0 } }
    @Published public var selectedIndex: Int = 0
    /// Goes up each time the panel opens, so the view can put the focus back in the search field.
    @Published public private(set) var openCount = 0

    private let store: SnippetStore

    public init(store: SnippetStore = .shared) {
        self.store = store
    }

    public var results: [Snippet] { QuickSearchRanking.rank(store.snippets, groups: store.groups, query: query) }

    public var selected: Snippet? {
        let list = results
        guard !list.isEmpty else { return nil }
        return list[max(0, min(selectedIndex, list.count - 1))]
    }

    public func moveSelection(by delta: Int) {
        let count = results.count
        guard count > 0 else { return }
        selectedIndex = max(0, min(count - 1, min(selectedIndex, count - 1) + delta))
    }

    public func reset() {
        query = ""
        selectedIndex = 0
        openCount += 1
    }
}
