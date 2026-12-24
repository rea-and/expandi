import Foundation
import SwiftUI
import Combine

public enum SidebarSelection: Hashable, Sendable {
    case all
    case favorites
    case recent
    case templates
    case group(UUID)
    case tag(String)
    case trash
}

@MainActor
public final class AppState: ObservableObject {
    public static let shared = AppState()
    
    @Published public var selectedSidebarItem: SidebarSelection = .all
    @Published public var selectedSnippetId: UUID? = nil
    @Published public var searchText: String = ""
    @Published public var typeFilter: SnippetType? = nil
    @Published public var sortOrder: SortOrder = .abbreviation
    @Published public var activeSheet: ActiveSheet? = nil
    
    public enum SortOrder: String, CaseIterable, Identifiable {
        case abbreviation = "Abbreviation"
        case title = "Title"
        case mostUsed = "Most Used"
        case recentlyUsed = "Recently Used"
        case dateCreated = "Date Created"
        
        public var id: String { rawValue }
    }
    
    public enum ActiveSheet: Identifiable {
        case settings
        case stats
        case importExport
        case permissions
        case onboarding
        
        public var id: String {
            switch self {
            case .settings: return "settings"
            case .stats: return "stats"
            case .importExport: return "importExport"
            case .permissions: return "permissions"
            case .onboarding: return "onboarding"
            }
        }
    }
    
    public init() {}
    
    /// Creates a snippet in `groupId`, or in the group being viewed, and shows it in the editor.
    public func createSnippet(in groupId: UUID? = nil, store: SnippetStore = .shared) {
        var target = groupId
        if target == nil, case .group(let selected) = selectedSidebarItem { target = selected }
        let snippet = store.createSnippet(in: target)
        
        // Make sure the new snippet is in the list: it can't be in Favorites, a tag, the trash or a search.
        if selectedSidebarItem != .group(snippet.groupId) { selectedSidebarItem = groupId == nil ? .all : .group(snippet.groupId) }
        searchText = ""
        typeFilter = nil
        selectedSnippetId = snippet.id
    }
}
