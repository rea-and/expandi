import Cocoa
import SwiftUI
import ApplicationServices

// MARK: - Key-Focusable Panel for HUD and Dialogs

public final class FocusablePanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }
}

// MARK: - Main Window Delegate Proxy

final class MainWindowDelegate: NSObject, NSWindowDelegate {
    nonisolated(unsafe) weak var originalDelegate: NSWindowDelegate?
    nonisolated(unsafe) weak var appDelegate: AppDelegate?
    
    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) {
            return true
        }
        return originalDelegate?.responds(to: aSelector) ?? false
    }
    
    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let orig = originalDelegate, orig.responds(to: aSelector) {
            return orig
        }
        return super.forwardingTarget(for: aSelector)
    }
    
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if appDelegate?.isTerminating == true {
            return originalDelegate?.windowShouldClose?(sender) ?? true
        }
        sender.orderOut(nil)
        appDelegate?.updateDockVisibility()
        return false
    }
    
    func windowWillClose(_ notification: Notification) {
        originalDelegate?.windowWillClose?(notification)
        appDelegate?.updateDockVisibility()
    }
    
    func windowDidResignMain(_ notification: Notification) {
        originalDelegate?.windowDidResignMain?(notification)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.appDelegate?.updateDockVisibility()
        }
    }
    
    func windowDidBecomeMain(_ notification: Notification) {
        originalDelegate?.windowDidBecomeMain?(notification)
        if appDelegate?.isInitialStartupHidden == true {
            (notification.object as? NSWindow)?.orderOut(nil)
            return
        }
        appDelegate?.updateDockVisibility()
    }
    
    func windowDidBecomeKey(_ notification: Notification) {
        originalDelegate?.windowDidBecomeKey?(notification)
        if appDelegate?.isInitialStartupHidden == true {
            (notification.object as? NSWindow)?.orderOut(nil)
            return
        }
    }
    
    func windowDidMiniaturize(_ notification: Notification) {
        originalDelegate?.windowDidMiniaturize?(notification)
        appDelegate?.updateDockVisibility()
    }
    
    func windowDidDeminiaturize(_ notification: Notification) {
        originalDelegate?.windowDidDeminiaturize?(notification)
        appDelegate?.updateDockVisibility()
    }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, KeyboardMonitorDelegate {
    public static private(set) var shared: AppDelegate?
    static let showMainWindowNotification = Notification.Name("app.expandi.Expandi.showMainWindow")
    
    public private(set) var isTerminating = false
    private var isInitialLaunch = true
    public private(set) var isAppFullyLaunched = false
    public private(set) var isInitialStartupHidden = false
    private var dockUpdateWorkItem: DispatchWorkItem?
    public weak var mainWindow: NSWindow?
    private var mainWindowDelegate: MainWindowDelegate?
    
    private var statusItem: NSStatusItem?
    private var statusRefreshTimer: Timer?
    private var quickSearchPanel: NSPanel?
    private let quickSearchModel = QuickSearchModel()
    private var quickSearchKeyMonitor: Any?
    private var fillInPanel: NSPanel?
    private var targetAppBeforeHUD: NSRunningApplication?
    
    public override init() {
        super.init()
        AppDelegate.shared = self
    }
    
    public func applicationDidFinishLaunching(_ notification: Notification) {
        // Enforce single instance to prevent duplicate event tap handlers
        let myPID = ProcessInfo.processInfo.processIdentifier
        let bundleID = Bundle.main.bundleIdentifier ?? "app.expandi.Expandi"
        let otherInstances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != myPID }
        
        if let existingApp = otherInstances.first {
            logExpandi("Another instance of Expandi is already running (PID: \(existingApp.processIdentifier)). Terminating duplicate instance.")
            // The running copy usually lives only in the menu bar, so activating it shows nothing:
            // ask it to open its main window instead.
            DistributedNotificationCenter.default().postNotificationName(
                Self.showMainWindowNotification, object: nil, userInfo: nil, deliverImmediately: true
            )
            existingApp.activate()
            NSApp.terminate(nil)
            return
        }
        
        DistributedNotificationCenter.default().addObserver(
            forName: Self.showMainWindowNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.openMainWindow() }
        }

        ExpandiLog.removeLegacyLogFile()
        
        let settings = SnippetStore.shared.settings
        if settings.hideFromDockWhenClosed {
            isInitialStartupHidden = true
            NSApp.setActivationPolicy(.accessory)
        } else {
            NSApp.setActivationPolicy(.regular)
        }
        applyAppearance()
        
        // Setup Keyboard Monitor
        KeyboardMonitor.shared.delegate = self
        KeyboardMonitor.shared.start()
        
        // Setup Global Hotkey for Quick Search HUD
        let hotkey = SnippetStore.shared.settings.quickSearchHotkey
        HotkeyManager.shared.register(shortcut: hotkey) { [weak self] in
            Task { @MainActor in
                self?.toggleQuickSearchHUD()
            }
        }
        
        // Setup Status Bar Menu Item
        setupStatusBarItem()
        
        // Sync Launch at Login with macOS ServiceManagement
        LaunchAtLoginManager.shared.syncWithSettings()
        
        // Observers for window close, resign main, and resign active to update Dock visibility
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDockVisibility()
            }
        }
        
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignMainNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDockVisibility()
            }
        }
        
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateDockVisibility()
            }
        }
        
        // Setup App Activation Observer to auto-recover tap when user returns from System Settings
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if KeyboardMonitor.shared.checkAccessibilityPermissions() {
                    KeyboardMonitor.shared.start()
                }
                self?.updateDockVisibility()
            }
        }
        
        // Check Accessibility Permissions
        if !KeyboardMonitor.shared.isAccessibilityGranted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                // If onboarding is not active, present permissions sheet
                if SnippetStore.shared.settings.hasCompletedOnboarding {
                    AppState.shared.activeSheet = .permissions
                }
            }
        }
        // Tell the user if part of their library could not be read (the files were moved aside, not overwritten)
        let quarantined = SnippetStore.shared.quarantinedFiles
        if !quarantined.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.presentQuarantineAlert(files: quarantined)
            }
        }
        // Enable user-initiated reopen events only after the initial startup sequence completes
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self = self else { return }
            self.isAppFullyLaunched = true
            if self.isInitialStartupHidden {
                self.isInitialStartupHidden = false
                self.mainWindow?.alphaValue = 1.0
            }
        }
    }
    
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard isAppFullyLaunched else {
            return false
        }
        if !flag {
            openMainWindow()
        }
        return false
    }
    
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }
    
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        isTerminating = true
        return .terminateNow
    }
    
    public func applicationWillTerminate(_ notification: Notification) {
        isTerminating = true
        SnippetStore.shared.flushPendingSaves()
    }
    
    // MARK: - Dock & Window Visibility
    
    public func isMainWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel) else { return false }
        guard !window.className.contains("StatusBar") else { return false }
        guard window.level == .normal else { return false }
        guard window.styleMask.contains(.titled) else { return false }
        guard window.canBecomeMain else { return false }
        return true
    }
    
    public var hasVisibleMainWindow: Bool {
        if let win = mainWindow {
            return (win.isVisible || win.isMiniaturized)
        }
        return NSApp.windows.contains { window in
            isMainWindow(window) && (window.isVisible || window.isMiniaturized)
        }
    }
    
    public func configureMainWindow(_ window: NSWindow) {
        guard self.mainWindow !== window else { return }
        self.mainWindow = window
        window.isReleasedWhenClosed = false
        
        let delegate = MainWindowDelegate()
        delegate.originalDelegate = window.delegate
        delegate.appDelegate = self
        self.mainWindowDelegate = delegate
        window.delegate = delegate
        
        if isInitialLaunch {
            isInitialLaunch = false
            let settings = SnippetStore.shared.settings
            if settings.hideFromDockWhenClosed {
                isInitialStartupHidden = true
                window.alphaValue = 0
                window.orderOut(nil)
                
                DispatchQueue.main.async {
                    window.orderOut(nil)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    window.orderOut(nil)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    window.orderOut(nil)
                }
                
                if NSApp.activationPolicy() != .accessory {
                    NSApp.setActivationPolicy(.accessory)
                }
                return
            }
        }
        
        updateDockVisibility()
    }
    
    public func updateDockVisibility(immediate: Bool = false) {
        dockUpdateWorkItem?.cancel()
        
        let updateBlock = { [weak self] in
            guard let self = self else { return }
            let settings = SnippetStore.shared.settings
            
            // Never switch to regular if we are in initial startup hidden mode
            if self.isInitialStartupHidden {
                if NSApp.activationPolicy() != .accessory {
                    NSApp.setActivationPolicy(.accessory)
                }
                return
            }
            
            guard settings.hideFromDockWhenClosed else {
                if NSApp.activationPolicy() != .regular {
                    NSApp.setActivationPolicy(.regular)
                }
                return
            }
            
            let targetPolicy: NSApplication.ActivationPolicy = self.hasVisibleMainWindow ? .regular : .accessory
            if NSApp.activationPolicy() != targetPolicy {
                NSApp.setActivationPolicy(targetPolicy)
            }
        }
        
        if immediate {
            updateBlock()
        } else {
            let workItem = DispatchWorkItem(block: updateBlock)
            dockUpdateWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
        }
    }
    
    // MARK: - Appearance (Light / Dark)
    
    public func applyAppearance() {
        let scheme = SnippetStore.shared.settings.colorScheme
        switch scheme {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
    
    // MARK: - Status Bar Item
    
    private func setupStatusBarItem() {
        guard SnippetStore.shared.settings.showMenuBarIcon else { return }
        
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard statusItem?.button != nil else { return }
        
        updateStatusIcon()
        rebuildStatusBarMenu()
        
        // Secure input and permission changes happen outside Expandi, so poll them cheaply.
        statusRefreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStatusIcon() }
        }
    }
    
    // MARK: - Expansion Status
    
    enum ExpansionStatus: Equatable {
        case active, paused, needsPermission, secureInput
        
        var menuTitle: String {
            switch self {
            case .active: return "● Expansion Active"
            case .paused: return "○ Expansion Paused"
            case .needsPermission: return "⚠︎ Accessibility Permission Needed"
            case .secureInput: return "🔒 Paused: Secure Input Is On"
            }
        }
        
        var symbolName: String {
            switch self {
            case .active: return "text.badge.star"
            case .paused: return "pause.circle"
            case .needsPermission: return "exclamationmark.triangle"
            case .secureInput: return "lock"
            }
        }
        
        var tooltip: String {
            switch self {
            case .active: return "Expandi: expansion active"
            case .paused: return "Expandi: expansion paused"
            case .needsPermission: return "Expandi needs Accessibility permission to expand snippets"
            case .secureInput: return "A password field or app has Secure Keyboard Entry on, so Expandi can't expand right now"
            }
        }
    }
    
    var currentExpansionStatus: ExpansionStatus {
        if !SnippetStore.shared.settings.isExpansionEnabled { return .paused }
        if !KeyboardMonitor.shared.checkAccessibilityPermissions() { return .needsPermission }
        if KeyboardMonitor.isSecureInputActive { return .secureInput }
        return .active
    }
    
    private var lastShownStatus: ExpansionStatus?
    
    func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let status = currentExpansionStatus
        guard status != lastShownStatus else { return }
        lastShownStatus = status
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        if let image = NSImage(systemSymbolName: status.symbolName, accessibilityDescription: status.tooltip)?.withSymbolConfiguration(config) {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.image = nil
            button.title = "✦"
        }
        button.toolTip = status.tooltip
    }
    
    public func rebuildStatusBarMenu() {
        guard let statusItem = statusItem else { return }
        let menu = statusItem.menu ?? NSMenu(title: "Expandi")
        menu.delegate = self
        populateStatusMenu(menu)
        statusItem.menu = menu
    }
    
    /// Rebuilt every time the menu opens, so status, recents and the current app are always fresh.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        populateStatusMenu(menu)
    }
    
    private func populateStatusMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let isEnabled = SnippetStore.shared.settings.isExpansionEnabled
        
        // Status indicator
        let statusTitle = currentExpansionStatus.menuTitle
        let statusMenuItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        
        let toggleTitle = isEnabled ? "Pause Expandi" : "Resume Expandi"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleExpansion), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        
        menu.addItem(NSMenuItem.separator())
        
        let shortcut = HotkeyManager.displayString(for: SnippetStore.shared.settings.quickSearchHotkey)
        let searchItem = NSMenuItem(title: "Quick Search Snippets (\(shortcut))...", action: #selector(handleSearchMenuClick), keyEquivalent: "")
        searchItem.target = self
        menu.addItem(searchItem)
        
        let openItem = NSMenuItem(title: "Open Expandi...", action: #selector(openMainWindow), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)
        
        // Per-app switch for the app the user is working in (menu bar menus don't change the frontmost app)
        if let app = NSWorkspace.shared.frontmostApplication,
           let bundleId = app.bundleIdentifier,
           bundleId != Bundle.main.bundleIdentifier {
            let name = app.localizedName ?? bundleId
            let excluded = SnippetStore.shared.settings.excludedAppBundleIds.contains(bundleId)
            let item = NSMenuItem(
                title: excluded ? "Enable Expandi in \(name)" : "Disable Expandi in \(name)",
                action: #selector(toggleExclusionForApp(_:)),
                keyEquivalent: ""
            )
            item.representedObject = bundleId
            item.target = self
            menu.addItem(item)
        }
        
        menu.addItem(NSMenuItem.separator())
        
        // Recent Snippets submenu
        let recentSnippets = SnippetStore.shared.snippets
            .filter { !$0.isDeleted && $0.lastUsedAt != nil }
            .sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
            .prefix(8)
        
        if !recentSnippets.isEmpty {
            let recentMenu = NSMenu(title: "Recent Snippets")
            for snippet in recentSnippets {
                let item = NSMenuItem(
                    title: "\(snippet.abbreviation) — \(snippet.title)",
                    action: #selector(handleRecentSnippetClick(_:)),
                    keyEquivalent: ""
                )
                item.representedObject = snippet
                item.target = self
                recentMenu.addItem(item)
            }
            let recentSubmenuItem = NSMenuItem(title: "Recent Snippets", action: nil, keyEquivalent: "")
            recentSubmenuItem.submenu = recentMenu
            menu.addItem(recentSubmenuItem)
        }
        
        // Stats summary
        let stats = SnippetStore.shared.stats
        let statsSummary = "\(stats.totalExpansions) expansions • \(stats.totalKeystrokesSaved) keys saved"
        let statsItem = NSMenuItem(title: statsSummary, action: #selector(openStats), keyEquivalent: "")
        statsItem.target = self
        menu.addItem(statsItem)
        
        menu.addItem(NSMenuItem.separator())
        
        let prefsItem = NSMenuItem(title: "Preferences...", action: #selector(openPreferences), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)
        
        let permsItem = NSMenuItem(title: "Check Accessibility Permissions...", action: #selector(openPermissions), keyEquivalent: "")
        permsItem.target = self
        menu.addItem(permsItem)
        
        let resetItem = NSMenuItem(title: "Factory Reset...", action: #selector(promptFactoryReset), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)
        
        menu.addItem(NSMenuItem.separator())
        
        let quitItem = NSMenuItem(title: "Quit Expandi", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }
    
    @objc private func toggleExclusionForApp(_ sender: NSMenuItem) {
        guard let bundleId = sender.representedObject as? String else { return }
        let store = SnippetStore.shared
        if let index = store.settings.excludedAppBundleIds.firstIndex(of: bundleId) {
            store.settings.excludedAppBundleIds.remove(at: index)
        } else {
            store.settings.excludedAppBundleIds.append(bundleId)
        }
        store.saveSettings()
    }
    
    @objc public func handleQuit() {
        isTerminating = true
        NSApp.terminate(nil)
    }
    
    @objc private func toggleExpansion() {
        SnippetStore.shared.settings.isExpansionEnabled.toggle()
        SnippetStore.shared.saveSettings()
        updateStatusIcon()
        rebuildStatusBarMenu()
    }
    
    @objc private func handleSearchMenuClick() {
        toggleQuickSearchHUD()
    }
    
    @objc public func openMainWindow() {
        dockUpdateWorkItem?.cancel()
        isInitialStartupHidden = false
        
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        
        let target = mainWindow ?? NSApp.windows.first(where: { isMainWindow($0) })
        if let window = target {
            self.mainWindow = window
            window.alphaValue = 1.0
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
        
        NSApp.activate(ignoringOtherApps: true)
    }
    
    @objc private func openPreferences() {
        openMainWindow()
        AppState.shared.activeSheet = .settings
    }
    
    @objc private func openStats() {
        openMainWindow()
        AppState.shared.activeSheet = .stats
    }
    
    @objc private func openPermissions() {
        openMainWindow()
        AppState.shared.activeSheet = .permissions
    }
    
    @objc public func promptFactoryReset() {
        openMainWindow()
        let alert = NSAlert()
        alert.messageText = "Factory Reset Expandi?"
        alert.informativeText = "Choose whether to reset your library to the default sample snippet pack, or wipe everything and start completely fresh."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Reset to Default Starter Pack")
        alert.addButton(withTitle: "Wipe All & Start Fresh")
        alert.addButton(withTitle: "Cancel")
        
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            SnippetStore.shared.resetToDefaults()
        } else if response == .alertSecondButtonReturn {
            SnippetStore.shared.wipeEverything(reOnboard: true)
        }
    }
    
    private func presentQuarantineAlert(files: [URL]) {
        openMainWindow()
        let alert = NSAlert()
        alert.messageText = "Some Expandi data could not be read"
        alert.informativeText = "These files were moved aside instead of being overwritten:\n\n"
            + files.map(\.lastPathComponent).joined(separator: "\n")
            + "\n\nDaily backups are kept in the Backups folder next to them."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting(files)
        }
    }

    @objc private func handleRecentSnippetClick(_ sender: NSMenuItem) {
        guard let snippet = sender.representedObject as? Snippet else { return }
        evaluateOffMain(snippet) { evaluated in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(evaluated.text, forType: .string)
        }
    }
    
    // MARK: - Expansion Pipeline
    
    /// Macro evaluation can run shell commands and AppleScript, so it never runs on the main thread:
    /// the keyboard event tap lives on the main run loop and would stall typing system-wide.
    /// A serial queue also keeps NSAppleScript use to one thread at a time.
    private static let evaluationQueue = DispatchQueue(label: "app.expandi.evaluate", qos: .userInitiated)
    
    private func evaluateOffMain(
        _ snippet: Snippet,
        fillInValues: [String: String] = [:],
        typedTrigger: String? = nil,
        then completion: @escaping @MainActor @Sendable (MacroEvaluationResult) -> Void
    ) {
        let allSnippets = SnippetStore.shared.snippets
        Self.evaluationQueue.async {
            let result = MacroEvaluator.shared.evaluate(
                snippet: snippet,
                fillInValues: fillInValues,
                allSnippets: allSnippets,
                typedTrigger: typedTrigger
            )
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(result) }
            }
        }
    }
    
    /// Evaluates the snippet off the main thread, then types the result and records usage.
    private func expand(
        _ snippet: Snippet,
        fillInValues: [String: String] = [:],
        typedTrigger: String?,
        backspaceCount: Int,
        trailingText: String? = nil,
        typedText: String? = nil
    ) {
        evaluateOffMain(snippet, fillInValues: fillInValues, typedTrigger: typedTrigger) { [weak self] result in
            let settings = SnippetStore.shared.settings
            if settings.playSoundOnExpansion {
                SoundPlayer.shared.playExpansionSound(soundName: settings.soundName)
            }
            var text = result.text
            var rtf: Data? = nil
            var cursorOffset = result.cursorOffsetFromEnd
            if snippet.type == .formatted {
                let rendered = RichText.render(markdown: result.text)
                text = rendered.plain
                rtf = rendered.rtf
                if let offset = cursorOffset {
                    // Count the cursor offset in rendered characters, not Markdown source characters
                    cursorOffset = RichText.render(markdown: String(result.text.suffix(offset))).plain.count
                }
            }
            if let trailing = trailingText {
                // Re-type the kept delimiter after the expansion; the cursor offset counts from the end.
                text += trailing
                if let offset = cursorOffset { cursorOffset = offset + trailing.count }
            }
            let expandedLength = text.count
            TextInjector.shared.inject(
                text: text,
                rtf: rtf,
                backspaceCount: backspaceCount,
                cursorOffsetFromEnd: cursorOffset,
                keyPresses: result.keyPresses,
                delayMs: settings.expansionDelayMs,
                clipboardRestoreDelayMs: settings.clipboardRestoreDelayMs
            ) {
                Task { @MainActor in
                    // Offer Backspace-to-undo only when the caret is still at the end of the expansion.
                    if let typedText, !typedText.isEmpty, settings.backspaceUndoesExpansion,
                       result.cursorOffsetFromEnd == nil, result.keyPresses.isEmpty {
                        KeyboardMonitor.shared.armUndo(PendingUndo(
                            insertedLength: expandedLength,
                            originalText: typedText,
                            expiresAt: Date().addingTimeInterval(30)
                        ))
                    }
                    SnippetStore.shared.recordSnippetUsage(
                        snippetId: snippet.id,
                        abbreviationLength: backspaceCount,
                        expandedLength: expandedLength
                    )
                    self?.rebuildStatusBarMenu()
                }
            }
        }
    }
    
    // MARK: - KeyboardMonitorDelegate
    
    public nonisolated func keyboardMonitorDidRequestUndo(_ undo: PendingUndo) {
        Task { @MainActor in
            TextInjector.shared.inject(
                text: undo.originalText,
                backspaceCount: undo.insertedLength,
                delayMs: SnippetStore.shared.settings.expansionDelayMs,
                clipboardRestoreDelayMs: SnippetStore.shared.settings.clipboardRestoreDelayMs
            )
        }
    }
    
    public nonisolated func keyboardMonitorDidMatchSnippet(_ match: SnippetMatch) {
        Task { @MainActor in
            self.handleSnippetExpansion(match: match)
        }
    }
    
    private func handleSnippetExpansion(match: SnippetMatch) {
        let snippet = match.snippet
        
        // If snippet has dynamic fill-ins, bring up the Fill-In HUD dialog
        if snippet.hasFillIns {
            showFillInModal(snippet: snippet, match: match)
            return
        }
        
        expand(snippet, typedTrigger: match.typedAbbreviation, backspaceCount: match.backspaceCount,
               trailingText: match.delimiterToReinsert, typedText: match.typedText)
    }
    
    // MARK: - Quick Search HUD
    
    public func toggleQuickSearchHUD() {
        if let panel = quickSearchPanel, panel.isVisible {
            closeQuickSearch()
            return
        }
        
        targetAppBeforeHUD = NSWorkspace.shared.frontmostApplication
        
        // Reuse one panel; only its SwiftUI content is rebuilt so the search starts fresh each time.
        let panel: NSPanel
        if let existing = quickSearchPanel {
            panel = existing
        } else {
            panel = FocusablePanel(
                contentRect: NSRect(x: 0, y: 0, width: 620, height: 380),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hasShadow = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.isReleasedWhenClosed = false
        }
        panel.center()
        
        quickSearchModel.reset()
        if quickSearchPanel == nil {
            let quickSearchView = QuickSearchView(
                model: quickSearchModel,
                onSelectSnippet: { [weak self] snippet in
                    self?.closeQuickSearch()
                    self?.insertSnippetFromHUD(snippet)
                },
                onCancel: { [weak self] in
                    self?.closeQuickSearch()
                }
            )
            panel.contentView = NSHostingView(rootView: quickSearchView)
            self.quickSearchPanel = panel
        }
        installQuickSearchKeys()
        
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    
    private func closeQuickSearch() {
        quickSearchPanel?.orderOut(nil)
        if let monitor = quickSearchKeyMonitor {
            NSEvent.removeMonitor(monitor)
            quickSearchKeyMonitor = nil
        }
    }
    
    /// ↑/↓ move the selection, ⎋ closes, ⌘C copies — even while the search field has focus.
    private func installQuickSearchKeys() {
        guard quickSearchKeyMonitor == nil else { return }
        quickSearchKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Local monitors run on the main thread
            nonisolated(unsafe) let event = event
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, let panel = self.quickSearchPanel, event.window === panel else { return false }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                switch Int(event.keyCode) {
                case 125: self.quickSearchModel.moveSelection(by: 1)   // down
                case 126: self.quickSearchModel.moveSelection(by: -1)  // up
                case 53: self.closeQuickSearch()                       // esc
                case 8 where mods == .command:                         // ⌘C
                    if let snippet = self.quickSearchModel.selected {
                        self.closeQuickSearch()
                        self.targetAppBeforeHUD?.activate()
                        self.copySnippetToClipboard(snippet)
                    }
                default:
                    return false
                }
                return true
            }
            return consumed ? nil : event
        }
    }
    
    /// Evaluates a snippet (asking for fill-ins first if it has any) and puts the result on the clipboard.
    private func copySnippetToClipboard(_ snippet: Snippet) {
        if snippet.hasFillIns {
            let match = SnippetMatch(snippet: snippet, typedAbbreviation: snippet.abbreviation, backspaceCount: 0, keepDelimiter: false)
            showFillInModal(snippet: snippet, match: match, copyInsteadOfTyping: true)
            return
        }
        evaluateOffMain(snippet) { result in
            AppDelegate.putOnClipboard(result.text, isRichText: snippet.type == .formatted)
        }
    }
    
    private static func putOnClipboard(_ text: String, isRichText: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if isRichText {
            let rendered = RichText.render(markdown: text)
            let item = NSPasteboardItem()
            item.setString(rendered.plain, forType: .string)
            if let rtf = rendered.rtf { item.setData(rtf, forType: .rtf) }
            pasteboard.writeObjects([item])
        } else {
            pasteboard.setString(text, forType: .string)
        }
    }
    
    private func insertSnippetFromHUD(_ snippet: Snippet) {
        // Reactivate target application
        targetAppBeforeHUD?.activate()
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self = self else { return }
            
            if snippet.hasFillIns {
                let match = SnippetMatch(snippet: snippet, typedAbbreviation: snippet.abbreviation, backspaceCount: 0, keepDelimiter: false)
                self.showFillInModal(snippet: snippet, match: match)
            } else {
                self.expand(snippet, typedTrigger: nil, backspaceCount: 0)
            }
        }
    }
    
    // MARK: - Fill-in Modal
    
    private func showFillInModal(snippet: Snippet, match: SnippetMatch, copyInsteadOfTyping: Bool = false) {
        let previousApp = NSWorkspace.shared.frontmostApplication
        
        let panel = FocusablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Expandi — Fill in Variables"
        panel.level = .floating
        panel.hasShadow = true
        panel.center()
        
        let dialogView = FillInDialogView(
            snippet: snippet,
            allSnippets: SnippetStore.shared.snippets,
            rememberedValues: SnippetStore.shared.lastFillInValues(for: snippet.id),
            onConfirm: { [weak self, weak panel] fillInValues in
                panel?.orderOut(nil)
                SnippetStore.shared.rememberFillInValues(fillInValues, for: snippet.id)
                if copyInsteadOfTyping {
                    self?.evaluateOffMain(snippet, fillInValues: fillInValues) { result in
                        AppDelegate.putOnClipboard(result.text, isRichText: snippet.type == .formatted)
                    }
                    return
                }
                previousApp?.activate()
                
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    self?.expand(
                        snippet,
                        fillInValues: fillInValues,
                        typedTrigger: match.typedAbbreviation,
                        backspaceCount: match.backspaceCount,
                        trailingText: match.delimiterToReinsert,
                        typedText: match.typedText
                    )
                }
            },
            onCancel: { [weak panel] in
                panel?.orderOut(nil)
            }
        )
        
        panel.contentView = NSHostingView(rootView: dialogView)
        self.fillInPanel = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
