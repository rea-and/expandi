import Foundation
import AppKit
import CoreGraphics
import ApplicationServices
import Carbon

public struct SnippetMatch: Sendable {
    public let snippet: Snippet
    public let typedAbbreviation: String
    public let backspaceCount: Int
    public let keepDelimiter: Bool
    /// The delimiter typed after the abbreviation, to re-insert after the expansion when it is kept.
    /// It has already reached the app by the time Expandi deletes the abbreviation, so it is deleted too.
    public var delimiterToReinsert: String? { keepDelimiter ? typedDelimiter : nil }
    /// The delimiter that triggered a delimiter-mode snippet (nil for immediate snippets).
    public let typedDelimiter: String?
    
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
        
        let started = startEventTap()
        startNSEventFallback()
        startLocalEventMonitor()
        
        if !started {
            startPermissionPollTimer()
        }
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
    
    private func startPermissionPollTimer() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.permissionTimer?.invalidate()
            
            self.permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
                guard let self = self else { timer.invalidate(); return }
                if self.checkAccessibilityPermissions() {
                    let created = self.startEventTap()
                    if created {
                        logExpandi("KeyboardMonitor: Event tap auto-recovered after permission grant!")
                        timer.invalidate()
                        self.permissionTimer = nil
                    }
                }
            }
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
                guard let refcon = refcon else { return Unmanaged.passRetained(event) }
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
                    guard let refcon = refcon else { return Unmanaged.passRetained(event) }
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
            logExpandi("KeyboardMonitor: Event tap stopped")
        }
    }
    
    private func handleEventTap(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            logExpandi("KeyboardMonitor: Tap disabled by system, re-enabling...")
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passRetained(event)
        }
        
        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown {
            disarmUndo()
            clearBuffer()
            return Unmanaged.passRetained(event)
        }
        
        guard type == .keyDown else {
            return Unmanaged.passRetained(event)
        }
        
        // Skip keystrokes synthesized by Expandi's text injector
        if TextInjector.isSynthetic(event) {
            return Unmanaged.passRetained(event)
        }
        
        let flags = event.flags
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        
        // Backspace right after an expansion: swallow it and restore what was typed instead.
        if let undo = takeUndo(keyCode: keyCode, flags: flags) {
            clearBuffer()
            delegate?.keyboardMonitorDidRequestUndo(undo)
            return nil
        }
        
        // If Cmd or Ctrl is held down, clear buffer (shortcuts like Cmd+C, Cmd+V shouldn't trigger snippets)
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            clearBuffer()
            return Unmanaged.passRetained(event)
        }
        
        // Handle Backspace (keyCode 51)
        if keyCode == 51 {
            bufferLock.lock()
            if !buffer.isEmpty {
                buffer.removeLast()
            }
            bufferLock.unlock()
            return Unmanaged.passRetained(event)
        }
        
        // Escape, arrows and other caret-moving keys
        if Self.caretMovingKeyCodes.contains(Int(keyCode)) {
            clearBuffer()
            return Unmanaged.passRetained(event)
        }
        
        // Extract Unicode string from event
        var length = 0
        event.keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &length, unicodeString: nil)
        guard length > 0 else { return Unmanaged.passRetained(event) }
        
        var chars = [UniChar](repeating: 0, count: length)
        event.keyboardGetUnicodeString(maxStringLength: length, actualStringLength: &length, unicodeString: &chars)
        let typedString = SnippetMatcher.normalizeTyped(String(utf16CodeUnits: chars, count: length))
        
        guard !typedString.isEmpty else { return Unmanaged.passRetained(event) }
        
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
            delegate?.keyboardMonitorDidMatchSnippet(match)
        }
        
        return Unmanaged.passRetained(event)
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
            bufferLock.lock()
            if !buffer.isEmpty { buffer.removeLast() }
            bufferLock.unlock()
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
        // A password field (or another app) has secure keyboard entry on: never expand there.
        if Self.isSecureInputActive { return nil }
        return matcher.match(buffer: currentBuffer, lastTyped: lastTyped, frontmostApp: frontmost)
    }
}
