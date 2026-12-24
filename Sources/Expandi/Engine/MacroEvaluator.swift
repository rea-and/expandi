import Foundation
import AppKit

public struct MacroEvaluationResult: Sendable {
    /// What to do in the target app, in order: paste text, press a key.
    public enum Step: Sendable, Equatable {
        case text(String)
        case key(String)
    }
    
    public let steps: [Step]
    /// All the text, without key presses.
    public let text: String
    /// Characters between {{cursor}} and the end of the text.
    public let cursorOffsetFromEnd: Int?
    /// False when keys are pressed after {{cursor}}: the caret can't be moved back reliably then.
    public let canPlaceCursor: Bool
    
    public var keyPresses: [String] {
        steps.compactMap { if case .key(let name) = $0 { return name } else { return nil } }
    }
    
    public init(steps: [Step], cursorOffsetFromEnd: Int? = nil, canPlaceCursor: Bool = true) {
        self.steps = steps
        self.text = steps.map { if case .text(let t) = $0 { return t } else { return "" } }.joined()
        self.cursorOffsetFromEnd = cursorOffsetFromEnd
        self.canPlaceCursor = canPlaceCursor
    }
    
    public init(text: String) {
        self.init(steps: text.isEmpty ? [] : [.text(text)])
    }
}

public final class MacroEvaluator: Sendable {
    public static let shared = MacroEvaluator()
    
    public init() {}
    
    /// Macros can run shell commands and AppleScript, so real evaluation never happens on the main
    /// thread: the keyboard event tap lives there and typing would stall system-wide.
    /// Serial, so NSAppleScript is only ever used by one thread at a time.
    static let backgroundQueue = DispatchQueue(label: "app.expandi.evaluate", qos: .userInitiated)
    
    private static let maxDepth = 6
    
    // MARK: - Fill-in Extraction
    
    /// Fill-in fields written directly in `content`, including those inside optional sections and scripts.
    public func extractFillInFields(from content: String) -> [FillInField] {
        var fields: [FillInField] = []
        collectFields(in: content, snippets: [], groups: [], depth: 0, into: &fields)
        return fields
    }
    
    /// Every fill-in field needed to expand `snippet`, including those of the snippets it embeds.
    public func fillInFields(for snippet: Snippet, allSnippets: [Snippet], groups: [SnippetGroup]) -> [FillInField] {
        var fields: [FillInField] = []
        collectFields(in: snippet.content, snippets: allSnippets, groups: groups, depth: 0, into: &fields)
        return fields
    }
    
    private func collectFields(
        in content: String, snippets: [Snippet], groups: [SnippetGroup], depth: Int, into fields: inout [FillInField]
    ) {
        guard depth < Self.maxDepth else { return }
        func add(_ field: FillInField) {
            if !fields.contains(where: { $0.id == field.id }) { fields.append(field) }
        }
        for case .macro(let call) in MacroParser.parse(content) {
            guard let args = call.arguments else { continue }
            switch call.name {
            case "fill":
                let (label, def) = MacroParser.labelAndDefault(args)
                add(FillInField(id: "fill_\(label)", label: label, type: .singleLine, defaultValue: def))
            case "multiline":
                let (label, def) = MacroParser.labelAndDefault(args)
                add(FillInField(id: "multi_\(label)", label: label, type: .multiLine, defaultValue: def))
            case "datepicker":
                let (label, format) = MacroParser.datePicker(args)
                let today = Self.cachedFormatter(format: format).string(from: Date())
                add(FillInField(id: "date_\(label)", label: label, type: .datePicker, defaultValue: today, dateFormat: format))
            case "choice":
                let (label, options, def) = MacroParser.choice(args)
                add(FillInField(id: "choice_\(label)", label: label, type: .choice, defaultValue: def, options: options))
            case "opt":
                let (label, text) = MacroParser.optionalSection(args)
                add(FillInField(id: "opt_\(label)", label: label, type: .optionalSection, defaultValue: "true", optionalContent: text))
                collectFields(in: text, snippets: snippets, groups: groups, depth: depth + 1, into: &fields)
            case "shell", "applescript":
                collectFields(in: args, snippets: snippets, groups: groups, depth: depth + 1, into: &fields)
            case "snippet":
                if let nested = Self.findSnippet(args, in: snippets, groups: groups) {
                    collectFields(in: nested.content, snippets: snippets, groups: groups, depth: depth + 1, into: &fields)
                }
            default:
                break
            }
        }
    }
    
    /// Finds an embedded snippet by the abbreviation stored on it, or by its full trigger with the group prefix.
    static func findSnippet(_ reference: String, in snippets: [Snippet], groups: [SnippetGroup]) -> Snippet? {
        let wanted = reference.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return nil }
        if let exact = snippets.first(where: { !$0.isDeleted && $0.abbreviation == wanted }) { return exact }
        return snippets.first { !$0.isDeleted && $0.trigger(in: groups) == wanted }
    }
    
    /// Whether expanding `snippet` runs AppleScript, directly or through a snippet it embeds.
    public func runsAppleScript(_ snippet: Snippet, allSnippets: [Snippet], groups: [SnippetGroup], depth: Int = 0) -> Bool {
        guard depth < Self.maxDepth, snippet.type != .shellScript else { return false }
        if snippet.type == .appleScript { return true }
        func check(_ content: String) -> Bool {
            MacroParser.parse(content).contains { piece in
                guard case .macro(let call) = piece, let args = call.arguments else { return false }
                switch call.name {
                case "applescript": return true
                case "opt": return check(MacroParser.optionalSection(args).content)
                case "snippet":
                    guard let nested = Self.findSnippet(args, in: allSnippets, groups: groups) else { return false }
                    return runsAppleScript(nested, allSnippets: allSnippets, groups: groups, depth: depth + 1)
                default: return false
                }
            }
        }
        return check(snippet.content)
    }
    
    // MARK: - Evaluation
    
    private struct Context {
        let fillInValues: [String: String]
        let snippets: [Snippet]
        let groups: [SnippetGroup]
        let allowScripts: Bool
        let now = Date()
    }
    
    /// Evaluated output. Text here is final: it is never scanned for macros again, so clipboard contents,
    /// fill-in values and script output can't smuggle in macros of their own.
    private enum Output {
        case text(String)
        case key(String)
        case cursor(depth: Int)
    }
    
    public func evaluate(
        snippet: Snippet,
        fillInValues: [String: String] = [:],
        allSnippets: [Snippet] = [],
        groups: [SnippetGroup] = [],
        typedTrigger: String? = nil,
        allowScripts: Bool = true
    ) -> MacroEvaluationResult {
        let context = Context(fillInValues: fillInValues, snippets: allSnippets, groups: groups, allowScripts: allowScripts)
        var output = render(snippet, context: context, depth: 0)
        if let typedTrigger, snippet.caseSensitivity == .adaptCase, !snippet.type.isScript {
            output = adaptCase(output, typed: typedTrigger, stored: snippet.trigger(in: groups), abbreviation: snippet.abbreviation)
        }
        return assemble(output)
    }
    
    private func render(_ snippet: Snippet, context: Context, depth: Int) -> [Output] {
        guard depth < Self.maxDepth else { return [.text("[Recursion Limit]")] }
        switch snippet.type {
        case .shellScript: return [.text(runScript(snippet.content, isShell: true, context: context))]
        case .appleScript: return [.text(runScript(snippet.content, isShell: false, context: context))]
        case .plainText, .formatted: return render(snippet.content, context: context, depth: depth)
        }
    }
    
    private func render(_ content: String, context: Context, depth: Int) -> [Output] {
        MacroParser.parse(content).flatMap { piece -> [Output] in
            switch piece {
            case .literal(let text):
                return [.text(Self.replaceStrftimeTokens(in: text, date: context.now))]
            case .macro(let call):
                let args = call.arguments ?? ""
                switch call.name {
                case "cursor":
                    return [.cursor(depth: depth)]
                case "show_at_top":
                    return [] // Fields are always at the top of the form; accepted so imported snippets work.
                case "key":
                    return [.key(args.lowercased().trimmingCharacters(in: .whitespaces))]
                case "shell":
                    return [.text(runScript(args, isShell: true, context: context))]
                case "applescript":
                    return [.text(runScript(args, isShell: false, context: context))]
                case "snippet":
                    guard let nested = Self.findSnippet(args, in: context.snippets, groups: context.groups) else {
                        return [.text("[Snippet '\(args.trimmingCharacters(in: .whitespaces))' not found]")]
                    }
                    return render(nested, context: context, depth: depth + 1)
                case "opt":
                    let (_, text) = MacroParser.optionalSection(args)
                    return isIncluded(args, context) ? render(text, context: context, depth: depth) : []
                default:
                    return [.text(value(of: call, context: context) ?? call.raw)]
                }
            }
        }
    }
    
    private func isIncluded(_ optArguments: String, _ context: Context) -> Bool {
        let label = MacroParser.optionalSection(optArguments).label
        return (context.fillInValues["opt_\(label)"] ?? "true").lowercased() == "true"
    }
    
    /// The text of a macro that stands for a single value, or nil if it isn't one (or is malformed).
    private func value(of call: MacroCall, context: Context) -> String? {
        let args = call.arguments ?? ""
        switch call.name {
        case "clipboard":
            return TextInjector.shared.userClipboardText() ?? ""
        case "fill":
            let (label, def) = MacroParser.labelAndDefault(args)
            return context.fillInValues["fill_\(label)"] ?? (def.isEmpty ? label : def)
        case "multiline":
            let (label, def) = MacroParser.labelAndDefault(args)
            return context.fillInValues["multi_\(label)"] ?? def
        case "datepicker":
            let (label, format) = MacroParser.datePicker(args)
            return context.fillInValues["date_\(label)"] ?? Self.cachedFormatter(format: format).string(from: context.now)
        case "choice":
            let (label, _, def) = MacroParser.choice(args)
            return context.fillInValues["choice_\(label)"] ?? def
        case "date", "time", "datetime", "timestamp":
            return dateValue(name: call.name, arguments: call.arguments, now: context.now)
        default:
            return nil
        }
    }
    
    private func assemble(_ output: [Output]) -> MacroEvaluationResult {
        // The snippet's own {{cursor}} wins over one inside an embedded snippet.
        let depths = output.compactMap { if case .cursor(let d) = $0 { return d } else { return nil } }
        let cursorIndex = depths.min().flatMap { best in
            output.firstIndex { if case .cursor(let d) = $0 { return d == best } else { return false } }
        }
        
        var steps: [MacroEvaluationResult.Step] = []
        for item in output {
            switch item {
            case .text(let t) where !t.isEmpty:
                if case .text(let previous)? = steps.last {
                    steps[steps.count - 1] = .text(previous + t)
                } else {
                    steps.append(.text(t))
                }
            case .key(let name):
                steps.append(.key(name))
            default:
                break
            }
        }
        guard let cursorIndex else { return MacroEvaluationResult(steps: steps) }
        
        var after = ""
        var keysFollow = false
        for item in output[(cursorIndex + 1)...] {
            if case .text(let t) = item { after += t }
            if case .key = item { keysFollow = true }
        }
        return MacroEvaluationResult(steps: steps, cursorOffsetFromEnd: after.count, canPlaceCursor: !keysFollow)
    }
    
    // MARK: - Scripts
    
    private func runScript(_ source: String, isShell: Bool, context: Context) -> String {
        guard context.allowScripts else {
            return Self.scriptPlaceholder(kind: isShell ? "shell" : "AppleScript", code: source)
        }
        var environment: [String: String] = [:]
        let code = scriptSource(source, isShell: isShell, context: context, environment: &environment)
        return isShell ? executeShellCommand(code, environment: environment) : executeAppleScript(code)
    }
    
    /// Puts fill-in, date and clipboard values into a script without letting them become code: shell
    /// scripts read them from environment variables, AppleScripts get them as escaped strings.
    func scriptSource(_ source: String, isShell: Bool, fillInValues: [String: String], environment: inout [String: String]) -> String {
        scriptSource(source, isShell: isShell,
                     context: Context(fillInValues: fillInValues, snippets: [], groups: [], allowScripts: true),
                     environment: &environment)
    }
    
    private func scriptSource(_ source: String, isShell: Bool, context: Context, environment: inout [String: String]) -> String {
        var code = ""
        for piece in MacroParser.parse(source) {
            switch piece {
            case .literal(let text):
                code += text
            case .macro(let call) where call.name == "opt":
                guard let args = call.arguments, isIncluded(args, context) else { continue }
                code += scriptSource(MacroParser.optionalSection(args).content, isShell: isShell, context: context, environment: &environment)
            case .macro(let call):
                guard let value = value(of: call, context: context) else { code += call.raw; continue }
                let quote = Self.openQuote(in: code, isShell: isShell)
                if isShell {
                    let name = "EXPANDI_VALUE_\(environment.count + 1)"
                    environment[name] = value
                    switch quote {
                    case "\"": code += "${\(name)}"
                    case "'": code += "'\"${\(name)}\"'"
                    default: code += "\"${\(name)}\""
                    }
                } else {
                    let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                    code += quote == "\"" ? escaped : "\"\(escaped)\""
                }
            }
        }
        return code
    }
    
    /// The quote character still open at the end of `code`, if any.
    private static func openQuote(in code: String, isShell: Bool) -> Character? {
        var open: Character?
        var escaped = false
        for c in code {
            if escaped { escaped = false; continue }
            if c == "\\", open != "'" { escaped = true; continue }
            if let current = open {
                if c == current { open = nil }
            } else if c == "\"" || (c == "'" && isShell) {
                open = c
            }
        }
        return open
    }
    
    // MARK: - Caches
    
    // NSRegularExpression and DateFormatter are expensive to create and safe to share for matching/formatting.
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var regexCache: [String: NSRegularExpression] = [:]
    nonisolated(unsafe) private static var formatterCache: [String: DateFormatter] = [:]
    
    static func cachedRegex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)"
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let hit = regexCache[key] { return hit }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        regexCache[key] = regex
        return regex
    }
    
    static func cachedFormatter(format: String) -> DateFormatter {
        cachedFormatter(key: "f|" + format) { $0.dateFormat = format }
    }
    
    static func cachedFormatter(dateStyle: DateFormatter.Style, timeStyle: DateFormatter.Style) -> DateFormatter {
        cachedFormatter(key: "s|\(dateStyle.rawValue)|\(timeStyle.rawValue)") {
            $0.dateStyle = dateStyle
            $0.timeStyle = timeStyle
        }
    }
    
    private static func cachedFormatter(key: String, configure: (DateFormatter) -> Void) -> DateFormatter {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let hit = formatterCache[key] { return hit }
        let formatter = DateFormatter()
        // Follow locale and time zone changes without a restart
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        configure(formatter)
        if formatterCache.count > 200 { formatterCache.removeAll() }
        formatterCache[key] = formatter
        return formatter
    }
    
    /// Shown in previews instead of running code. Scripts only run on a real expansion.
    public static func scriptPlaceholder(kind: String, code: String) -> String {
        let firstLine = code.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        let short = firstLine.count > 60 ? String(firstLine.prefix(60)) + "…" : firstLine
        return "[\(kind): \(short)]"
    }
    
    // MARK: - Date Macro Evaluation
    
    private func dateValue(name: String, arguments: String?, now: Date) -> String? {
        switch name {
        case "timestamp":
            return String(Int(now.timeIntervalSince1970))
        case "datetime":
            return Self.cachedFormatter(dateStyle: .medium, timeStyle: .short).string(from: now)
        default:
            break
        }
        
        let isTime = name == "time"
        guard let arguments else {
            return Self.cachedFormatter(format: isTime ? "h:mm a" : "yyyy-MM-dd").string(from: now)
        }
        if isTime, arguments == "unix" { return String(Int(now.timeIntervalSince1970)) }
        
        // {{date+7d}}, {{date-3d}}, {{date+1m}}, {{date+1y}}, {{date+2w}}, {{date+1bd}}
        if !isTime, arguments.hasPrefix("+") || arguments.hasPrefix("-") {
            guard arguments.range(of: #"^[+-]\d+[A-Za-z]+$"#, options: .regularExpression) != nil else { return nil }
            let target = applyDateOffset(arguments, to: now, calendar: .current)
            return Self.cachedFormatter(dateStyle: .medium, timeStyle: .none).string(from: target)
        }
        
        let (offset, rawFormat) = MacroParser.dateParameters(arguments)
        let target = offset.map { applyDateOffset($0, to: now, calendar: .current) } ?? now
        let format = rawFormat.map { isTime ? $0 : Self.normalizeDateFormat($0) } ?? (isTime ? "h:mm a" : "yyyy-MM-dd")
        return Self.cachedFormatter(format: format).string(from: target)
    }
    
    // MARK: - strftime Dates
    
    // Snippets from other expanders write dates as "%B %d, %Y". The same tokens mean something else in
    // code (printf("%d items")) and URLs ("%e2"), so only text that reads like a date is converted.
    
    private static let strftimeMap: [Character: String] = [
        "B": "MMMM", "b": "MMM", "A": "EEEE", "a": "EEE", "Y": "yyyy", "y": "yy", "m": "MM",
        "d": "dd", "e": "d", "H": "HH", "I": "hh", "M": "mm", "S": "ss", "p": "a"
    ]
    
    /// Tokens printf doesn't use: one of these is enough to call it a date.
    private static let dateOnlyTokens = Set<Character>("BAYymHIM")
    
    /// A token not glued to other letters or digits, except "T"/"Z" (ISO 8601), "h", and "st/nd/rd/th".
    private static let strftimePattern = #"(?<!%)%([YymHIMSpBbAade])(?=$|[^A-Za-z0-9]|[TZ](?![a-z])|h(?![A-Za-z])|(?:st|nd|rd|th)(?![A-Za-z]))"#
    
    static func replaceStrftimeTokens(in text: String, date: Date) -> String {
        replaceStrftimeTokens(in: text) { cachedFormatter(format: $0).string(from: date) }
    }
    
    /// Replaces every token, given its date format. With `always`, lone tokens such as "%d" count too.
    static func replaceStrftimeTokens(in text: String, always: Bool = false, with replacement: (String) -> String) -> String {
        guard text.contains("%"), let regex = cachedRegex(strftimePattern) else { return text }
        let ns = text as NSString
        let tokens = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (range: $0.range, letter: Character(ns.substring(with: $0.range(at: 1))))
        }
        
        // Group tokens separated only by date punctuation into runs, then judge each run as a whole.
        var runs: [[(range: NSRange, letter: Character)]] = []
        for token in tokens {
            if let previous = runs.last?.last {
                let gapStart = NSMaxRange(previous.range)
                let gap = ns.substring(with: NSRange(location: gapStart, length: token.range.location - gapStart))
                if gap.range(of: #"^(?:[\s,./:()\[\]|-]|T|h|st|nd|rd|th|of|at){0,6}$"#, options: .regularExpression) != nil {
                    runs[runs.count - 1].append(token)
                    continue
                }
            }
            runs.append([token])
        }
        
        var out = ""
        var last = 0
        for run in runs {
            let letters = Set(run.map(\.letter))
            let isDate = always || !letters.isDisjoint(with: dateOnlyTokens)
                || (!letters.isDisjoint(with: ["d", "e"]) && !letters.isDisjoint(with: ["a", "b"]))
            guard isDate else { continue }
            for token in run {
                guard let format = strftimeMap[token.letter] else { continue }
                out += ns.substring(with: NSRange(location: last, length: token.range.location - last))
                out += replacement(format)
                last = NSMaxRange(token.range)
            }
        }
        return out + ns.substring(from: last)
    }
    
    public static func normalizeDateFormat(_ format: String) -> String {
        var norm = format
        norm = norm.replacingOccurrences(of: "YYYY", with: "yyyy")
        norm = norm.replacingOccurrences(of: "DD", with: "dd")
        return norm
    }
    
    private func applyDateOffset(_ offsetStr: String, to baseDate: Date, calendar: Calendar) -> Date {
        let trimmed = offsetStr.trimmingCharacters(in: .whitespaces).lowercased()
        guard trimmed.count >= 2 else { return baseDate }
        
        let sign = trimmed.starts(with: "-") ? -1 : 1
        let cleaned = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
        
        // Business days: e.g. "1bd", "5bd"
        if cleaned.hasSuffix("bd") {
            let amountStr = cleaned.dropLast(2)
            if let amount = Int(amountStr) {
                var current = baseDate
                var daysRemaining = abs(amount)
                let step = sign
                while daysRemaining > 0 {
                    current = calendar.date(byAdding: .day, value: step, to: current) ?? current
                    let weekday = calendar.component(.weekday, from: current) // 1 = Sun, 7 = Sat
                    if weekday != 1 && weekday != 7 {
                        daysRemaining -= 1
                    }
                }
                return current
            }
        }
        
        // Minutes
        if cleaned.hasSuffix("min") {
            if let amount = Int(cleaned.dropLast(3)) {
                return calendar.date(byAdding: .minute, value: sign * amount, to: baseDate) ?? baseDate
            }
        }
        
        guard let unitChar = cleaned.last, let amount = Int(cleaned.dropLast()) else { return baseDate }
        let value = sign * amount
        switch unitChar {
        case "d":
            return calendar.date(byAdding: .day, value: value, to: baseDate) ?? baseDate
        case "w":
            return calendar.date(byAdding: .day, value: value * 7, to: baseDate) ?? baseDate
        case "m":
            return calendar.date(byAdding: .month, value: value, to: baseDate) ?? baseDate
        case "y":
            return calendar.date(byAdding: .year, value: value, to: baseDate) ?? baseDate
        case "h":
            return calendar.date(byAdding: .hour, value: value, to: baseDate) ?? baseDate
        default:
            return baseDate
        }
    }
    
    // MARK: - Case Adaptation
    
    private func adaptCase(_ output: [Output], typed: String, stored: String, abbreviation: String) -> [Output] {
        // Typed exactly as stored ("NYC" for a snippet called "NYC"): nothing to adapt.
        guard typed != stored, typed != abbreviation else { return output }
        let letters = typed.filter(\.isLetter)
        guard let first = letters.first, first.isUppercase else { return output }
        
        if letters.count > 1, letters.allSatisfy(\.isUppercase) {
            return output.map { if case .text(let t) = $0 { return .text(t.uppercased()) } else { return $0 } }
        }
        var result = output
        for i in result.indices {
            if case .text(let t) = result[i], let initial = t.first {
                result[i] = .text(initial.uppercased() + t.dropFirst())
                break
            }
        }
        return result
    }
    
    // MARK: - Script Execution
    
    /// Seconds a shell macro may run before it is stopped.
    public static let shellTimeout: TimeInterval = 5
    
    func executeShellCommand(
        _ command: String,
        environment: [String: String] = [:],
        timeout: TimeInterval = MacroEvaluator.shellTimeout
    ) -> String {
        let process = Process()
        let pipe = Pipe()
        
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        process.arguments = ["-c", command]
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        }
        
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        
        do {
            try process.run()
        } catch {
            return "[Shell Execution Error: \(error.localizedDescription)]"
        }
        
        // Drain output while the command runs; waiting first would deadlock once the pipe buffer (~64 KB) fills.
        let collected = OutputCollector()
        let reader = DispatchQueue(label: "app.expandi.shell-reader")
        let readDone = DispatchSemaphore(value: 0)
        reader.async {
            collected.data = pipe.fileHandleForReading.readDataToEndOfFile()
            readDone.signal()
        }
        
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
            // Children may still hold the pipe open; don't wait on them.
            _ = readDone.wait(timeout: .now() + 0.5)
            return "[Shell command timed out after \(Int(timeout))s]"
        }
        _ = readDone.wait(timeout: .now() + 1)
        let output = String(data: collected.data, encoding: .utf8) ?? ""
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    private final class OutputCollector: @unchecked Sendable {
        var data = Data()
    }
    
    private func executeAppleScript(_ script: String) -> String {
        var errorDict: NSDictionary?
        let appleScript = NSAppleScript(source: script)
        let resultDescriptor = appleScript?.executeAndReturnError(&errorDict)
        
        if let error = errorDict {
            let message = error[NSAppleScript.errorMessage] as? String ?? "AppleScript Error"
            return "[\(message)]"
        }
        
        return resultDescriptor?.stringValue ?? ""
    }
}
