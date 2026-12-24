import Foundation
import Combine

@MainActor
public final class SnippetStore: ObservableObject {
    public static let shared = SnippetStore()
    
    @Published public var snippets: [Snippet] = []
    @Published public var groups: [SnippetGroup] = []
    @Published public var settings: AppSettings = AppSettings()
    @Published public var stats: ExpansionStats = ExpansionStats()
    
    private let fileManager = FileManager.default
    private let appSupportDir: URL
    private let snippetsURL: URL
    private let groupsURL: URL
    private let settingsURL: URL
    private let statsURL: URL
    private let fillInHistoryURL: URL
    /// Last values typed into each snippet's fill-in fields: snippet id → field id → value.
    private var fillInHistory: [String: [String: String]] = [:]
    /// When false, the store never pushes its data into the global KeyboardMonitor (used by tests).
    private let syncsKeyboardMonitor: Bool
    
    public static var defaultDirectory: URL {
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return baseDir.appendingPathComponent("Expandi", isDirectory: true)
    }
    
    public convenience init() {
        self.init(directory: SnippetStore.defaultDirectory)
    }
    
    /// Creates a store backed by `directory`. Tests pass a temporary directory so they never touch the user's library.
    public init(directory: URL, syncsKeyboardMonitor: Bool = true) {
        self.syncsKeyboardMonitor = syncsKeyboardMonitor
        self.appSupportDir = directory
        self.snippetsURL = appSupportDir.appendingPathComponent("snippets.json")
        self.groupsURL = appSupportDir.appendingPathComponent("groups.json")
        self.settingsURL = appSupportDir.appendingPathComponent("settings.json")
        self.statsURL = appSupportDir.appendingPathComponent("stats.json")
        self.fillInHistoryURL = appSupportDir.appendingPathComponent("fillin-history.json")
        
        createDirectoryIfNeeded()
        loadData()
    }
    
    private func createDirectoryIfNeeded() {
        if !fileManager.fileExists(atPath: appSupportDir.path) {
            try? fileManager.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        }
    }
    
    // MARK: - Persistence
    
    /// Files that existed but could not be read on the last load. They are moved aside, never overwritten.
    @Published public private(set) var quarantinedFiles: [URL] = []
    
    public var backupsDirectory: URL { appSupportDir.appendingPathComponent("Backups", isDirectory: true) }
    public let maxBackups = 14
    
    private enum LoadOutcome<T> {
        case missing
        case loaded(T)
        case unreadable
    }
    
    private func load<T: Decodable>(_ type: T.Type, from url: URL) -> LoadOutcome<T> {
        guard fileManager.fileExists(atPath: url.path) else { return .missing }
        do {
            let data = try Data(contentsOf: url)
            return .loaded(try JSONDecoder().decode(T.self, from: data))
        } catch {
            logExpandiError("SnippetStore: could not read \(url.lastPathComponent): \(error)")
            quarantine(url)
            return .unreadable
        }
    }
    
    /// Moves an unreadable file aside so a later save can never overwrite the user's data.
    private func quarantine(_ url: URL) {
        let stamp = Self.timestampFormatter.string(from: Date())
        let dest = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).unreadable-\(stamp)")
        do {
            try fileManager.moveItem(at: url, to: dest)
            quarantinedFiles.append(dest)
        } catch {
            logExpandiError("SnippetStore: failed to quarantine \(url.lastPathComponent): \(error)")
        }
    }
    
    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()
    
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    
    public func loadData() {
        quarantinedFiles = []
        
        switch load(AppSettings.self, from: settingsURL) {
        case .loaded(let decoded): self.settings = decoded
        case .missing, .unreadable:
            self.settings = AppSettings()
            saveSettings()
        }
        
        switch load(ExpansionStats.self, from: statsURL) {
        case .loaded(let decoded): self.stats = decoded
        case .missing, .unreadable:
            self.stats = ExpansionStats()
            saveStats()
        }
        
        if case .loaded(let history) = load([String: [String: String]].self, from: fillInHistoryURL) {
            fillInHistory = history
        }
        
        let groupsOutcome = load([SnippetGroup].self, from: groupsURL)
        let snippetsOutcome = load([Snippet].self, from: snippetsURL)
        
        switch (groupsOutcome, snippetsOutcome) {
        case (.missing, .missing):
            // Genuine first run (or library deleted on purpose)
            if settings.hasCompletedOnboarding {
                let defaults = DefaultSnippets.generateDefaultData()
                self.groups = defaults.groups
                self.snippets = defaults.snippets
                saveAll()
            } else {
                // Keep empty until the user makes their choice in the Onboarding Welcome view
                self.groups = []
                self.snippets = []
                syncKeyboardMonitorCache()
            }
        default:
            // Keep whatever could be read. Unreadable files were moved aside, so nothing is lost.
            if case .loaded(let g) = groupsOutcome { self.groups = g } else { self.groups = [] }
            if case .loaded(let sn) = snippetsOutcome { self.snippets = sn } else { self.snippets = [] }
            if groups.isEmpty && !snippets.isEmpty {
                // Snippets survived but their groups did not: give them a home again.
                let fallback = SnippetGroup.emptyDefaultGroup
                groups = [fallback]
                for i in snippets.indices { snippets[i].groupId = fallback.id }
            }
            if (!groups.isEmpty || !snippets.isEmpty) && !self.settings.hasCompletedOnboarding {
                self.settings.hasCompletedOnboarding = true
                saveSettings()
            }
            if !quarantinedFiles.isEmpty {
                saveGroups()
                saveSnippets()
            }
            syncKeyboardMonitorCache()
        }
        
        backUpLibraryIfNeeded()
    }
    
    // MARK: - Backups
    
    /// Writes one JSON backup of the library per day into Backups/ and keeps the most recent `maxBackups`.
    public func backUpLibraryIfNeeded(now: Date = Date()) {
        guard !snippets.isEmpty || !groups.isEmpty else { return }
        let name = "library-\(Self.dayFormatter.string(from: now)).json"
        let url = backupsDirectory.appendingPathComponent(name)
        guard !fileManager.fileExists(atPath: url.path) else { return }
        do {
            try fileManager.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            let data = try Exporter.shared.exportJSON(groups: groups, snippets: snippets)
            try data.write(to: url, options: .atomic)
            pruneBackups()
        } catch {
            logExpandiError("SnippetStore: backup failed: \(error)")
        }
    }
    
    public func listBackups() -> [URL] {
        let files = (try? fileManager.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("library-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    
    private func pruneBackups() {
        for old in listBackups().dropFirst(maxBackups) {
            try? fileManager.removeItem(at: old)
        }
    }
    
    // MARK: - Safety Copies
    
    public let maxSafetyCopies = 10
    
    /// Copies made right before something replaced or deleted the library, newest first.
    public func listSafetyCopies() -> [URL] {
        let files = (try? fileManager.contentsOfDirectory(at: backupsDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("before-") && $0.pathExtension == "json" }
            .map { url in
                (url: url,
                 stamp: String(url.deletingPathExtension().lastPathComponent.suffix(15)),
                 written: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
            }
            // Names only go down to the second; the file date orders copies made within one
            .sorted { ($0.stamp, $0.written) > ($1.stamp, $1.written) }
            .map(\.url)
    }
    
    /// Saves the whole library, trash included, before a destructive action. The daily backup may be
    /// hours old by then. `action` names the file: "before-reset-20261224-130000.json".
    func saveSafetyCopy(before action: String) {
        guard !snippets.isEmpty else { return }
        do {
            try fileManager.createDirectory(at: backupsDirectory, withIntermediateDirectories: true)
            let data = try Exporter.shared.exportJSON(groups: groups, snippets: snippets, includeDeleted: true)
            let stamp = Self.timestampFormatter.string(from: Date())
            var url = backupsDirectory.appendingPathComponent("before-\(action)-\(stamp).json")
            if fileManager.fileExists(atPath: url.path) {
                url = backupsDirectory.appendingPathComponent("before-\(action)-\(UUID().uuidString.prefix(4))-\(stamp).json")
            }
            try data.write(to: url, options: .atomic)
            for old in listSafetyCopies().dropFirst(maxSafetyCopies) { try? fileManager.removeItem(at: old) }
        } catch {
            logExpandiError("SnippetStore: safety copy failed: \(error)")
        }
    }
    
    /// Replaces the current library with the contents of a backup. Today's state is backed up first.
    public func restoreBackup(at url: URL) throws {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let package = try decoder.decode(ExpandiPackage.self, from: data)
        saveSafetyCopy(before: "restore")
        self.groups = package.groups
        self.snippets = package.snippets
        saveGroups()
        saveSnippets()
    }
    
    public func saveAll() {
        syncKeyboardMonitorCache()
        saveGroups()
        saveSnippets()
        saveSettings()
        saveStats()
    }
    
    public func syncKeyboardMonitorCache() {
        guard syncsKeyboardMonitor else { return }
        KeyboardMonitor.shared.updateCache(snippets: snippets, groups: groups, settings: settings)
    }
    
    public func saveGroups() {
        syncKeyboardMonitorCache()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(groups)
            try data.write(to: groupsURL, options: .atomic)
        } catch {
            logExpandiError("SnippetStore: failed to save groups: \(error)")
        }
    }
    
    public func saveSnippets() {
        syncKeyboardMonitorCache()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snippets)
            try data.write(to: snippetsURL, options: .atomic)
            backUpLibraryIfNeeded()
        } catch {
            logExpandiError("SnippetStore: failed to save snippets: \(error)")
        }
    }
    
    public func saveSettings() {
        syncKeyboardMonitorCache()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try data.write(to: settingsURL, options: .atomic)
        } catch {
            logExpandiError("SnippetStore: failed to save settings: \(error)")
        }
    }
    
    public func saveStats() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(stats)
            try data.write(to: statsURL, options: .atomic)
        } catch {
            logExpandiError("SnippetStore: failed to save stats: \(error)")
        }
    }
    
    // MARK: - Snippet Management
    
    public func addSnippet(_ snippet: Snippet) {
        snippets.append(snippet)
        saveSnippets()
    }
    
    public func updateSnippet(_ snippet: Snippet) {
        if let index = snippets.firstIndex(where: { $0.id == snippet.id }) {
            var updated = snippet
            updated.updatedAt = Date()
            snippets[index] = updated
            // Called for every character typed in the editor: expand with the new version right away,
            // but write the file once typing pauses.
            syncKeyboardMonitorCache()
            scheduleEditSave()
        }
    }
    
    public func deleteSnippet(id: UUID) {
        if let index = snippets.firstIndex(where: { $0.id == id }) {
            snippets[index].isDeleted = true
            snippets[index].updatedAt = Date()
            saveSnippets()
        }
    }
    
    public func restoreSnippet(id: UUID) {
        if let index = snippets.firstIndex(where: { $0.id == id }) {
            snippets[index].isDeleted = false
            snippets[index].updatedAt = Date()
            saveSnippets()
        }
    }
    
    public func permanentlyDeleteSnippet(id: UUID) {
        snippets.removeAll { $0.id == id }
        pruneFillInHistory()
        saveSnippets()
    }
    
    public func emptyTrash() {
        snippets.removeAll { $0.isDeleted }
        pruneFillInHistory()
        saveSnippets()
    }
    
    public func duplicateSnippet(_ snippet: Snippet) -> Snippet {
        var duplicate = snippet
        duplicate.id = UUID()
        duplicate.title = "\(snippet.title) (Copy)"
        // Any extension of an immediate abbreviation (";sig2") could never fire, so the copy starts
        // without one and the editor asks for a new abbreviation.
        duplicate.abbreviation = ""
        duplicate.createdAt = Date()
        duplicate.updatedAt = Date()
        duplicate.usageCount = 0
        duplicate.lastUsedAt = nil
        snippets.append(duplicate)
        saveSnippets()
        return duplicate
    }
    
    public func recordSnippetUsage(snippetId: UUID, abbreviationLength: Int, expandedLength: Int) {
        if let index = snippets.firstIndex(where: { $0.id == snippetId }) {
            snippets[index].usageCount += 1
            snippets[index].lastUsedAt = Date()
            let groupId = snippets[index].groupId
            stats.recordExpansion(
                snippetId: snippetId,
                groupId: groupId,
                abbreviationLength: abbreviationLength,
                expandedLength: expandedLength
            )
            scheduleUsageSave()
        }
    }
    
    // Usage counters change on every expansion; write them in batches instead of rewriting
    // snippets.json and stats.json each time.
    private var pendingUsageSave: DispatchWorkItem?
    public var usageSaveDelay: TimeInterval = 3
    
    private var pendingEditSave: DispatchWorkItem?
    public var editSaveDelay: TimeInterval = 0.5
    
    public var hasPendingSaves: Bool { pendingUsageSave != nil || pendingEditSave != nil }
    
    private func scheduleEditSave() {
        pendingEditSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingEditSave = nil
                self?.saveSnippets()
            }
        }
        pendingEditSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + editSaveDelay, execute: work)
    }
    
    private func scheduleUsageSave() {
        guard pendingUsageSave == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flushPendingSaves() }
        }
        pendingUsageSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + usageSaveDelay, execute: work)
    }
    
    /// Writes any batched changes now. Called on quit.
    public func flushPendingSaves() {
        guard hasPendingSaves else { return }
        pendingUsageSave?.cancel()
        pendingUsageSave = nil
        pendingEditSave?.cancel()
        pendingEditSave = nil
        saveSnippets()
        saveStats()
    }
    
    // MARK: - Fill-in Memory
    
    public func lastFillInValues(for snippetId: UUID) -> [String: String] {
        guard settings.rememberFillInValues else { return [:] }
        return fillInHistory[snippetId.uuidString] ?? [:]
    }
    
    /// Remembers typed values. Date fields are skipped: their natural default is today.
    public func rememberFillInValues(_ values: [String: String], for snippetId: UUID) {
        guard settings.rememberFillInValues else { return }
        let kept = values.filter { !$0.key.hasPrefix("date_") }
        guard !kept.isEmpty else { return }
        fillInHistory[snippetId.uuidString] = kept
        saveFillInHistory()
    }
    
    public func clearFillInHistory() {
        fillInHistory = [:]
        try? fileManager.removeItem(at: fillInHistoryURL)
    }
    
    /// Forgets the values of snippets that no longer exist.
    private func pruneFillInHistory() {
        let ids = Set(snippets.map(\.id.uuidString))
        let kept = fillInHistory.filter { ids.contains($0.key) }
        guard kept.count != fillInHistory.count else { return }
        fillInHistory = kept
        saveFillInHistory()
    }
    
    private func saveFillInHistory() {
        do {
            let data = try JSONEncoder().encode(fillInHistory)
            try data.write(to: fillInHistoryURL, options: [.atomic, .completeFileProtection])
        } catch {
            logExpandiError("SnippetStore: failed to save fill-in history: \(error)")
        }
    }
    
    // MARK: - Group Management
    
    /// Groups in the order the sidebar shows them.
    public var sortedGroups: [SnippetGroup] { groups.sorted { $0.orderIndex < $1.orderIndex } }
    
    public func addGroup(_ group: SnippetGroup) {
        var group = group
        group.orderIndex = (groups.map(\.orderIndex).max() ?? -1) + 1
        groups.append(group)
        saveGroups()
    }
    
    public func updateGroup(_ group: SnippetGroup) {
        if let index = groups.firstIndex(where: { $0.id == group.id }) {
            groups[index] = group
            saveGroups()
        }
    }
    
    public func deleteGroup(id: UUID) {
        // Snippets move to another group, keeping the prefix they are typed with.
        let oldPrefix = group(for: id)?.prefix ?? ""
        groups.removeAll { $0.id == id }
        let hasSnippets = snippets.contains { $0.groupId == id }
        // Deleting the last group must not leave its snippets pointing at nothing.
        if groups.isEmpty && hasSnippets {
            groups.append(SnippetGroup.emptyDefaultGroup)
        }
        if let fallbackGroup = sortedGroups.first {
            for i in snippets.indices where snippets[i].groupId == id {
                if !snippets[i].abbreviation.isEmpty {
                    snippets[i].abbreviation = snippets[i].effectiveAbbreviation(withGroupPrefix: oldPrefix)
                }
                snippets[i].groupId = fallbackGroup.id
            }
        }
        saveGroups()
        saveSnippets()
    }
    
    // MARK: - Onboarding & Starter Packs
    
    /// Replaces the library with the samples. Settings and statistics are left alone.
    public func loadStarterSnippets() {
        saveSafetyCopy(before: "starter")
        let defaults = DefaultSnippets.generateDefaultData()
        self.groups = defaults.groups
        self.snippets = defaults.snippets
        self.settings.hasCompletedOnboarding = true
        saveAll()
    }
    
    public func startEmptyLibrary() {
        saveSafetyCopy(before: "empty")
        self.groups = [SnippetGroup.emptyDefaultGroup]
        self.snippets = []
        self.settings.hasCompletedOnboarding = true
        saveAll()
    }
    
    @discardableResult
    public func ensureDefaultGroupExists() -> SnippetGroup {
        if let existing = sortedGroups.first(where: { $0.isEnabled }) ?? sortedGroups.first {
            return existing
        }
        let fallback = SnippetGroup.emptyDefaultGroup
        groups.append(fallback)
        saveGroups()
        return fallback
    }
    
    // MARK: - Factory Reset & Deletion
    
    public func deleteAllSnippets() {
        saveSafetyCopy(before: "delete-all")
        self.snippets.removeAll()
        clearFillInHistory()
        self.stats = ExpansionStats()
        saveSnippets()
        saveStats()
    }
    
    /// Factory reset that ends with the sample library: snippets, settings and statistics.
    public func resetToDefaults() {
        saveSafetyCopy(before: "reset")
        clearFillInHistory()
        let defaults = DefaultSnippets.generateDefaultData()
        self.groups = defaults.groups
        self.snippets = defaults.snippets
        self.settings = AppSettings(hasCompletedOnboarding: true, colorScheme: settings.colorScheme)
        self.stats = ExpansionStats()
        saveAll()
    }
    
    public func wipeEverything(reOnboard: Bool) {
        saveSafetyCopy(before: "reset")
        clearFillInHistory()
        if reOnboard {
            self.snippets = []
            self.groups = []
            self.stats = ExpansionStats()
            self.settings = AppSettings(hasCompletedOnboarding: false, colorScheme: settings.colorScheme)
            saveAll()
        } else {
            self.snippets = []
            self.groups = [SnippetGroup.emptyDefaultGroup]
            self.stats = ExpansionStats()
            self.settings = AppSettings(hasCompletedOnboarding: true, colorScheme: settings.colorScheme)
            saveAll()
        }
    }
    
    // MARK: - Helper Queries
    
    public func group(for id: UUID) -> SnippetGroup? {
        groups.first { $0.id == id }
    }
    
    /// What you type to expand the snippet, group prefix included.
    public func trigger(for snippet: Snippet) -> String {
        snippet.trigger(in: groups)
    }
    
    /// A new, empty snippet using the default trigger and case settings. It starts with just the group's
    /// prefix as its abbreviation, so it can't expand until one is typed.
    @discardableResult
    public func createSnippet(in groupId: UUID? = nil) -> Snippet {
        let group = groupId.flatMap { self.group(for: $0) } ?? ensureDefaultGroupExists()
        let snippet = Snippet(
            title: "New Snippet",
            abbreviation: group.prefix,
            content: "",
            groupId: group.id,
            delimiterMode: settings.newSnippetDelimiterMode,
            caseSensitivity: settings.newSnippetCaseSensitivity
        )
        addSnippet(snippet)
        return snippet
    }
    
    public func activeSnippets() -> [Snippet] {
        let enabledGroupIds = Set(groups.filter { $0.isEnabled }.map { $0.id })
        return snippets.filter { !$0.isDeleted && enabledGroupIds.contains($0.groupId) }
    }
}
