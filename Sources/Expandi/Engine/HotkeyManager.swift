import Foundation
import AppKit
import Carbon

public final class HotkeyManager: @unchecked Sendable {
    public static let shared = HotkeyManager()
    
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var action: (@Sendable () -> Void)?
    
    /// Why the last registration failed, if it did (unknown key, or the shortcut is taken by another app).
    public private(set) var registrationError: String?
    
    public init() {}
    
    /// Registers a global shortcut such as "Option+Space" or "Cmd+Shift+F5". Returns false and sets
    /// `registrationError` if the shortcut can't be parsed or macOS refuses it.
    @discardableResult
    public func register(shortcut: String, action: @escaping @Sendable () -> Void) -> Bool {
        unregister()
        self.action = action
        
        guard let (keyCode, modifiers) = Self.parseShortcut(shortcut) else {
            registrationError = "“\(shortcut)” isn't a shortcut Expandi understands."
            logExpandiError("HotkeyManager: \(registrationError!)")
            return false
        }
        
        let hotKeyID = EventHotKeyID(signature: OSType(0x45585044), id: 1) // "EXPD"
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        
        let handlerCallback: EventHandlerUPP = { (_, event, _) -> OSStatus in
            HotkeyManager.shared.handleHotKey()
            return noErr
        }
        
        InstallEventHandler(GetApplicationEventTarget(), handlerCallback, 1, &eventType, nil, &eventHandler)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr else {
            registrationError = "“\(Self.displayString(for: shortcut))” is already used by macOS or another app. Pick a different shortcut."
            logExpandiError("HotkeyManager: RegisterEventHotKey failed (\(status)) for \(shortcut)")
            hotKeyRef = nil
            return false
        }
        registrationError = nil
        return true
    }
    
    public func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = eventHandler {
            RemoveEventHandler(handler)
            eventHandler = nil
        }
    }
    
    private func handleHotKey() {
        DispatchQueue.main.async { [weak self] in
            self?.action?()
        }
    }
    
    // MARK: - Parsing
    
    static let modifierNames: [String: Int] = [
        "cmd": cmdKey, "command": cmdKey, "⌘": cmdKey,
        "option": optionKey, "alt": optionKey, "opt": optionKey, "⌥": optionKey,
        "shift": shiftKey, "⇧": shiftKey,
        "control": controlKey, "ctrl": controlKey, "⌃": controlKey
    ]
    
    static let keyCodes: [String: Int] = {
        var map: [String: Int] = [
            "space": kVK_Space, "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab,
            "escape": kVK_Escape, "esc": kVK_Escape, "delete": kVK_Delete, "backspace": kVK_Delete,
            "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
            "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
            ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period,
            "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave
        ]
        let letters: [(String, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
            ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
            ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y),
            ("z", kVK_ANSI_Z),
            ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4),
            ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9),
            ("f1", kVK_F1), ("f2", kVK_F2), ("f3", kVK_F3), ("f4", kVK_F4), ("f5", kVK_F5), ("f6", kVK_F6),
            ("f7", kVK_F7), ("f8", kVK_F8), ("f9", kVK_F9), ("f10", kVK_F10), ("f11", kVK_F11), ("f12", kVK_F12)
        ]
        for (name, code) in letters { map[name] = code }
        return map
    }()
    
    /// Canonical key name for a virtual key code ("space", "e", "f5"), or nil if unsupported.
    public static func keyName(forKeyCode code: Int) -> String? {
        let preferred = ["space", "return", "tab", "escape", "delete", "left", "right", "up", "down",
                         "home", "end", "pageup", "pagedown"]
        if let name = preferred.first(where: { keyCodes[$0] == code }) { return name }
        return keyCodes.filter { $0.value == code }.map(\.key).min()
    }
    
    /// Parses "Option+Space", "Cmd+Shift+E", "Ctrl+Alt+F5". Returns nil for unknown keys or no key.
    public static func parseShortcut(_ shortcut: String) -> (keyCode: UInt32, modifiers: UInt32)? {
        var modifiers: UInt32 = 0
        var key: String?
        // Split on "+", but allow "+" itself? Not supported; "=" covers the plus key.
        for raw in shortcut.components(separatedBy: "+") {
            let part = raw.trimmingCharacters(in: .whitespaces).lowercased()
            guard !part.isEmpty else { continue }
            if let mod = modifierNames[part] {
                modifiers |= UInt32(mod)
            } else if key == nil {
                key = part
            } else {
                return nil // two non-modifier keys
            }
        }
        guard let key, let code = keyCodes[key] else { return nil }
        return (UInt32(code), modifiers)
    }
    
    /// "Cmd+Shift+E" → "⇧⌘E"
    public static func displayString(for shortcut: String) -> String {
        var symbols = ""
        var keyName = ""
        let parts = shortcut.components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let order: [(Int, String)] = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        let mods = Set(parts.compactMap { modifierNames[$0] })
        for (mod, symbol) in order where mods.contains(mod) { symbols += symbol }
        if let key = parts.first(where: { modifierNames[$0] == nil }) {
            keyName = key.count == 1 ? key.uppercased() : key.capitalized
        }
        return symbols + keyName
    }
}
