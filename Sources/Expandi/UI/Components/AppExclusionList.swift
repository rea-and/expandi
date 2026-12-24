import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Finds installed apps by bundle identifier, name or file.
enum AppLookup {
    static func displayName(for bundleId: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        return FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
    }
    
    static func icon(for bundleId: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
    
    /// Accepts "com.apple.Terminal" as it is and looks up "Terminal". Nil if there is no such app.
    static func bundleId(from input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: text) != nil { return text }
        
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.activationPolicy == .regular && $0.localizedName?.caseInsensitiveCompare(text) == .orderedSame
        }) { return running.bundleIdentifier }
        
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                       NSHomeDirectory() + "/Applications"]
        for folder in folders {
            if let id = Bundle(path: "\(folder)/\(text).app")?.bundleIdentifier { return id }
        }
        // Looks like an identifier for an app that isn't installed here
        return text.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+){2,}$"#, options: .regularExpression) != nil ? text : nil
    }
}

/// Editable list of apps where expansion is off.
struct AppExclusionList: View {
    @Binding var bundleIds: [String]
    
    @State private var input = ""
    @State private var error: String?
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("App", text: $input, prompt: Text("App name or bundle identifier"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit(addTyped)
                Button("Add", action: addTyped)
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Choose App...", action: chooseApp)
            }
            .controlSize(.small)
            
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            
            ForEach(bundleIds, id: \.self) { id in
                row(for: id)
            }
        }
    }
    
    private func row(for id: String) -> some View {
        let name = AppLookup.displayName(for: id)
        return HStack(spacing: 8) {
            if let icon = AppLookup.icon(for: id) {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            } else {
                Image(systemName: "app.dashed").foregroundStyle(.secondary).frame(width: 18)
            }
            Text(name ?? id).font(.system(size: 12))
            if name != nil {
                Text(id).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            } else if !id.contains(".") {
                Text("Has no effect: not a bundle identifier").font(.caption).foregroundStyle(.orange)
            } else {
                Text("Not found on this Mac").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                bundleIds.removeAll { $0 == id }
            } label: {
                Image(systemName: "minus.circle.fill").foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(name ?? id)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.secondary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
    
    private func addTyped() {
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let id = AppLookup.bundleId(from: input) else {
            error = "No app called “\(input)” was found. Use Choose App instead."
            return
        }
        add(id)
        input = ""
    }
    
    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Exclude"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier { add(id) }
        }
    }
    
    private func add(_ id: String) {
        error = nil
        if !bundleIds.contains(id) { bundleIds.append(id) }
    }
}
