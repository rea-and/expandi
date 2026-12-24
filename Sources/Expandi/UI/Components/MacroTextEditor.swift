import SwiftUI
import AppKit

/// Lets toolbar buttons insert text at the caret of a `MacroTextEditor`.
@MainActor
final class EditorCaret: ObservableObject {
    fileprivate weak var textView: NSTextView?
    
    /// Replaces the selection, or inserts at the caret. Undoable with ⌘Z. Returns false if there is no editor.
    func insert(_ text: String) -> Bool {
        guard let textView, textView.isEditable else { return false }
        textView.insertText(text, replacementRange: textView.selectedRange())
        textView.window?.makeFirstResponder(textView)
        return true
    }
}

/// Plain text editor for snippet content. Unlike SwiftUI's TextEditor it exposes the caret, and it never
/// "corrects" quotes and dashes, which would break code and macros.
struct MacroTextEditor: NSViewRepresentable {
    @Binding var text: String
    /// Changes when another snippet is shown, so undo can't bring back the previous one's text.
    let documentID: UUID
    var isEditable = true
    let caret: EditorCaret
    
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.usesFindBar = true
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textColor = .textColor
        view.defaultParagraphStyle = style
        view.typingAttributes[.paragraphStyle] = style
        view.textContainerInset = NSSize(width: 8, height: 12)
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.setAccessibilityLabel("Snippet content")
        return scroll
    }
    
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.text = $text
        caret.textView = view
        view.isEditable = isEditable
        let isNewDocument = context.coordinator.documentID != documentID
        context.coordinator.documentID = documentID
        if view.string != text {
            view.string = text
            if let style = view.defaultParagraphStyle, let storage = view.textStorage {
                storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
            }
        }
        if isNewDocument {
            view.undoManager?.removeAllActions(withTarget: view.textStorage as Any)
            view.breakUndoCoalescing()
            context.coordinator.undoManager.removeAllActions()
            view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
    }
    
    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var documentID: UUID?
        let undoManager = UndoManager()
        
        init(text: Binding<String>) { self.text = text }
        
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }
        
        func undoManager(for view: NSTextView) -> UndoManager? { undoManager }
    }
}
