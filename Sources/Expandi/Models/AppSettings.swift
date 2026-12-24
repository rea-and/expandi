import Foundation

public enum AppColorScheme: String, Codable, CaseIterable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"
    
    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
    
    public var iconName: String {
        switch self {
        case .system: return "laptopcomputer"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }
}

public struct AppSettings: Codable, Sendable {
    /// Apps where expansion is off out of the box: the system password prompt and common password managers.
    public static let defaultExcludedAppBundleIds: [String] = [
        "com.apple.SecurityAgent",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "com.lastpass.LastPass",
        "in.sinew.Enpass-Desktop",
        "com.dashlane.dashlanephonefinal"
    ]

    public var isExpansionEnabled: Bool
    public var playSoundOnExpansion: Bool
    public var soundName: String
    public var expansionDelayMs: Int
    /// How long to wait before putting the user's clipboard back after pasting an expansion.
    /// Slow apps (Electron, remote desktops) may need more time to read the pasted text.
    public var clipboardRestoreDelayMs: Int
    /// Backspace pressed right after an expansion turns it back into the typed abbreviation.
    public var backspaceUndoesExpansion: Bool
    /// Only expand when the abbreviation starts a word ("btw" won't fire inside "abtw").
    public var requireWordStart: Bool
    /// Pre-fill fill-in forms with the values used last time for the same snippet.
    public var rememberFillInValues: Bool
    public var quickSearchHotkey: String
    public var showMenuBarIcon: Bool
    public var showDockIcon: Bool
    public var launchAtLogin: Bool
    public var hideFromDockWhenClosed: Bool
    public var excludedAppBundleIds: [String]
    public var defaultDelimiterMode: String
    public var defaultCaseSensitivity: String
    public var delimiters: [String]
    public var hasCompletedOnboarding: Bool
    public var colorScheme: AppColorScheme
    
    public init(
        isExpansionEnabled: Bool = true,
        playSoundOnExpansion: Bool = true,
        soundName: String = "Tink",
        expansionDelayMs: Int = 10,
        clipboardRestoreDelayMs: Int = 600,
        backspaceUndoesExpansion: Bool = true,
        requireWordStart: Bool = false,
        rememberFillInValues: Bool = true,
        quickSearchHotkey: String = "Option+Space",
        showMenuBarIcon: Bool = true,
        showDockIcon: Bool = true,
        launchAtLogin: Bool = false,
        hideFromDockWhenClosed: Bool = true,
        excludedAppBundleIds: [String] = AppSettings.defaultExcludedAppBundleIds,
        defaultDelimiterMode: String = "immediate",
        defaultCaseSensitivity: String = "adaptCase",
        delimiters: [String] = [" ", "\t", "\n", ",", ".", ";", ":", "!", "?", "/", "\\", "-", "(", ")", "[", "]", "{", "}"],
        hasCompletedOnboarding: Bool = false,
        colorScheme: AppColorScheme = .system
    ) {
        self.isExpansionEnabled = isExpansionEnabled
        self.playSoundOnExpansion = playSoundOnExpansion
        self.soundName = soundName
        self.expansionDelayMs = expansionDelayMs
        self.clipboardRestoreDelayMs = clipboardRestoreDelayMs
        self.backspaceUndoesExpansion = backspaceUndoesExpansion
        self.requireWordStart = requireWordStart
        self.rememberFillInValues = rememberFillInValues
        self.quickSearchHotkey = quickSearchHotkey
        self.showMenuBarIcon = showMenuBarIcon
        self.showDockIcon = showDockIcon
        self.launchAtLogin = launchAtLogin
        self.hideFromDockWhenClosed = hideFromDockWhenClosed
        self.excludedAppBundleIds = excludedAppBundleIds
        self.defaultDelimiterMode = defaultDelimiterMode
        self.defaultCaseSensitivity = defaultCaseSensitivity
        self.delimiters = delimiters
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.colorScheme = colorScheme
    }
    
    public var newSnippetDelimiterMode: DelimiterMode {
        defaultDelimiterMode == "afterDelimiter" ? .afterDelimiter(keepDelimiter: true) : .immediate
    }
    
    public var newSnippetCaseSensitivity: CaseSensitivity {
        switch defaultCaseSensitivity {
        case "exactMatch": return .exactMatch
        case "ignoreCase": return .ignoreCase
        default: return .adaptCase
        }
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isExpansionEnabled = try container.decodeIfPresent(Bool.self, forKey: .isExpansionEnabled) ?? true
        self.playSoundOnExpansion = try container.decodeIfPresent(Bool.self, forKey: .playSoundOnExpansion) ?? true
        self.soundName = try container.decodeIfPresent(String.self, forKey: .soundName) ?? "Tink"
        self.expansionDelayMs = try container.decodeIfPresent(Int.self, forKey: .expansionDelayMs) ?? 10
        self.clipboardRestoreDelayMs = try container.decodeIfPresent(Int.self, forKey: .clipboardRestoreDelayMs) ?? 600
        self.backspaceUndoesExpansion = try container.decodeIfPresent(Bool.self, forKey: .backspaceUndoesExpansion) ?? true
        self.requireWordStart = try container.decodeIfPresent(Bool.self, forKey: .requireWordStart) ?? false
        self.rememberFillInValues = try container.decodeIfPresent(Bool.self, forKey: .rememberFillInValues) ?? true
        self.quickSearchHotkey = try container.decodeIfPresent(String.self, forKey: .quickSearchHotkey) ?? "Option+Space"
        self.showMenuBarIcon = try container.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? true
        self.showDockIcon = try container.decodeIfPresent(Bool.self, forKey: .showDockIcon) ?? true
        self.launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        self.hideFromDockWhenClosed = try container.decodeIfPresent(Bool.self, forKey: .hideFromDockWhenClosed) ?? true
        self.excludedAppBundleIds = try container.decodeIfPresent([String].self, forKey: .excludedAppBundleIds) ?? AppSettings.defaultExcludedAppBundleIds
        self.defaultDelimiterMode = try container.decodeIfPresent(String.self, forKey: .defaultDelimiterMode) ?? "immediate"
        self.defaultCaseSensitivity = try container.decodeIfPresent(String.self, forKey: .defaultCaseSensitivity) ?? "adaptCase"
        self.delimiters = try container.decodeIfPresent([String].self, forKey: .delimiters) ?? [" ", "\t", "\n", ",", ".", ";", ":", "!", "?", "/", "\\", "-", "(", ")", "[", "]", "{", "}"]
        self.hasCompletedOnboarding = try container.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? false
        self.colorScheme = try container.decodeIfPresent(AppColorScheme.self, forKey: .colorScheme) ?? .system
    }
}
