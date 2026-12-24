import Foundation
import AppKit
import CoreGraphics
import ApplicationServices
import Carbon

/// A key press kept back from the target app, to be sent once the expansion is in place.
public struct HeldKey: @unchecked Sendable {
    let event: CGEvent
}

public struct SnippetMatch: Sendable {
    public let snippet: Snippet
    public let typedAbbreviation: String
    public let backspaceCount: Int
    public let keepDelimiter: Bool
    /// The delimiter typed after the abbreviation, to re-insert after the expansion when it is kept.
    /// It has already reached the app by the time Expandi deletes the abbreviation, so it is deleted too
    /// (unless it was held back, see `heldDelimiter`).
    public var delimiterToReinsert: String? { keepDelimiter && heldDelimiter == nil ? typedDelimiter : nil }
    /// The delimiter that triggered a delimiter-mode snippet (nil for immediate snippets).
    public let typedDelimiter: String?
    
    /// The delimiter key press when it was kept back instead of reaching the app. Tab or Return would
    /// otherwise move the focus or submit the form before the abbreviation could be replaced.
    public private(set) var heldDelimiter: HeldKey?
    
    /// The same match for a delimiter that never reached the app: there is less to delete, and the
    /// key press itself is sent afterwards instead of pasting the character.
    func holdingDelimiter(_ key: HeldKey) -> SnippetMatch {
        guard let typedDelimiter else { return self }
        var copy = SnippetMatch(snippet: snippet, typedAbbreviation: typedAbbreviation,
                                backspaceCount: backspaceCount - typedDelimiter.count,
                                keepDelimiter: keepDelimiter, typedDelimiter: typedDelimiter)
        copy.heldDelimiter = key
        return copy
    }
    
    /// Everything the expansion replaced: abbreviation plus delimiter. Typed back on undo.
    public var typedText: String { typedAbbreviation + (typedDelimiter ?? "") }
    
    public init(snippet: Snippet, typedAbbreviation: String, backspaceCount: Int, keepDelimiter: Bool, typedDelimiter: String? = nil) {
        self.snippet = snippet
        self.typedAbbreviation = typedAbbreviation
        self.backspaceCount = backspaceCount
        self.keepDelimiter = keepDelimiter
        self.typedDelimiter = typedDelimiter
    }
}

public protocol KeyboardMonitorDelegate: AnyObject, Sendable {
    func keyboardMonitorDidMatchSnippet(_ match: SnippetMatch)
    func keyboardMonitorDidRequestUndo(_ undo: PendingUndo)
}

/// The last expansion, which a Backspace pressed right after it turns back into the typed text.
public struct PendingUndo: Sendable, Equatable {
    /// Characters the expansion put into the document (deleted on undo).
    public let insertedLength: Int
    /// What the user had typed before the expansion (abbreviation plus delimiter), typed back on undo.
    public let originalText: String
    public let expiresAt: Date
    
    public init(insertedLength: Int, originalText: String, expiresAt: Date) {
        self.insertedLength = insertedLength
        self.originalText = originalText
        self.expiresAt = expiresAt
    }
    
    /// Backspace with no modifiers, before expiry, undoes. Any other key just cancels the chance.
    public func isUndoTrigger(keyCode: Int64, hasModifiers: Bool, now: Date = Date()) -> Bool {
        keyCode == 51 && !hasModifiers && now < expiresAt
    }
}

public final class KeyboardMonitor: @unchecked Sendable {
    public static let shared = KeyboardMonitor()
    
    public weak var delegate: KeyboardMonitorDelegate?
    
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalNSEventMonitor: Any?
    private var localNSEventMonitor: Any?
    private var permissionTimer: Timer?
    
    private var buffer = ""
    private let bufferLock = NSLock()
    private let maxBufferSize = 80
    
    public private(set) var isMonitoring = false
    public private(set) var isAccessibilityGranted = false
    
    // Precomputed matcher and frontmost app, so the tap callback does no scanning or workspace queries
    private var matcher = SnippetMatcher()
    private var frontmostBundleId: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    private let cacheLock = NSLock()
    
    public init() {
        checkAccessibilityPermissions()
        setupAppSwitchObserver()
    }
    
    /// True while some app has Secure Keyboard Entry enabled (password fields, Terminal's option, etc.).
    public static var isSecureInputActive: Bool { IsSecureEventInputEnabled() }
    
    /// Keys that move the caret or abandon input, after which typed text no longer ends at the caret:
    /// Escape, arrows, Home, End, Page Up/Down, forward delete.
    public static let caretMovingKeyCodes: Set<Int> = [53, 123, 124, 125, 126, 115, 119, 116, 121, 117]
    
    // MARK: - Holding Keys
    
    // From the moment an abbreviation matches until its expansion is in place, keys are kept back and
    // sent afterwards, in order. Otherwise they would land in the middle and be deleted with it.
    // Main thread only, like the event tap.
    
    public private(set) var isHolding = false
    private var heldKeys: [HeldKey] = []
    var sendKey: (HeldKey) -> Void = { TextInjector.shared.send($0) }
    
    /// Set while the abbreviation field in Expandi's own editor has focus, so half-typed abbreviations don't expand there.
    public var isEditingAbbreviation = false
    
    /// Keys can only be stopped by an event tap. Tests set the override to do without one.
    var canHoldOverride: Bool?
    private var canHold: Bool { canHoldOverride ?? (eventTap != nil && delegate != nil) }
    
    /// Starts keeping keys back, if possible.
    public func beginHold() {
        if !isHolding { clickedWhileHolding = false }
        if canHold { isHolding = true }
    }
    
    /// Whether the user clicked since the hold began: the caret may no longer be after the abbreviation.
    public private(set) var clickedWhileHolding = false
    
    func handleClick() {
        clickedWhileHolding = true
        disarmUndo()
        clearBuffer()
    }
    
    func hold(_ key: HeldKey) { heldKeys.append(key) }
    
    /// Sends `key` (the held delimiter), then everything typed in the meantime.
    public func endHold(sending key: HeldKey? = nil, thenArm undo: PendingUndo? = nil) {
        if let key { sendKey(key) }
        if let undo { armUndo(undo) }
        isHolding = false
        while !isHolding, !heldKeys.isEmpty {
            // Held keys can complete another abbreviation, which starts a new hold for the rest.
            let next = heldKeys.removeFirst()
            if handleKey(next.event) { sendKey(next) }
        }
    }
    
    // MARK: - Undo
    
    private var pendingUndo: PendingUndo?
    
    /// Called after an expansion finished typing. The next user key decides: Backspace undoes it.
    public func armUndo(_ undo: PendingUndo) {
        cacheLock.lock(); pendingUndo = undo; cacheLock.unlock()
    }
    
    public func disarmUndo() {
        cacheLock.lock(); pendingUndo = nil; cacheLock.unlock()
    }
    
    /// Returns the undo to perform if this key event triggers one. Any user key or click disarms it.
    private func takeUndo(keyCode: Int64, flags: CGEventFlags) -> PendingUndo? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        guard let undo = pendingUndo else { return nil }
        pendingUndo = nil
        let hasModifiers = !flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
        return undo.isUndoTrigger(keyCode: keyCode, hasModifiers: hasModifiers) ? undo : nil
    }
    
    // MARK: - Snapshot Sync
    
    public func updateCache(snippets: [Snippet], groups: [SnippetGroup], settings: AppSettings) {
        let built = SnippetMatcher(snippets: snippets, groups: groups, settings: settings)
        cacheLock.lock()
        self.matcher = built
        cacheLock.unlock()
    }
    
    // MARK: - Permissions
    
    @discardableResult
    public func checkAccessibilityPermissions(promptIfNeeded: Bool = false) -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: promptIfNeeded] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        self.isAccessibilityGranted = trusted
        if trusted && eventTap == nil && isMonitoring {
            DispatchQueue.main.async { [weak self] in
                self?.startEventTap()
            }
        }
        return trusted
    }
    
    public func promptForAccessibility() {
        checkAccessibilityPermissions(promptIfNeeded: true)
    }
    
    public func openSystemSettingsAccessibility() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }
    
    // MARK: - Lifecycle
    
    public func start() {
        if isMonitoring && eventTap != nil { return }
        logExpandi("KeyboardMonitor: start() invoked")
        isMonitoring = true
        checkAccessibilityPermissions()
        
        startEventTap()
        startNSEventFallback()
        startLocalEventMonitor()
        startHealthTimer()
    }
    
    public func restart() {
        logExpandi("KeyboardMonitor: restart() invoked")
        stop()
        start()
    }
    
    public func stop() {
        logExpandi("KeyboardMonitor: stop() invoked")
        stopEventTap()
        stopNSEventFallback()
        stopLocalEventMonitor()
        permissionTimer?.invalidate()
        permissionTimer = nil
        isMonitoring = false
    }
    
    public func clearBuffer() {
        bufferLock.lock()
        buffer.removeAll()
        bufferLock.unlock()
    }
    
    private func setupAppSwitchObserver() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self.cacheLock.lock()
            self.frontmostBundleId = app?.bundleIdentifier ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            self.cacheLock.unlock()
            self.clearBuffer()
            // If the event tap was not active, check if accessibility was granted in the background
            if self.eventTap == nil && self.isMonitoring {
                if self.checkAccessibilityPermissions() {
                    self.startEventTap()
                }
            }
        }
    }
    
    /// Permission can be granted or revoked at any time, and macOS can disable the tap (for example
    /// after sleep). Expansion would then stop silently, so check regularly and repair it.
    private func startHealthTimer() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.permissionTimer?.invalidate()
            self.permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
                guard let self = self else { timer.invalidate(); return }
                self.repairEventTap()
            }
        }
    }
    
    private func repairEventTap() {
        guard isMonitoring else { return }
        guard checkAccessibilityPermissions() else {
            // A tap left behind by a revoked permission never works again, even once it is granted back.
            if eventTap != nil { stopEventTap() }
            return
        }
        if let tap = eventTap, !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            if !CGEvent.tapIsEnabled(tap: tap) { stopEventTap() }
        }
        if eventTap == nil, startEventTap() {
            logExpandi("KeyboardMonitor: Event tap recovered")
        }
    }
    
    // MARK: - CGEventTap
    
    @discardableResult
    private func startEventTap() -> Bool {
        if eventTap != nil { return true }
        
        // Mouse clicks are observed only to reset the buffer: the caret may have moved.
        let eventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
        let observer = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        
        // 1. Try HID Level first (hardware level before application filtering)
        var tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { (proxy, type, event, refcon) -> Unmanaged<CGEvent>? in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<KeyboardMonitor>.fromOpaque(refcon).takeUnretainedValue()
                return monitor.handleEventTap(proxy: proxy, type: type, event: event)
            },
            userInfo: observer
        )
        
        // 2. Fallback to Session Level if HID level tap is not available
        if tap == nil {
            tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: CGEventMask(eventMask),
                callback: { (proxy, type, event, refcon) -> Unmanaged<CGEvent>? in
                    guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                    let monitor = Unmanaged<KeyboardMonitor>.fromOpaque(refcon).takeUnretainedValue()
                    return monitor.handleEventTap(proxy: proxy, type: type, event: event)
                },
                userInfo: observer
            )
        }
        
        guard let validTap = tap else {
            logExpandi("KeyboardMonitor: CGEvent.tapCreate failed (Accessibility permission required)")
            return false
        }
        
        self.eventTap = validTap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, validTap, 0)
        self.runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: validTap, enable: true)
        logExpandi("KeyboardMonitor: Event tap successfully created and enabled!")
        return true
    }
    
    private func stopEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
                self.runLoopSource = nil
            }
            self.eventTap = nil
            // Nothing can finish the hold in order any more: let the keys through now.
            endHold()
            logExpandi("KeyboardMonitor: Event tap stopped")
        }
    }
    
    private func handleEventTap(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            logExpandi("KeyboardMonitor: Tap disabled by system, re-enabling...")
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        
        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
            handleClick()
            return Unmanaged.passUnretained(event)
        }
        
        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }
        
        // Skip keystrokes synthesized by Expandi's text injector
        if TextInjector.isSynthetic(event) {
            return Unmanaged.passUnretained(event)
        }
        
        if isHolding {
            // The app switcher can't be replayed: it needs ⌘ to be physically down.
            let isAppSwitcher = event.flags.contains(.maskCommand) && event.getIntegerValueField(.keyboardEventKeycode) == 48
            guard !isAppSwitcher, let copy = event.copy() else { return Unmanaged.passUnretained(event) }
            hold(HeldKey(event: copy))
            return nil
        }
        return handleKey(event) ? Unmanaged.passUnretained(event) : nil
    }
    
    /// Tracks a key the user pressed and starts an expansion or undo if it completes one.
    /// Returns false if the key must not reach the app.
    func handleKey(_ event: CGEvent) -> Bool {
        let flags = event.flags
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        
        // Backspace right after an expansion: swallow it and restore what was typed instead.
        if let undo = takeUndo(keyCode: keyCode, flags: flags) {
            clearBuffer()
            beginHold()
            delegate?.keyboardMonitorDidRequestUndo(undo)
            return false
        }
        
        // If Cmd or Ctrl is held down, clear buffer (shortcuts like Cmd+C, Cmd+V shouldn't trigger snippets)
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            clearBuffer()
            return true
        }
        
        // Handle Backspace (keyCode 51)
        if keyCode == 51 {
            deleteBackward(wholeWord: flags.contains(.maskAlternate))
            return true
        }
        
        // Escape, arrows and other caret-moving keys
        if Self.caretMovingKeyCodes.contains(Int(keyCode)) {
            clearBuffer()
            return true
        }
        
        // Extract Unicode string from event
        var length = 0
        event.keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &length, unicodeString: nil)
        guard length > 0 else { return true }
        
        var chars = [UniChar](repeating: 0, count: length)
        event.keyboardGetUnicodeString(maxStringLength: length, actualStringLength: &length, unicodeString: &chars)
        let typedString = SnippetMatcher.normalizeTyped(String(utf16CodeUnits: chars, count: length))
        
        guard !typedString.isEmpty else { return true }
        
        // Append typed characters to buffer
        bufferLock.lock()
        buffer.append(typedString)
        if buffer.count > maxBufferSize {
            buffer = String(buffer.suffix(maxBufferSize))
        }
        let currentBuffer = buffer
        bufferLock.unlock()
        
        // Check for matching snippets
        if let match = checkForMatch(in: currentBuffer, lastTyped: typedString) {
            logExpandi("KeyboardMonitor: matched a snippet")
            clearBuffer()
            if canHold, match.typedDelimiter != nil, let copy = event.copy() {
                beginHold()
                delegate?.keyboardMonitorDidMatchSnippet(match.holdingDelimiter(HeldKey(event: copy)))
                return false
            }
            beginHold()
            delegate?.keyboardMonitorDidMatchSnippet(match)
        }
        
        return true
    }
    
    private func deleteBackward(wholeWord: Bool) {
        bufferLock.lock()
        // ⌥⌫ removes an unknown number of characters, so what is left before the caret is unknown.
        if wholeWord { buffer.removeAll() } else if !buffer.isEmpty { buffer.removeLast() }
        bufferLock.unlock()
    }
    
    // MARK: - NSEvent Fallback & Local Monitors
    
    private func startNSEventFallback() {
        stopNSEventFallback()
        globalNSEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self = self else { return }
            if self.eventTap == nil {
                if event.type == .keyDown { self.processNSEvent(event) } else { self.clearBuffer() }
            }
        }
    }
    
    private func stopNSEventFallback() {
        if let monitor = globalNSEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalNSEventMonitor = nil
        }
    }
    
    private func startLocalEventMonitor() {
        stopLocalEventMonitor()
        localNSEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self = self else { return event }
            // If the global event tap didn't intercept within our own windows, process it here
            if self.eventTap == nil {
                self.processNSEvent(event)
            }
            return event
        }
    }
    
    private func stopLocalEventMonitor() {
        if let monitor = localNSEventMonitor {
            NSEvent.removeMonitor(monitor)
            localNSEventMonitor = nil
        }
    }
    
    private func processNSEvent(_ event: NSEvent) {
        // This path can't swallow keys, so Backspace-to-undo is unavailable here.
        disarmUndo()
        if let cg = event.cgEvent, TextInjector.isSynthetic(cg) { return }
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            clearBuffer()
            return
        }
        if event.keyCode == 51 {
            deleteBackward(wholeWord: event.modifierFlags.contains(.option))
            return
        }
        if Self.caretMovingKeyCodes.contains(Int(event.keyCode)) {
            clearBuffer()
            return
        }
        guard let rawChars = event.characters, !rawChars.isEmpty else { return }
        let chars = SnippetMatcher.normalizeTyped(rawChars)
        
        bufferLock.lock()
        buffer.append(chars)
        if buffer.count > maxBufferSize {
            buffer = String(buffer.suffix(maxBufferSize))
        }
        let currentBuffer = buffer
        bufferLock.unlock()
        
        if let match = checkForMatch(in: currentBuffer, lastTyped: chars) {
            logExpandi("KeyboardMonitor (NSEvent fallback): matched a snippet")
            clearBuffer()
            delegate?.keyboardMonitorDidMatchSnippet(match)
        }
    }
    
    // MARK: - Matching Logic
    
    private func checkForMatch(in currentBuffer: String, lastTyped: String) -> SnippetMatch? {
        cacheLock.lock()
        let matcher = self.matcher
        let frontmost = self.frontmostBundleId
        cacheLock.unlock()
        
        guard matcher.isEnabled else { return nil }
        if isEditingAbbreviation, frontmost == Bundle.main.bundleIdentifier { return nil }
        // A password field (or another app) has secure keyboard entry on: never expand there.
        if Self.isSecureInputActive { return nil }
        return matcher.match(buffer: currentBuffer, lastTyped: lastTyped, frontmostApp: frontmost)
    }
}
