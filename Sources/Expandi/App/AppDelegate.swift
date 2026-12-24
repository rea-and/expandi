import Cocoa
import SwiftUI
import ApplicationServices

// MARK: - Key-Focusable Panel for HUD and Dialogs

public final class FocusablePanel: NSPanel {
    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }
    
    /// Called when the panel closes for any reason.
    var onClose: (() -> Void)?
    
    /// A panel that takes keyboard input without activating Expandi: the app being typed in stays
    /// active and gets the keyboard back as soon as the panel closes. Also shows over full-screen apps.
    static func overlay(size: NSSize, style: NSWindow.StyleMask) -> FocusablePanel {
        let panel = FocusablePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: style.union(.nonactivatingPanel),
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.hasShadow = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        return panel
    }
    
    /// Shows the panel on the screen the user is working on: the one with the mouse pointer.
    func present() {
        if let area = (NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? .main)?.visibleFrame {
            setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.minY + (area.height - frame.height) * 0.6))
        }
        orderFrontRegardless()
        makeKey()
    }
    
    override public func close() {
        super.close()
        let handler = onClose
        onClose = nil
        handler?()
    }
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
    private var quickSearchPanel: FocusablePanel?
    private let quickSearchModel = QuickSearchModel()
    private var quickSearchKeyMonitor: Any?
    private var fillInPanel: FocusablePanel?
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
        
        if startsHidden {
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
        registerQuickSearchHotkey()
        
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
                // Onboarding leads there by itself. The window is usually hidden at launch, so show it.
                if SnippetStore.shared.settings.hasCompletedOnboarding, !KeyboardMonitor.shared.isAccessibilityGranted {
                    AppDelegate.shared?.openPermissions()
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
            } else if !SnippetStore.shared.settings.hasCompletedOnboarding {
                self.openMainWindow() // First launch: bring the welcome screen to the front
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
        TextInjector.shared.restoreClipboardNow()
    }
    
    // MARK: - Settings
    
    /// Launch quietly into the menu bar, except when there is something the user has to see first.
    private var startsHidden: Bool {
        let settings = SnippetStore.shared.settings
        return settings.hideFromDockWhenClosed && settings.hasCompletedOnboarding
    }
    
    public func registerQuickSearchHotkey() {
        HotkeyManager.shared.register(shortcut: SnippetStore.shared.settings.quickSearchHotkey) {
            Task { @MainActor in
                AppDelegate.shared?.toggleQuickSearchHUD()
            }
        }
    }
    
    /// Applies settings that live outside the store. Call after replacing all settings at once.
    public func applyAllSettings() {
        registerQuickSearchHotkey()
        LaunchAtLoginManager.shared.syncWithSettings()
        applyMenuBarIconSetting()
        applyAppearance()
        updateDockVisibility()
    }
    
    public func applyMenuBarIconSetting() {
        if SnippetStore.shared.settings.showMenuBarIcon {
            if statusItem == nil { setupStatusBarItem() }
        } else if let item = statusItem {
            statusRefreshTimer?.invalidate()
            statusRefreshTimer = nil
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        lastShownStatus = nil
        updateStatusIcon()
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
            if startsHidden {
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
            let recentMenu = NSMenu(title: "Copy Recent Snippet")
            for snippet in recentSnippets {
                let item = NSMenuItem(
                    title: "\(SnippetStore.shared.trigger(for: snippet)) — \(snippet.title)",
                    action: #selector(handleRecentSnippetClick(_:)),
                    keyEquivalent: ""
                )
                item.representedObject = snippet
                item.target = self
                recentMenu.addItem(item)
            }
            let recentSubmenuItem = NSMenuItem(title: "Copy Recent Snippet", action: nil, keyEquivalent: "")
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
        alert.informativeText = "Choose whether to reset your library to the default sample snippet pack, or wipe everything and start completely fresh. Your settings and statistics are reset too. A copy of your snippets is kept in Settings → Advanced → Backups."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Reset to Default Starter Pack")
        alert.addButton(withTitle: "Wipe All & Start Fresh")
        alert.addButton(withTitle: "Cancel")
        
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            SnippetStore.shared.resetToDefaults()
            applyAllSettings()
        } else if response == .alertSecondButtonReturn {
            SnippetStore.shared.wipeEverything(reOnboard: true)
            applyAllSettings()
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
        copySnippetToClipboard(snippet)
    }
    
    // MARK: - Expansion Pipeline
    
    /// See `MacroEvaluator.backgroundQueue` for why this never happens on the main thread.
    private func evaluateOffMain(
        _ snippet: Snippet,
        fillInValues: [String: String] = [:],
        typedTrigger: String? = nil,
        then completion: @escaping @MainActor @Sendable (MacroEvaluationResult) -> Void
    ) {
        let allSnippets = SnippetStore.shared.snippets
        let groups = SnippetStore.shared.groups
        MacroEvaluator.backgroundQueue.async {
            let result = MacroEvaluator.shared.evaluate(
                snippet: snippet,
                fillInValues: fillInValues,
                allSnippets: allSnippets,
                groups: groups,
                typedTrigger: typedTrigger
            )
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(result) }
            }
        }
    }
    
    /// The expansion being evaluated. Nil once it is being typed, or was given up.
    private var evaluatingExpansion: UUID?
    
    /// Longest time typing is kept back while a snippet's scripts run. Shell macros stop after 5 s.
    private static let maxHoldTime: TimeInterval = MacroEvaluator.shellTimeout + 1.5
    
    /// Evaluates the snippet off the main thread, then replaces what was typed and records usage.
    /// `match` is nil when the snippet was picked rather than typed: there is nothing to replace or undo.
    private func expand(_ snippet: Snippet, fillInValues: [String: String] = [:], match: SnippetMatch?) {
        let store = SnippetStore.shared
        let monitor = KeyboardMonitor.shared
        monitor.beginHold()
        
        // AppleScripts can show dialogs that need the keyboard, for as long as the user likes. So the
        // abbreviation goes first, keys are released, and the result is typed wherever the caret is then.
        if MacroEvaluator.shared.runsAppleScript(snippet, allSnippets: store.snippets, groups: store.groups) {
            TextInjector.shared.inject(steps: [], backspaceCount: match?.backspaceCount ?? 0, delayMs: store.settings.expansionDelayMs) {
                Task { @MainActor in
                    monitor.endHold()
                    self.evaluateOffMain(snippet, fillInValues: fillInValues, typedTrigger: match?.typedAbbreviation) { result in
                        monitor.beginHold()
                        self.type(result, of: snippet, match: match, backspaceCount: 0)
                    }
                }
            }
            return
        }
        
        let id = UUID()
        evaluatingExpansion = id
        let targetApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.maxHoldTime) { [weak self] in
            guard let self, self.evaluatingExpansion == id else { return }
            logExpandiError("Expansion gave up: evaluating the snippet took too long")
            self.evaluatingExpansion = nil
            monitor.endHold(sending: match?.heldDelimiter)
        }
        
        evaluateOffMain(snippet, fillInValues: fillInValues, typedTrigger: match?.typedAbbreviation) { [weak self] result in
            guard let self, self.evaluatingExpansion == id else { return }
            self.evaluatingExpansion = nil
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == targetApp, !monitor.clickedWhileHolding else {
                // The user moved to another app or clicked elsewhere: deleting and pasting there would damage its content.
                monitor.endHold()
                return
            }
            self.type(result, of: snippet, match: match, backspaceCount: match?.backspaceCount ?? 0)
        }
    }
    
    private func type(_ result: MacroEvaluationResult, of snippet: Snippet, match: SnippetMatch?, backspaceCount: Int) {
        let settings = SnippetStore.shared.settings
        if settings.playSoundOnExpansion {
            SoundPlayer.shared.playExpansionSound(soundName: settings.soundName)
        }
        
        var expandedLength = 0
        var steps: [TextInjector.Step] = result.steps.map { step in
            switch step {
            case .key(let name):
                return .key(name)
            case .text(let source):
                let rendered = snippet.type == .formatted ? RichText.render(markdown: source) : nil
                let text = rendered?.plain ?? source
                expandedLength += text.count
                return .text(text, rtf: rendered?.rtf)
            }
        }
        var cursorOffset = result.canPlaceCursor ? result.cursorOffsetFromEnd : nil
        if let offset = cursorOffset, snippet.type == .formatted {
            // Count the cursor offset in rendered characters, not Markdown source characters
            cursorOffset = RichText.render(markdown: String(result.text.suffix(offset))).plain.count
        }
        if let trailing = match?.delimiterToReinsert {
            // The delimiter was deleted with the abbreviation; the cursor offset counts from the end.
            if case .text(let text, let rtf)? = steps.last {
                steps[steps.count - 1] = .text(text + trailing, rtf: rtf.map { _ in RichText.render(markdown: trailingSource(of: result) + trailing).rtf ?? Data() })
            } else {
                steps.append(.text(trailing, rtf: nil))
            }
            expandedLength += trailing.count
            if let offset = cursorOffset { cursorOffset = offset + trailing.count }
        }
        
        let heldDelimiter = match?.keepDelimiter == true ? match?.heldDelimiter : nil
        let undo = settings.backspaceUndoesExpansion && result.cursorOffsetFromEnd == nil && result.keyPresses.isEmpty
            ? pendingUndo(for: match, expandedLength: expandedLength) : nil
        let insertedLength = expandedLength
        
        TextInjector.shared.inject(
            steps: steps,
            backspaceCount: backspaceCount,
            cursorOffsetFromEnd: cursorOffset,
            delayMs: settings.expansionDelayMs,
            clipboardRestoreDelayMs: settings.clipboardRestoreDelayMs
        ) {
            Task { @MainActor in
                KeyboardMonitor.shared.endHold(sending: heldDelimiter, thenArm: undo)
                SnippetStore.shared.recordSnippetUsage(
                    snippetId: snippet.id,
                    abbreviationLength: match?.typedAbbreviation.count ?? 0,
                    expandedLength: insertedLength
                )
            }
        }
    }
    
    private func trailingSource(of result: MacroEvaluationResult) -> String {
        if case .text(let source)? = result.steps.last { return source }
        return ""
    }
    
    /// Backspace-to-undo for an expansion, or nil if deleting it wouldn't bring back what was there.
    private func pendingUndo(for match: SnippetMatch?, expandedLength: Int) -> PendingUndo? {
        guard let match, !match.typedText.isEmpty else { return nil }
        var length = expandedLength
        if match.heldDelimiter != nil, match.keepDelimiter, let delimiter = match.typedDelimiter {
            // Tab and Return may have moved the focus or sent a message.
            guard delimiter != "\t", delimiter != "\n" else { return nil }
            length += delimiter.count
        }
        // Very long expansions are quicker to undo with ⌘Z in the app itself.
        guard length <= 2_000 else { return nil }
        return PendingUndo(insertedLength: length, originalText: match.typedText, expiresAt: Date().addingTimeInterval(30))
    }
    
    // MARK: - KeyboardMonitorDelegate
    
    public nonisolated func keyboardMonitorDidRequestUndo(_ undo: PendingUndo) {
        Task { @MainActor in
            TextInjector.shared.inject(
                steps: [.text(undo.originalText, rtf: nil)],
                backspaceCount: undo.insertedLength,
                delayMs: SnippetStore.shared.settings.expansionDelayMs,
                clipboardRestoreDelayMs: SnippetStore.shared.settings.clipboardRestoreDelayMs
            ) {
                Task { @MainActor in KeyboardMonitor.shared.endHold() }
            }
        }
    }
    
    public nonisolated func keyboardMonitorDidMatchSnippet(_ match: SnippetMatch) {
        Task { @MainActor in
            // If snippet has dynamic fill-ins, bring up the Fill-In HUD dialog
            if self.fillInFields(of: match.snippet).isEmpty {
                self.expand(match.snippet, match: match)
            } else {
                self.showFillInModal(snippet: match.snippet, match: match)
            }
        }
    }
    
    private func fillInFields(of snippet: Snippet) -> [FillInField] {
        MacroEvaluator.shared.fillInFields(for: snippet, allSnippets: SnippetStore.shared.snippets, groups: SnippetStore.shared.groups)
    }
    
    // MARK: - Quick Search HUD
    
    public func toggleQuickSearchHUD() {
        if let panel = quickSearchPanel, panel.isVisible {
            closeQuickSearch()
            return
        }
        
        targetAppBeforeHUD = NSWorkspace.shared.frontmostApplication
        
        // Reuse one panel; the model is reset so the search starts fresh each time.
        let panel = quickSearchPanel ?? FocusablePanel.overlay(size: NSSize(width: 620, height: 380), style: .borderless)
        quickSearchModel.reset()
        if quickSearchPanel == nil {
            panel.isOpaque = false
            panel.backgroundColor = .clear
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
            // Clicking anywhere else dismisses it, like Spotlight
            NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.closeQuickSearch() }
            }
        }
        installQuickSearchKeys()
        panel.present()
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
        guard fillInFields(of: snippet).isEmpty else {
            showFillInModal(snippet: snippet, match: nil, copyInsteadOfTyping: true)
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
        // Expandi never became active, unless Quick Search was opened from its own window
        if targetAppBeforeHUD?.isActive == false { targetAppBeforeHUD?.activate() }
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self = self else { return }
            if self.fillInFields(of: snippet).isEmpty {
                self.expand(snippet, match: nil)
            } else {
                self.showFillInModal(snippet: snippet, match: nil)
            }
        }
    }
    
    // MARK: - Fill-in Modal
    
    private func showFillInModal(snippet: Snippet, match: SnippetMatch?, copyInsteadOfTyping: Bool = false) {
        fillInPanel?.close() // One form at a time; closing counts as cancelling
        
        let previousApp = NSWorkspace.shared.frontmostApplication
        let store = SnippetStore.shared
        let panel = FocusablePanel.overlay(size: NSSize(width: 500, height: 420), style: [.titled, .closable])
        panel.title = "Expandi — Fill in Variables"
        
        // Cancelling, Esc and the close button all leave what was typed as it was, delimiter included.
        panel.onClose = { [weak self] in
            self?.fillInPanel = nil
            guard let key = match?.heldDelimiter, match?.typedDelimiter != "\t", match?.typedDelimiter != "\n" else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { TextInjector.shared.send(key) }
        }
        
        let dialogView = FillInDialogView(
            snippet: snippet,
            trigger: store.trigger(for: snippet),
            allSnippets: store.snippets,
            groups: store.groups,
            rememberedValues: store.lastFillInValues(for: snippet.id),
            confirmTitle: copyInsteadOfTyping ? "Copy to Clipboard" : "Expand & Insert",
            onConfirm: { [weak self, weak panel] fillInValues in
                panel?.onClose = nil
                panel?.close()
                self?.fillInPanel = nil
                store.rememberFillInValues(fillInValues, for: snippet.id)
                if copyInsteadOfTyping {
                    self?.evaluateOffMain(snippet, fillInValues: fillInValues) { result in
                        AppDelegate.putOnClipboard(result.text, isRichText: snippet.type == .formatted)
                    }
                    return
                }
                if previousApp?.isActive == false { previousApp?.activate() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    self?.expand(snippet, fillInValues: fillInValues, match: match)
                }
            },
            onCancel: { [weak panel] in
                panel?.close()
            }
        )
        
        let content = NSHostingView(rootView: dialogView)
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        fillInPanel = panel
        panel.present()
        // Keys typed since the abbreviation go into the form, which is where the user is typing now
        KeyboardMonitor.shared.endHold()
    }
}
