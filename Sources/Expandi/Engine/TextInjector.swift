import Foundation
import AppKit
import CoreGraphics
import os

public final class TextInjector: @unchecked Sendable {
    public static let shared = TextInjector()
    
    /// Value stamped into `eventSourceUserData` on every event Expandi posts, so the keyboard
    /// monitor can recognise and ignore its own keystrokes without any shared mutable flag.
    public static let syntheticEventMarker: Int64 = 0x4558_5044 // "EXPD"
    
    public static func isSynthetic(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == syntheticEventMarker
    }
    
    private let injectingState = OSAllocatedUnfairLock(initialState: false)
    
    /// Whether the injector is currently generating synthetic events (thread-safe).
    public var isInjecting: Bool { injectingState.withLock { $0 } }
    
    private let queue = DispatchQueue(label: "app.expandi.injector", qos: .userInteractive)
    
    private let clipboard: ClipboardKeeper
    private let postEvent: @Sendable (CGEvent) -> Void
    
    /// Tests pass their own pasteboard and event handler, so nothing is typed for real.
    init(pasteboard: NSPasteboard = .general, postEvent: @escaping @Sendable (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        clipboard = ClipboardKeeper(pasteboard: pasteboard)
        self.postEvent = postEvent
    }
    
    public enum Step: Sendable {
        case text(String, rtf: Data?)
        case key(String)
    }
    
    /// Deletes `backspaceCount` characters, then performs `steps` in order. Runs on its own queue.
    public func inject(
        steps: [Step],
        backspaceCount: Int,
        cursorOffsetFromEnd: Int? = nil,
        delayMs: Int = 10,
        clipboardRestoreDelayMs: Int = 600,
        completion: (@Sendable () -> Void)? = nil
    ) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.injectingState.withLock { $0 = true }
            logExpandi("TextInjector: Starting injection (backspaces=\(backspaceCount), steps=\(steps.count))")
            
            defer {
                // Allow the target app a brief moment to catch up
                usleep(useconds_t(max(delayMs * 1500, 40_000)))
                self.injectingState.withLock { $0 = false }
                logExpandi("TextInjector: Finished injection")
                completion?()
            }
            
            let source = CGEventSource(stateID: .combinedSessionState)
            
            // 1. Delete the trigger abbreviation (or, for undo, the expansion)
            self.deleteBackward(backspaceCount, delayMs: delayMs, source: source)
            
            // 2. Pause to allow the active text editor to update its caret position
            usleep(useconds_t(max(delayMs * 3000, 35_000)))
            
            // 3. Paste text and press keys in the order the snippet has them
            var lastPaste: Date?
            for step in steps {
                switch step {
                case .text(let text, let rtf):
                    // The app reads the clipboard when it gets to the ⌘V, so don't replace it too soon.
                    if let lastPaste {
                        let wait = Double(max(delayMs * 10, 250)) / 1000 + lastPaste.timeIntervalSinceNow
                        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
                    }
                    self.pasteText(text: text, rtf: rtf, source: source, restoreAfterMs: clipboardRestoreDelayMs)
                    lastPaste = Date()
                case .key(let name):
                    usleep(useconds_t(max(delayMs * 2000, 25_000)))
                    if let code = Self.keyCode(named: name) { self.postKey(keyCode: code, flags: [], source: source) }
                    usleep(useconds_t(max(delayMs * 1000, 10_000)))
                }
            }
            
            // 4. Handle cursor repositioning if {{cursor}} macro was present
            if let offset = cursorOffsetFromEnd, offset > 0 {
                usleep(useconds_t(max(delayMs * 3000, 40_000)))
                for _ in 0..<offset {
                    self.postKey(keyCode: 0x7B, flags: [], source: source) // Left arrow
                    usleep(useconds_t(2000))
                }
            }
        }
    }
    
    static func keyCode(named name: String) -> CGKeyCode? {
        HotkeyManager.keyCodes[name].map { CGKeyCode($0) }
    }
    
    // MARK: - Clipboard Paste Injection
    
    /// The text the user has copied, even while an expansion is briefly using the clipboard.
    public func userClipboardText() -> String? { clipboard.userText() }
    
    /// Puts the user's clipboard back now instead of after the delay. Called on quit.
    public func restoreClipboardNow() { clipboard.restoreNow() }
    
    private func pasteText(text: String, rtf: Data?, source: CGEventSource?, restoreAfterMs: Int) {
        let token = clipboard.lend(text, rtf: rtf)
        
        // Post Cmd+V sequence cleanly to hardware event stream
        postCmdV(source: source)
        
        // Restore the previous clipboard (every item and type) once the target app has read it
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(max(100, restoreAfterMs))) { [clipboard] in
            clipboard.giveBack(token)
        }
    }
    
    // MARK: - Synthetic Key Events
    
    /// Sends a key the user pressed that was held back, marked so the keyboard monitor ignores it.
    func send(_ key: HeldKey) {
        post(key.event)
        if let up = key.event.copy() {
            up.type = .keyUp
            post(up)
        }
    }
    
    private func deleteBackward(_ count: Int, delayMs: Int, source: CGEventSource?) {
        // Undoing a long expansion at the careful pace used for abbreviations would take ~10 s per 1,000 characters.
        let isLong = count > 40
        for i in 0..<max(0, count) {
            postBackspace(source: source, holdTime: isLong ? 200 : 1_500)
            if isLong {
                usleep(i % 25 == 24 ? 8_000 : 800)
            } else {
                usleep(useconds_t(max(delayMs * 800, 6_000)))
            }
        }
    }
    
    private func postBackspace(source: CGEventSource?, holdTime: useconds_t) {
        // Virtual key 0x33 is Delete / Backspace
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: false) else {
            return
        }
        down.flags = []
        up.flags = []
        
        // Post exactly once to the system hardware event tap
        post(down)
        usleep(holdTime)
        post(up)
    }
    
    private func postCmdV(source: CGEventSource?) {
        // 1. Command down (virtual key 0x37 = Left Command)
        if let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: true) {
            cmdDown.flags = .maskCommand
            post(cmdDown)
        }
        usleep(4_000)
        
        // 2. 'V' down (virtual key 0x09 = 'V')
        if let vDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true) {
            vDown.flags = .maskCommand
            post(vDown)
        }
        usleep(12_000)
        
        // 3. 'V' up
        if let vUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false) {
            vUp.flags = .maskCommand
            post(vUp)
        }
        usleep(4_000)
        
        // 4. Command up
        if let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false) {
            cmdUp.flags = []
            post(cmdUp)
        }
    }
    
    private func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
        postEvent(event)
    }
    
    private func postKey(keyCode: CGKeyCode, flags: CGEventFlags, source: CGEventSource?) {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        
        down.flags = flags
        up.flags = flags
        
        // Post exactly once to system hardware event tap
        post(down)
        usleep(2_000)
        post(up)
    }
}


/// Borrows the clipboard for pasting and gives the user's content back afterwards. When expansions
/// overlap, the content from before the first one is kept, not the previous expansion's text.
final class ClipboardKeeper: @unchecked Sendable {
    private let lock = NSLock()
    private let pasteboard: NSPasteboard
    private var userContent: ClipboardSnapshot?
    private var ourChangeCount: Int?
    
    init(pasteboard: NSPasteboard) {
        self.pasteboard = pasteboard
    }
    
    /// True while the clipboard holds text we put there. False once anyone else has written to it.
    private var isLent: Bool { userContent != nil && pasteboard.changeCount == ourChangeCount }
    
    /// Puts `text` on the clipboard and returns a token for `giveBack`.
    func lend(_ text: String, rtf: Data? = nil) -> Int {
        lock.lock(); defer { lock.unlock() }
        if !isLent { userContent = ClipboardSnapshot.capture(from: pasteboard) }
        let count = ClipboardSnapshot.writeTransient(text, rtf: rtf, to: pasteboard)
        ourChangeCount = count
        return count
    }
    
    /// Restores the user's content, unless a later expansion still needs the clipboard.
    func giveBack(_ token: Int) {
        lock.lock(); defer { lock.unlock() }
        if ourChangeCount == token { restore() }
    }
    
    func restoreNow() {
        lock.lock(); defer { lock.unlock() }
        restore()
    }
    
    func userText() -> String? {
        lock.lock(); defer { lock.unlock() }
        return isLent ? userContent?.text : pasteboard.string(forType: .string)
    }
    
    private func restore() {
        if isLent { userContent?.restore(to: pasteboard) }
        userContent = nil
        ourChangeCount = nil
    }
}

/// A full copy of a pasteboard's items (all types, not just plain text) that can be put back later.
public struct ClipboardSnapshot: @unchecked Sendable {
    /// Markers from nspasteboard.org that clipboard managers honour: don't record, don't display.
    public static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    public static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    public static let autoGeneratedType = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
    
    let items: [[NSPasteboard.PasteboardType: Data]]
    
    public var isEmpty: Bool { items.isEmpty }
    
    /// The plain text in the snapshot, if any.
    public var text: String? {
        items.lazy.compactMap { $0[.string] }.first.flatMap { String(data: $0, encoding: .utf8) }
    }
    
    public static func capture(from pasteboard: NSPasteboard) -> ClipboardSnapshot {
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            var copy: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { copy[type] = data }
            }
            return copy
        }
        return ClipboardSnapshot(items: items.filter { !$0.isEmpty })
    }
    
    public func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(restored)
    }
    
    /// Puts `text` (and optional rich text) on the pasteboard marked as transient and concealed,
    /// so clipboard history tools skip it. Returns the resulting change count.
    @discardableResult
    public static func writeTransient(_ text: String, rtf: Data? = nil, to pasteboard: NSPasteboard) -> Int {
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if let rtf { item.setData(rtf, forType: .rtf) }
        item.setData(Data(), forType: transientType)
        item.setData(Data(), forType: concealedType)
        item.setData(Data(), forType: autoGeneratedType)
        pasteboard.writeObjects([item])
        return pasteboard.changeCount
    }
}
