import SwiftUI

@main
public struct ExpandiApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var store = SnippetStore.shared
    @StateObject private var appState = AppState.shared
    
    private var swiftUIColorScheme: ColorScheme? {
        switch store.settings.colorScheme {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    
    public init() {}
    
    public var body: some Scene {
        Window("Expandi", id: "main") {
            MainWindowView()
                .frame(minWidth: 850, minHeight: 520)
                .preferredColorScheme(swiftUIColorScheme)
                .environmentObject(store)
                .environmentObject(appState)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Snippet") {
                    appDelegate.openMainWindow()
                    appState.createSnippet()
                }
                .keyboardShortcut("n", modifiers: .command)
                
                // The shortcut is global and set by the user, so it is only shown here, not assigned.
                Button("Quick Search Snippets (\(HotkeyManager.displayString(for: store.settings.quickSearchHotkey)))...") {
                    appDelegate.toggleQuickSearchHUD()
                }
            }
            
            CommandGroup(replacing: .appInfo) {
                Button("About Expandi") {
                    NSApp.orderFrontStandardAboutPanel(
                        options: [
                            NSApplication.AboutPanelOptionKey.applicationName: "Expandi",
                            NSApplication.AboutPanelOptionKey.version: "1.0.0",
                            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): "Copyright © 2026 Expandi Labs. All rights reserved."
                        ]
                    )
                }
                
                Divider()
                
                Button("Typing Analytics...") {
                    appState.activeSheet = .stats
                }
                
                Button("Preferences...") {
                    appState.activeSheet = .settings
                }
                .keyboardShortcut(",", modifiers: .command)
                
                Divider()
                
                Button("Factory Reset...") {
                    appDelegate.promptFactoryReset()
                }
            }
            
            CommandGroup(after: .importExport) {
                Button("Import & Export...") {
                    appState.activeSheet = .importExport
                }
            }
        }
    }
}
