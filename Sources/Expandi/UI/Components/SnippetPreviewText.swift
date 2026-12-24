import SwiftUI
import AppKit

/// Evaluated snippet text as it will be pasted: Rich Text snippets are shown formatted.
struct SnippetPreviewText: View {
    let text: String
    let isRichText: Bool
    var font: Font = .system(size: 12, design: .monospaced)
    
    @State private var rendered: (source: String, text: AttributedString)?
    
    var body: some View {
        Group {
            if isRichText, let rendered, rendered.source == text {
                Text(rendered.text)
            } else {
                Text(text).font(font)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Rendering HTML runs the run loop, which must not happen while SwiftUI is computing a body.
        .task(id: isRichText ? text : nil) {
            guard isRichText else { return }
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            let attributed = NSMutableAttributedString(attributedString: RichText.render(markdown: text).attributed)
            // Fixed colors from imported HTML can be unreadable in Dark Mode; this is only a preview
            attributed.removeAttribute(.foregroundColor, range: NSRange(location: 0, length: attributed.length))
            if let converted = try? AttributedString(attributed, including: \.appKit) { rendered = (text, converted) }
        }
    }
}
