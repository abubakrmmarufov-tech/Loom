import LoomCompiler
import LoomCore
@testable import LoomTools
import XCTest

final class LibraryBrowserPortableTests: XCTestCase {
    func testSearchReusesNormalizedRowsAndRetainsSelection() throws {
        var browser = LibraryBrowserState()
        browser.source = "state probeLeft = 1\nstate probeRight = 2\nText(probeLeft)"
        browser.query = "probe"
        let initial = browser.reload(searchChanged: false, sourcePending: false, previousEntry: nil)
        XCTAssertTrue(initial.rowsChanged)
        XCTAssertEqual(browser.visibleEntryNames, ["probeLeft", "probeRight"])
        let pinned = try XCTUnwrap(browser.selection(at: XCTUnwrap(browser.findRow(named: "probeRight")))?.entry)
        browser.query = "PROBE "
        let normalized = browser.reload(searchChanged: true, sourcePending: false, previousEntry: pinned)
        XCTAssertFalse(normalized.rowsChanged)
        XCTAssertEqual(browser.selection(at: try XCTUnwrap(normalized.selectedRow))?.entry, pinned)
        browser.query = "probeL"
        let left = browser.reload(searchChanged: true, sourcePending: false, previousEntry: pinned)
        XCTAssertTrue(left.rowsChanged)
        XCTAssertEqual(browser.visibleEntryNames, ["probeLeft"])
        let leftEntry = try XCTUnwrap(browser.selection(at: XCTUnwrap(left.selectedRow))?.entry)
        browser.query = "probeR"
        let right = browser.reload(searchChanged: true, sourcePending: false, previousEntry: leftEntry)
        XCTAssertTrue(right.rowsChanged)
        XCTAssertEqual(left.total, right.total)
        XCTAssertEqual(browser.visibleEntryNames, ["probeRight"])
        let rightRow = try XCTUnwrap(right.selectedRow)
        XCTAssertNil(browser.insertion(requested: leftEntry, selectedRow: rightRow))
        XCTAssertEqual(browser.insertion(requested: pinned, selectedRow: rightRow)?.entry.qualifiedName, "probeRight")
    }

    func testInsertedModifiersHaveOneDot() throws {
        var browser = LibraryBrowserState()
        browser.filter = .modifiers
        _ = browser.reload(searchChanged: false, sourcePending: false, previousEntry: nil)
        let entries = browser.rows.indices.compactMap { browser.selection(at: $0)?.entry }
        XCTAssertFalse(entries.isEmpty)
        for entry in entries {
            for source in ["Text(\"🍓\")", "Text(\"🍓\")."] {
                let snippet = LibraryBrowserState.snippet(for: entry, in: source, at: source.utf16.count)
                XCTAssertTrue((source + snippet).hasPrefix("Text(\"🍓\").\(entry.name)"), snippet)
            }
        }
        let text = try XCTUnwrap(LoomDocCatalog.viewEntries.first { $0.name == "Text" })
        XCTAssertEqual(LibraryBrowserState.snippet(for: text, in: "", at: 0), text.insertTemplate)
    }

    func testPendingSourceRefreshRetainsValidEntryAndRejectsStaleInsertion() throws {
        var browser = LibraryBrowserState()
        browser.source = "state pinned = 1\nstate previous = 2\nText(pinned)"
        browser.query = ""
        _ = browser.reload(searchChanged: false, sourcePending: false, previousEntry: nil)
        let pinned = try XCTUnwrap(browser.selection(at: XCTUnwrap(browser.findRow(named: "pinned")))?.entry)
        let previous = try XCTUnwrap(browser.selection(at: XCTUnwrap(browser.findRow(named: "previous")))?.entry)
        browser.source = "state pinned = 1\nstate temporary = 2\nText(pinned)"
        browser.source = "state pinned = 1\nstate latest = 2\nText(pinned)"
        XCTAssertTrue(browser.visibleEntryNames.contains("previous"))
        let refreshed = browser.reload(searchChanged: true, sourcePending: true, previousEntry: pinned)
        XCTAssertTrue(refreshed.rowsChanged)
        XCTAssertTrue(browser.visibleEntryNames.contains("latest"))
        XCTAssertFalse(browser.visibleEntryNames.contains("temporary"))
        XCTAssertFalse(browser.visibleEntryNames.contains("previous"))
        XCTAssertEqual(browser.selection(at: try XCTUnwrap(refreshed.selectedRow))?.entry.qualifiedName, "pinned")
        let latest = try XCTUnwrap(browser.findRow(named: "latest"))
        XCTAssertNil(browser.insertion(requested: previous, selectedRow: latest))
        XCTAssertNil(browser.selection(at: -1))
        XCTAssertNil(browser.selection(at: browser.rows.count))
    }

    func testImportedAndUnimportedLibraryRowsPreserveIdentityAndImportDecision() throws {
        let library = LoomLibrary(name: "sample", summary: "Sample library", functions: [
            LoomFunction("group.publicCall", ["label"], returnType: "string", summary: "Public entry")
        ])
        var browser = LibraryBrowserState()
        browser.data = LoomCompletionData(libraries: [library], trust: .app)
        browser.source = "Text(\"Example\")"
        browser.filter = .libraries
        let unimported = browser.reload(searchChanged: false, sourcePending: false, previousEntry: nil)
        XCTAssertEqual(browser.rows.count, 2)
        if case let .header(title, count, imported, libraryName) = browser.rows[0] {
            XCTAssertEqual(title, "sample · group")
            XCTAssertEqual(count, 1)
            XCTAssertFalse(imported)
            XCTAssertEqual(libraryName, "sample")
        } else { XCTFail("expected section header") }
        XCTAssertNil(browser.selection(at: 0))
        let row = try XCTUnwrap(unimported.selectedRow)
        let requested = try XCTUnwrap(browser.selection(at: row)?.entry)
        XCTAssertEqual(requested.qualifiedName, "sample.group.publicCall")
        XCTAssertEqual(browser.insertion(requested: requested, selectedRow: row)?.missingImport, "sample")
        XCTAssertEqual(browser.findRow(named: requested.name, kind: requested.kind), row)
        browser.source = "import sample\nText(\"Example\")"
        let imported = browser.reload(searchChanged: false, sourcePending: true, previousEntry: requested)
        let importedRow = try XCTUnwrap(imported.selectedRow)
        XCTAssertEqual(browser.insertion(requested: requested, selectedRow: importedRow)?.entry.qualifiedName, requested.qualifiedName)
        XCTAssertNil(browser.insertion(requested: requested, selectedRow: importedRow)?.missingImport)
    }

    func testModuleResolverDisablesReuseAndReadsUpdatedEntries() {
        var module = "func initial() = 0"
        var reads = 0
        var browser = LibraryBrowserState()
        browser.source = "import sample from \"./sample.loom\"\nText(\"example\")"
        browser.data.moduleResolver = { path, _ in
            reads += 1
            return LoomModuleSource(id: path, text: module)
        }
        browser.query = "initial"
        _ = browser.reload(searchChanged: false, sourcePending: false, previousEntry: nil)
        XCTAssertTrue(browser.visibleEntryNames.contains("sample.initial"))
        let readsBefore = reads
        let same = browser.reload(searchChanged: true, sourcePending: false, previousEntry: nil)
        XCTAssertTrue(same.rowsChanged)
        XCTAssertGreaterThan(reads, readsBefore)
        module = "func changed() = 0"
        browser.query = "changed"
        let refreshed = browser.reload(searchChanged: true, sourcePending: false, previousEntry: nil)
        XCTAssertTrue(refreshed.rowsChanged)
        XCTAssertTrue(browser.visibleEntryNames.contains("sample.changed"))
        XCTAssertFalse(browser.visibleEntryNames.contains("sample.initial"))
    }
}
