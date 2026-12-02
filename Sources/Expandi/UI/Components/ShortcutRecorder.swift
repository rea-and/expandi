import SwiftUI
import AppKit
import Carbon

/// Click, then press a key combination (with ⌘, ⌥ or ⌃) to set a global shortcut. Esc cancels.
struct ShortcutRecorder: View {
    let shortcut: String
    let onChange: (String) -> Void
    var onRecordingChange: (Bool) -> Void = { _ in }

    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var hint: String?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                isRecording ? stop() : start()
            } label: {
                Text(isRecording ? "Type shortcut…" : HotkeyManager.displayString(for: shortcut))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .frame(minWidth: 110)
            }
            .buttonStyle(.bordered)
            .tint(isRecording ? .accentColor : nil)
            .help("Click, then press the new shortcut. Esc cancels.")

            if let hint {
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        isRecording = true
        hint = nil
        onRecordingChange(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event)
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if isRecording { onRecordingChange(false) }
        isRecording = false
    }

    private func handle(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            stop()
            return
        }
        guard let value = Self.shortcutString(keyCode: Int(event.keyCode), flags: event.modifierFlags) else {
            hint = "Include ⌘, ⌥ or ⌃"
            return
        }
        stop()
        onChange(value)
    }

    /// Builds "Cmd+Shift+E" from a key event, or nil if it has no ⌘/⌥/⌃ or the key isn't supported.
    static func shortcutString(keyCode: Int, flags: NSEvent.ModifierFlags) -> String? {
        let flags = flags.intersection(.deviceIndependentFlagsMask)
        guard !flags.intersection([.command, .option, .control]).isEmpty else { return nil }
        guard let key = HotkeyManager.keyName(forKeyCode: keyCode) else { return nil }
        var parts: [String] = []
        if flags.contains(.control) { parts.append("Ctrl") }
        if flags.contains(.option) { parts.append("Option") }
        if flags.contains(.shift) { parts.append("Shift") }
        if flags.contains(.command) { parts.append("Cmd") }
        parts.append(key.count == 1 ? key.uppercased() : key.capitalized)
        return parts.joined(separator: "+")
    }
}
