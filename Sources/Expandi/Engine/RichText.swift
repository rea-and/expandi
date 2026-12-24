import AppKit

/// Rich Text snippets are written in Markdown (**bold**, *italic*, `code`, ~~strike~~, [link](url))
/// and pasted as RTF, with the rendered plain text as a fallback for apps that only take text.
public enum RichText {
    public struct Rendered {
        public let plain: String
        public let rtf: Data?
        /// For previews.
        public let attributed: NSAttributedString
    }

    /// Content imported from other expanders is HTML (<span>, <div>, <br>); everything else is Markdown.
    public static func looksLikeHTML(_ text: String) -> Bool {
        text.range(of: #"<(span|div|br|p|b|i|u|strong|em|a|font)\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Renders Markdown or HTML. HTML rendering uses WebKit, so call this on the main thread.
    public static func render(markdown: String, baseFontSize: CGFloat = NSFont.systemFontSize) -> Rendered {
        if looksLikeHTML(markdown), let html = renderHTML(markdown) {
            return html
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else {
            return Rendered(plain: markdown, rtf: nil, attributed: NSAttributedString(string: markdown))
        }

        let base = NSFont.systemFont(ofSize: baseFontSize)
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            var attrs: [NSAttributedString.Key: Any] = [:]
            var font = base
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    font = NSFont.monospacedSystemFont(ofSize: baseFontSize, weight: .regular)
                }
                if intent.contains(.stronglyEmphasized) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                }
                if intent.contains(.emphasized) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                }
                if intent.contains(.strikethrough) {
                    attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
            }
            attrs[.font] = font
            if let link = run.link { attrs[.link] = link }
            result.append(NSAttributedString(string: text, attributes: attrs))
        }

        let rtf = try? result.data(
            from: NSRange(location: 0, length: result.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
        return Rendered(plain: result.string, rtf: rtf, attributed: result)
    }

    private static func renderHTML(_ html: String) -> Rendered? {
        guard let data = html.data(using: .utf8),
              let attributed = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.html,
                          .characterEncoding: String.Encoding.utf8.rawValue],
                documentAttributes: nil
              ) else { return nil }
        let trimmed = attributed.string.hasSuffix("\n") && !html.hasSuffix("\n")
            ? attributed.attributedSubstring(from: NSRange(location: 0, length: attributed.length - 1))
            : attributed
        let rtf = try? trimmed.data(
            from: NSRange(location: 0, length: trimmed.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )
        return Rendered(plain: trimmed.string, rtf: rtf, attributed: trimmed)
    }
}
