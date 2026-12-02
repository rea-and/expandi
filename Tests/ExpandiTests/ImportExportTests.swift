import XCTest
@testable import Expandi

final class ImportExportTests: XCTestCase {
    func testJSONRoundTrip() throws {
        let group = SnippetGroup(name: "Test Group", prefix: ";")
        let snippet = Snippet(title: "Test Snippet", abbreviation: ";test", content: "Hello JSON", groupId: group.id)
        let data = try Exporter.shared.exportJSON(groups: [group], snippets: [snippet])
        XCTAssertFalse(data.isEmpty)

        var groups: [SnippetGroup] = []
        var snippets: [Snippet] = []
        let result = try Importer.shared.importJSON(data: data, into: &groups, existingSnippets: &snippets, resolutionMode: .overwrite)
        XCTAssertEqual(result.snippetsImported, 1)
        XCTAssertEqual(snippets.first?.abbreviation, ";test")
    }

    func testCSVRoundTripWithQuotesAndNewlines() {
        let group = SnippetGroup(name: "CSV Group", prefix: ";")
        let snippet = Snippet(title: "Quote Test", abbreviation: ";quote",
                              content: "Line 1 with, comma\n\"Line 2 with quotes\"", groupId: group.id)
        let csv = Exporter.shared.exportCSV(groups: [group], snippets: [snippet])
        XCTAssertTrue(csv.contains("Line 1 with, comma"))

        var groups: [SnippetGroup] = []
        var snippets: [Snippet] = []
        let result = Importer.shared.importCSV(csvString: csv, into: &groups, existingSnippets: &snippets, resolutionMode: .overwrite)
        XCTAssertEqual(result.snippetsImported, 1)
        XCTAssertEqual(snippets.first?.content, snippet.content)
    }

    func testLegacyThreeColumnCSVImport() throws {
        let url = TestSupport.resourcesDirectory.appendingPathComponent("Basics.csv")
        let csv = try String(contentsOf: url, encoding: .utf8)

        var groups: [SnippetGroup] = []
        var snippets: [Snippet] = []
        let result = Importer.shared.importCSV(csvString: csv, defaultGroupName: "Basics",
                                               into: &groups, existingSnippets: &snippets, resolutionMode: .overwrite)
        XCTAssertGreaterThanOrEqual(result.snippetsImported, 10)
        XCTAssertEqual(groups.first?.name, "Basics")

        let bb = try XCTUnwrap(snippets.first { $0.abbreviation == ";bb" })
        XCTAssertEqual(bb.content, "🔵")
        XCTAssertEqual(bb.title, "Blue Dot")

        let dd = try XCTUnwrap(snippets.first { $0.abbreviation == ";dd" })
        XCTAssertTrue(dd.content.contains("{{date:"))

        let pm = try XCTUnwrap(snippets.first { $0.abbreviation == ";pm" })
        XCTAssertTrue(pm.content.contains("{{fill:Incident Name}}"), pm.content)
        let eval = MacroEvaluator.shared.evaluate(snippet: pm, fillInValues: ["fill_Incident Name": "API Gateway Timeout"])
        XCTAssertTrue(eval.text.contains("API Gateway Timeout"))
        XCTAssertFalse(eval.text.contains("%filltext"))
    }
}

final class ImportReviewTests: XCTestCase {
    func testExecutableChangesFindsNewAndOverwrittenCodeSnippets() {
        let g = UUID()
        let plain = Snippet(title: "P", abbreviation: ";p", content: "hi", groupId: g)
        var overwritten = plain
        overwritten.content = "{{shell:whoami}}"
        let added = Snippet(title: "S", abbreviation: ";s", content: "echo", groupId: g, type: .shellScript)
        let harmless = Snippet(title: "H", abbreviation: ";h", content: "x", groupId: g)

        let after = [overwritten, added, harmless]
        let risky = Importer.executableChanges(before: [plain], after: after)
        XCTAssertEqual(Set(risky.map(\.abbreviation)), [";p", ";s"])

        let reverted = Importer.revertingChanges(risky, in: after, original: [plain])
        XCTAssertEqual(reverted.map(\.abbreviation), [";p", ";h"])
        XCTAssertEqual(reverted.first?.content, "hi")
    }
}

final class CSVSafetyTests: XCTestCase {
    func testFormulaCellsAreGuardedAndRoundTrip() {
        let g = SnippetGroup(name: "G", prefix: ";")
        let formula = Snippet(title: "=HYPERLINK(\"x\")", abbreviation: ";f", content: "=1+1", groupId: g.id)
        let sig = Snippet(title: "Sig", abbreviation: ";sig", content: "-- \nAndrea", groupId: g.id,
                          delimiterMode: .afterDelimiter(keepDelimiter: false))
        let csv = Exporter.shared.exportCSV(groups: [g], snippets: [formula, sig])
        XCTAssertFalse(csv.contains(",=1+1"))
        XCTAssertTrue(csv.contains("'=1+1"))

        var groups: [SnippetGroup] = []
        var snippets: [Snippet] = []
        _ = Importer.shared.importCSV(csvString: csv, into: &groups, existingSnippets: &snippets, resolutionMode: .overwrite)
        XCTAssertEqual(snippets.first { $0.abbreviation == ";f" }?.content, "=1+1")
        XCTAssertEqual(snippets.first { $0.abbreviation == ";f" }?.title, "=HYPERLINK(\"x\")")
        let importedSig = snippets.first { $0.abbreviation == ";sig" }
        XCTAssertEqual(importedSig?.content, "-- \nAndrea")
        XCTAssertEqual(importedSig?.delimiterMode, .afterDelimiter(keepDelimiter: false))
    }
}
