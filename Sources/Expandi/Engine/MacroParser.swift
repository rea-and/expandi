import Foundation

/// One `{{name:arguments}}` macro found in a snippet.
struct MacroCall: Equatable {
    let name: String
    /// Text after "name:" (or after "date" for offsets such as "+7d"). Nil when there is none.
    let arguments: String?
    /// The macro exactly as written, to put back when it turns out not to be valid.
    let raw: String
}

enum MacroPiece: Equatable {
    case literal(String)
    case macro(MacroCall)
}

/// Splits snippet text into literal text and macros. Braces are balanced, so arguments can contain
/// `awk '{print $1}'` or another macro. Anything that isn't a known macro (`{{ user.name }}`) is literal.
enum MacroParser {
    static let fillInNames: Set<String> = ["fill", "multiline", "datepicker", "choice", "opt"]
    static let dateNames: Set<String> = ["date", "time", "datetime", "timestamp"]
    /// Macros that must have arguments.
    private static let argumentNames: Set<String> = fillInNames.union(["shell", "applescript", "snippet", "key"])
    /// Macros that never have arguments.
    private static let bareNames: Set<String> = ["clipboard", "cursor", "datetime", "timestamp", "show_at_top"]
    /// Macros that may have arguments.
    private static let optionalNames: Set<String> = ["date", "time"]

    static func parse(_ text: String) -> [MacroPiece] {
        guard text.contains("{{") else { return text.isEmpty ? [] : [.literal(text)] }
        let chars = Array(text)
        var pieces: [MacroPiece] = []
        var literal = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "{", i + 1 < chars.count, chars[i + 1] == "{", let (call, end) = macro(in: chars, at: i) {
                if !literal.isEmpty { pieces.append(.literal(literal)); literal = "" }
                pieces.append(.macro(call))
                i = end
            } else {
                literal.append(chars[i])
                i += 1
            }
        }
        if !literal.isEmpty { pieces.append(.literal(literal)) }
        return pieces
    }

    private static func macro(in chars: [Character], at start: Int) -> (MacroCall, end: Int)? {
        var i = start + 2
        var name = ""
        while i < chars.count, chars[i] == "_" || (chars[i].isASCII && chars[i].isLetter) {
            name.append(chars[i])
            i += 1
        }
        guard i < chars.count else { return nil }

        func call(_ arguments: String?, end: Int) -> (MacroCall, end: Int) {
            (MacroCall(name: name, arguments: arguments, raw: String(chars[start..<end])), end)
        }

        if chars[i] == "}" {
            guard i + 1 < chars.count, chars[i + 1] == "}",
                  bareNames.contains(name) || optionalNames.contains(name) else { return nil }
            return call(nil, end: i + 2)
        }

        let bodyStart: Int
        if chars[i] == ":" {
            guard argumentNames.contains(name) || optionalNames.contains(name) else { return nil }
            bodyStart = i + 1
        } else if name == "date", chars[i] == "+" || chars[i] == "-" {
            bodyStart = i // {{date+7d}}
        } else {
            return nil
        }
        guard let bodyEnd = closingBraces(in: chars, from: bodyStart), bodyEnd > bodyStart else { return nil }
        return call(String(chars[bodyStart..<bodyEnd]), end: bodyEnd + 2)
    }

    /// Index of the "}}" that closes a macro: the balanced one if there is one, else simply the first.
    private static func closingBraces(in chars: [Character], from start: Int) -> Int? {
        var depth = 2
        var first: Int?
        for i in start..<chars.count {
            if first == nil, chars[i] == "}", i + 1 < chars.count, chars[i + 1] == "}" { first = i }
            if chars[i] == "{" { depth += 1 }
            if chars[i] == "}" {
                depth -= 1
                if depth == 0 { return i > start && chars[i - 1] == "}" ? i - 1 : first }
            }
        }
        return first
    }

    // MARK: - Arguments

    /// "Label:default=anything, even with : or ," → ("Label", "anything, even with : or ,")
    static func labelAndDefault(_ raw: String) -> (label: String, defaultValue: String) {
        let (label, rest) = splitLabel(raw)
        guard let rest else { return (label, "") }
        return (label, value(of: "default", in: rest)?.value ?? "")
    }

    static func datePicker(_ raw: String) -> (label: String, format: String) {
        let (label, rest) = splitLabel(raw)
        let format = rest.flatMap { value(of: "format", in: $0)?.value }
        return (label, format.map(MacroEvaluator.normalizeDateFormat) ?? "yyyy-MM-dd")
    }

    /// "Time:9:00 AM,2:00 PM:default=2:00 PM" → options ["9:00 AM", "2:00 PM"], default "2:00 PM"
    static func choice(_ raw: String) -> (label: String, options: [String], defaultValue: String) {
        let (label, rest) = splitLabel(raw)
        guard let rest else { return (label, [], "") }
        let found = value(of: "default", in: rest)
        let options = (found?.before ?? rest)
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let wanted = found?.value.trimmingCharacters(in: .whitespaces) ?? ""
        // A default that isn't one of the options would leave the menu with nothing selected.
        let usable = options.isEmpty || options.contains(wanted)
        return (label, options, usable && !wanted.isEmpty ? wanted : (options.first ?? ""))
    }

    static func optionalSection(_ raw: String) -> (label: String, content: String) {
        guard let colon = raw.firstIndex(of: ":") else { return ("Include optional section", raw) }
        return (raw[..<colon].trimmingCharacters(in: .whitespaces), String(raw[raw.index(after: colon)...]))
    }

    /// "offset=+7d,format=MMMM d, yyyy" (either order). Without "offset="/"format=" it is all a format.
    static func dateParameters(_ raw: String) -> (offset: String?, format: String?) {
        guard raw.range(of: #"(^|,)\s*(offset|format)\s*="#, options: .regularExpression) != nil else {
            return (nil, raw)
        }
        var head = raw
        var format: String?
        var offset: String?
        if let r = raw.range(of: #"(^|,)\s*format\s*="#, options: .regularExpression) {
            head = String(raw[..<r.lowerBound])
            var value = String(raw[r.upperBound...])
            if let tail = value.range(of: #",\s*offset\s*=[^,]*$"#, options: .regularExpression) {
                offset = value[tail].components(separatedBy: "=").last
                value.removeSubrange(tail)
            }
            format = value.trimmingCharacters(in: .whitespaces)
        }
        if let r = head.range(of: #"offset\s*=[^,]*"#, options: .regularExpression) {
            offset = head[r].components(separatedBy: "=").last
        }
        return (offset?.trimmingCharacters(in: .whitespaces), format)
    }

    private static func splitLabel(_ raw: String) -> (label: String, rest: String?) {
        guard let colon = raw.firstIndex(of: ":") else { return (raw.trimmingCharacters(in: .whitespaces), nil) }
        return (raw[..<colon].trimmingCharacters(in: .whitespaces), String(raw[raw.index(after: colon)...]))
    }

    /// Finds "key=" at the start or after a colon; its value runs to the end.
    private static func value(of key: String, in text: String) -> (before: String, value: String)? {
        guard let r = text.range(of: "(^|:)\\s*\(key)=", options: .regularExpression) else { return nil }
        return (String(text[..<r.lowerBound]), String(text[r.upperBound...]))
    }
}
