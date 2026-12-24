import Foundation

public struct ExpandiPackage: Codable, Sendable {
    public let app: String
    public let version: String
    public let exportedAt: Date
    public let groups: [SnippetGroup]
    public let snippets: [Snippet]
    
    public init(groups: [SnippetGroup], snippets: [Snippet]) {
        self.app = "Expandi"
        self.version = "1.0.0"
        self.exportedAt = Date()
        self.groups = groups
        self.snippets = snippets
    }
}

public final class Exporter: Sendable {
    public static let shared = Exporter()
    
    public init() {}
    
    /// Exports all groups and non-deleted snippets as a JSON package
    public func exportJSON(groups: [SnippetGroup], snippets: [Snippet], includeDeleted: Bool = false) throws -> Data {
        let activeSnippets = snippets.filter { includeDeleted || !$0.isDeleted }
        let package = ExpandiPackage(groups: groups, snippets: activeSnippets)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(package)
    }
    
    /// Exports snippets and their group names as a CSV string
    public func exportCSV(groups: [SnippetGroup], snippets: [Snippet]) -> String {
        let groupMap = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let activeSnippets = snippets.filter { !$0.isDeleted }
        
        var csv = "Abbreviation,Title,Content,Group,Tags,Type,DelimiterMode,CaseSensitivity,Notes\n"
        
        for snippet in activeSnippets {
            let groupName = groupMap[snippet.groupId]?.name ?? "Default"
            let tags = snippet.tags.joined(separator: ";")
            let delimMode: String
            switch snippet.delimiterMode {
            case .immediate: delimMode = "immediate"
            case .afterDelimiter(let keep): delimMode = keep ? "delimiter" : "delimiter-discard"
            }
            
            let row = [
                // CSV has no column for the group's prefix, so write what is actually typed.
                escapeCSV(snippet.trigger(withGroupPrefix: groupMap[snippet.groupId]?.prefix ?? "")),
                escapeCSV(snippet.title),
                escapeCSV(snippet.content),
                escapeCSV(groupName),
                escapeCSV(tags),
                escapeCSV(snippet.type.rawValue),
                escapeCSV(delimMode),
                escapeCSV(snippet.caseSensitivity.rawValue),
                escapeCSV(snippet.notes)
            ].joined(separator: ",")
            
            csv.append(row + "\n")
        }
        
        return csv
    }
    
    /// Characters that make spreadsheet apps treat a cell as a formula.
    static let formulaTriggers: Set<Character> = ["=", "+", "-", "@", "\t", "\r"]
    
    private func escapeCSV(_ value: String) -> String {
        var escaped = value
        // Neutralise formulas when the file is opened in Excel/Numbers; the importer strips this quote again.
        if let first = escaped.first, Self.formulaTriggers.contains(first) {
            escaped = "'" + escaped
        }
        if escaped.contains("\"") || escaped.contains(",") || escaped.contains("\n") || escaped.contains("\r") {
            escaped = escaped.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return escaped
    }
}
