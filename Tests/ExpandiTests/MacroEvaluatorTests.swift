import XCTest
@testable import Expandi

final class MacroEvaluatorTests: XCTestCase {
    let evaluator = MacroEvaluator.shared
    let group = UUID()

    private func snippet(_ content: String, abbr: String = ";t", case cs: CaseSensitivity = .adaptCase) -> Snippet {
        Snippet(title: "T", abbreviation: abbr, content: content, groupId: group, caseSensitivity: cs)
    }

    func testDateMacros() {
        let res = evaluator.evaluate(snippet: snippet("Date: {{date:yyyy-MM-dd}}"))
        XCTAssertEqual(res.text, "Date: \(TestSupport.formatted(Date(), "yyyy-MM-dd"))")

        let math = evaluator.evaluate(snippet: snippet("{{date:offset=+7d,format=yyyy-MM-dd}}"))
        let nextWeek = Calendar.current.date(byAdding: .day, value: 7, to: Date())!
        XCTAssertEqual(math.text, TestSupport.formatted(nextWeek, "yyyy-MM-dd"))
    }

    func testFillInExtractionAndEvaluation() {
        let content = "Hello {{fill:First Name:default=Andrea}}, notes: {{multiline:Details:default=No notes}}."
        let fields = evaluator.extractFillInFields(from: content)
        XCTAssertEqual(fields.count, 2)
        XCTAssertEqual(fields[0].label, "First Name")
        XCTAssertEqual(fields[0].defaultValue, "Andrea")
        XCTAssertEqual(fields[1].label, "Details")

        let s = snippet(content)
        XCTAssertEqual(evaluator.evaluate(snippet: s).text, "Hello Andrea, notes: No notes.")
        let custom = evaluator.evaluate(
            snippet: s,
            fillInValues: ["fill_First Name": "Sarah", "multi_Details": "Urgent review required"]
        )
        XCTAssertEqual(custom.text, "Hello Sarah, notes: Urgent review required.")
    }

    func testDatePickerFillIn() {
        let content = "Meeting scheduled for {{datepicker:Meeting Date:format=yyyy-MM-dd}}."
        let fields = evaluator.extractFillInFields(from: content)
        XCTAssertEqual(fields.count, 1)
        XCTAssertEqual(fields[0].type, .datePicker)
        let res = evaluator.evaluate(snippet: snippet(content), fillInValues: ["date_Meeting Date": "2026-12-25"])
        XCTAssertEqual(res.text, "Meeting scheduled for 2026-12-25.")
    }

    func testOptionalSections() {
        let content = "Hello!\n{{opt:Include signature:Best regards,\nAndrea}}"
        let fields = evaluator.extractFillInFields(from: content)
        XCTAssertEqual(fields.count, 1)
        XCTAssertEqual(fields[0].type, .optionalSection)
        let s = snippet(content)
        XCTAssertEqual(evaluator.evaluate(snippet: s, fillInValues: ["opt_Include signature": "true"]).text,
                       "Hello!\nBest regards,\nAndrea")
        XCTAssertEqual(evaluator.evaluate(snippet: s, fillInValues: ["opt_Include signature": "false"]).text,
                       "Hello!\n")
    }

    func testCursorPositioning() {
        let res = evaluator.evaluate(snippet: snippet("console.log(\"{{cursor}}\");"))
        XCTAssertEqual(res.text, "console.log(\"\");")
        XCTAssertEqual(res.cursorOffsetFromEnd, 3)
    }

    func testNestedSnippets() {
        let a = Snippet(title: "Sig", abbreviation: ";sig", content: "Best,\nAndrea", groupId: group)
        let b = Snippet(title: "Msg", abbreviation: ";msg", content: "Hi there!\n\n{{snippet:;sig}}", groupId: group)
        XCTAssertEqual(evaluator.evaluate(snippet: b, allSnippets: [a, b]).text, "Hi there!\n\nBest,\nAndrea")
    }

    func testCaseAdaptation() {
        let s = snippet("alpha beta", abbr: ";alpha")
        XCTAssertEqual(evaluator.evaluate(snippet: s, typedTrigger: ";alpha").text, "alpha beta")
        XCTAssertEqual(evaluator.evaluate(snippet: s, typedTrigger: ";Alpha").text, "Alpha beta")
        XCTAssertEqual(evaluator.evaluate(snippet: s, typedTrigger: ";ALPHA").text, "ALPHA BETA")
    }
}

final class ScriptSafetyTests: XCTestCase {
    func testPreviewDoesNotRunShellMacros() throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("expandi-preview-\(UUID().uuidString)")
        let s = Snippet(title: "T", abbreviation: ";t", content: "x {{shell:touch \(marker.path)}} y", groupId: UUID())
        let res = MacroEvaluator.shared.evaluate(snippet: s, allowScripts: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(res.text.hasPrefix("x [shell: touch"), res.text)

        _ = MacroEvaluator.shared.evaluate(snippet: s, allowScripts: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        try? FileManager.default.removeItem(at: marker)
    }

    func testPreviewDoesNotRunShellSnippetType() {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("expandi-preview-\(UUID().uuidString)")
        let s = Snippet(title: "T", abbreviation: ";t", content: "touch \(marker.path)", groupId: UUID(), type: .shellScript)
        _ = MacroEvaluator.shared.evaluate(snippet: s, allowScripts: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertTrue(s.containsExecutableCode)
    }
}

final class MacroInjectionTests: XCTestCase {
    let g = UUID()

    func testFillInValueIsNotReinterpretedAsMacro() {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("expandi-inj-\(UUID().uuidString)")
        let inner = Snippet(title: "In", abbreviation: ";in", content: "{{fill:Name}}", groupId: g)
        let outer = Snippet(title: "Out", abbreviation: ";out", content: "A {{snippet:;in}} B", groupId: g)
        let evil = "{{shell:touch \(marker.path)}}"
        let res = MacroEvaluator.shared.evaluate(snippet: outer, fillInValues: ["fill_Name": evil], allSnippets: [inner, outer])
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(res.text, "A \(evil) B")
    }

    func testValuesKeepLiteralMacroAndPercentText() {
        let s = Snippet(title: "T", abbreviation: ";t", content: "{{fill:V}} {{key:tab}}", groupId: g)
        let res = MacroEvaluator.shared.evaluate(snippet: s, fillInValues: ["fill_V": "{{key:return}} {{cursor}} 100%d {{date}}"])
        XCTAssertEqual(res.text, "{{key:return}} {{cursor}} 100%d {{date}} ")
        XCTAssertEqual(res.keyPresses, ["tab"])
        XCTAssertNil(res.cursorOffsetFromEnd)
    }

    func testCursorAtStartWithCaseAdaptation() {
        let s = Snippet(title: "T", abbreviation: ";hi", content: "{{cursor}}hello", groupId: g, caseSensitivity: .adaptCase)
        let res = MacroEvaluator.shared.evaluate(snippet: s, typedTrigger: ";Hi")
        XCTAssertEqual(res.text, "Hello")
        XCTAssertEqual(res.cursorOffsetFromEnd, 5)
    }
}

final class ShellExecutionTests: XCTestCase {
    func testLargeOutputDoesNotDeadlock() {
        let out = MacroEvaluator.shared.executeShellCommand("head -c 300000 /dev/zero | tr '\\0' 'a'")
        XCTAssertEqual(out.count, 300_000)
    }

    func testLongRunningCommandTimesOut() {
        let start = Date()
        let out = MacroEvaluator.shared.executeShellCommand("sleep 30", timeout: 1)
        XCTAssertTrue(out.contains("timed out"), out)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testCommandDoesNotWaitForStdin() {
        XCTAssertEqual(MacroEvaluator.shared.executeShellCommand("cat; echo done"), "done")
    }
}

final class StrftimeTests: XCTestCase {
    func testURLEscapesAreLeftAlone() {
        let url = "https://x.test/it%e2%80%99s?q=a%20b&c=%A0"
        let s = Snippet(title: "u", abbreviation: ";u", content: url, groupId: UUID())
        XCTAssertEqual(MacroEvaluator.shared.evaluate(snippet: s).text, url)
    }

    func testStrftimeTokensStillWork() {
        let date = Date()
        let out = MacroEvaluator.replaceStrftimeTokens(in: "%Y-%m-%d %B", date: date)
        XCTAssertEqual(out, TestSupport.formatted(date, "yyyy-MM-dd MMMM"))
        XCTAssertEqual(MacroEvaluator.replaceStrftimeTokens(in: "100%% done", date: date), "100%% done")
    }
}
