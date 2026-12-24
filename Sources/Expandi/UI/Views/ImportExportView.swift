import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct ImportExportView: View {
    @ObservedObject var store = SnippetStore.shared
    @Environment(\.dismiss) private var dismiss
    
    @State private var activeTab: Tab = .export
    @State private var exportFormat: ExportFormat = .json
    @State private var selectedGroupId: UUID? = nil
    
    @State private var importResolution: ImportResolutionMode = .keepBoth
    @State private var exportStatus: (message: String, isError: Bool)? = nil
    @State private var importStatusMessage: String? = nil
    @State private var isSuccess: Bool = true
    
    enum Tab: String, CaseIterable, Identifiable {
        case export = "Export"
        case `import` = "Import"
        var id: String { rawValue }
    }
    
    enum ExportFormat: String, CaseIterable, Identifiable {
        case json = "Expandi Archive (.json)"
        case csv = "Comma-Separated Values (.csv)"
        var id: String { rawValue }
    }
    
    public init() {}
    
    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Import & Export")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
            .background(.bar)
            
            Divider()
            
            Picker("", selection: $activeTab) {
                ForEach(Tab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(16)
            
            if activeTab == .export {
                exportSection
            } else {
                importSection
            }
            
            Spacer()
        }
        .frame(width: 480, height: 380)
    }
    
    // MARK: - Export Section
    
    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Export Format")
                    .font(.system(size: 12, weight: .semibold))
                Picker("", selection: $exportFormat) {
                    ForEach(ExportFormat.allCases) { fmt in
                        Text(fmt.rawValue).tag(fmt)
                    }
                }
                .pickerStyle(.radioGroup)
            }
            
            VStack(alignment: .leading, spacing: 6) {
                Text("Scope")
                    .font(.system(size: 12, weight: .semibold))
                Picker("Group", selection: $selectedGroupId) {
                    Text("All Groups and Snippets").tag(UUID?.none)
                    Divider()
                    ForEach(store.sortedGroups) { group in
                        Label(group.name, systemImage: group.iconName).tag(UUID?.some(group.id))
                    }
                }
            }
            
            if let exportStatus {
                Label(exportStatus.message, systemImage: exportStatus.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(exportStatus.isError ? .red : .green)
            }
            
            Spacer()
            
            HStack {
                Spacer()
                Button("Export...") {
                    performExport()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }
    
    // MARK: - Import Section
    
    private var importSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Duplicate Resolution")
                    .font(.system(size: 12, weight: .semibold))
                Picker("", selection: $importResolution) {
                    ForEach(ImportResolutionMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
            }
            
            if let msg = importStatusMessage {
                HStack(spacing: 8) {
                    Image(systemName: isSuccess ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(isSuccess ? .green : .red)
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(isSuccess ? .green : .red)
                }
                .padding(10)
                .background((isSuccess ? Color.green : Color.red).opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            
            Spacer()
            
            HStack {
                Spacer()
                Button("Choose File to Import...") {
                    performImport()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }
    
    // MARK: - Export Logic
    
    private func performExport() {
        let snippetsToExport: [Snippet]
        let groupsToExport: [SnippetGroup]
        
        if let gid = selectedGroupId {
            snippetsToExport = store.snippets.filter { $0.groupId == gid && !$0.isDeleted }
            groupsToExport = store.groups.filter { $0.id == gid }
        } else {
            snippetsToExport = store.snippets.filter { !$0.isDeleted }
            groupsToExport = store.groups
        }
        
        let savePanel = NSSavePanel()
        savePanel.canCreateDirectories = true
        
        if exportFormat == .json {
            savePanel.nameFieldStringValue = "Expandi_Backup.json"
            savePanel.allowedContentTypes = [.json]
        } else {
            savePanel.nameFieldStringValue = "Expandi_Snippets.csv"
            savePanel.allowedContentTypes = [.commaSeparatedText]
        }
        
        savePanel.begin { response in
            guard response == .OK, let url = savePanel.url else { return }
            do {
                if exportFormat == .json {
                    let data = try Exporter.shared.exportJSON(groups: groupsToExport, snippets: snippetsToExport)
                    try data.write(to: url, options: .atomic)
                } else {
                    let csv = Exporter.shared.exportCSV(groups: groupsToExport, snippets: snippetsToExport)
                    try csv.write(to: url, atomically: true, encoding: .utf8)
                }
                exportStatus = ("Exported \(snippetsToExport.count) snippets to \(url.lastPathComponent).", false)
            } catch {
                exportStatus = ("Export failed: \(error.localizedDescription)", true)
            }
        }
    }
    
    // MARK: - Import Logic
    
    private func performImport() {
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.allowedContentTypes = [.json, .commaSeparatedText]
        
        openPanel.begin { response in
            guard response == .OK, let url = openPanel.url else { return }
            do {
                var newGroups = store.groups
                var newSnippets = store.snippets
                let result: ImportResult
                if url.pathExtension.lowercased() == "csv" {
                    let csvString = try Importer.decodeText(Data(contentsOf: url))
                    result = Importer.shared.importCSV(
                        csvString: csvString,
                        into: &newGroups,
                        existingSnippets: &newSnippets,
                        resolutionMode: importResolution
                    )
                } else {
                    let data = try Data(contentsOf: url)
                    result = try Importer.shared.importJSON(
                        data: data,
                        into: &newGroups,
                        existingSnippets: &newSnippets,
                        resolutionMode: importResolution
                    )
                }
                
                // Imported snippets that run code need explicit consent: typing their abbreviation executes it.
                var skippedCode = 0
                let risky = Importer.executableChanges(before: store.snippets, after: newSnippets)
                if !risky.isEmpty {
                    switch confirmExecutableImport(risky) {
                    case .importAll:
                        break
                    case .skipCode:
                        newSnippets = Importer.revertingChanges(risky, in: newSnippets, original: store.snippets)
                        skippedCode = risky.count
                    case .cancel:
                        self.isSuccess = false
                        self.importStatusMessage = "Import cancelled."
                        return
                    }
                }
                
                let previousIds = Set(store.snippets.map(\.id))
                if importResolution == .overwrite { store.saveSafetyCopy(before: "import") }
                store.groups = newGroups
                store.snippets = newSnippets
                store.saveAll()
                let conflicting = newSnippets.filter { !previousIds.contains($0.id) }.filter {
                    !AbbreviationConflicts.issues(for: $0, among: newSnippets, groups: newGroups).isEmpty
                }.count
                
                self.isSuccess = true
                var message = "Successfully imported \(result.snippetsImported - skippedCode) snippets and \(result.groupsImported) new groups."
                if skippedCode > 0 { message += " Skipped \(skippedCode) that run code." }
                if conflicting > 0 { message += " \(conflicting) imported abbreviation\(conflicting == 1 ? "" : "s") clash\(conflicting == 1 ? "es" : "") with existing ones: look for the warning in the editor." }
                self.importStatusMessage = message
            } catch {
                self.isSuccess = false
                self.importStatusMessage = "Import failed: \(error.localizedDescription)"
            }
        }
    }
    
    private enum ExecutableImportChoice { case importAll, skipCode, cancel }
    
    private func confirmExecutableImport(_ snippets: [Snippet]) -> ExecutableImportChoice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(snippets.count) imported snippet\(snippets.count == 1 ? "" : "s") can run code"
        let listed = snippets.prefix(12).map { "• \($0.abbreviation) — \($0.title)" }.joined(separator: "\n")
        let more = snippets.count > 12 ? "\n…and \(snippets.count - 12) more" : ""
        alert.informativeText = "These snippets run shell commands or AppleScript on your Mac when their abbreviation is typed. Only import them if you trust where the file came from.\n\n\(listed)\(more)"
        alert.addButton(withTitle: "Import Without Them")
        alert.addButton(withTitle: "Import All")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .skipCode
        case .alertSecondButtonReturn: return .importAll
        default: return .cancel
        }
    }
}
