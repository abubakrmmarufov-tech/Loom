import LoomCore
import XCTest
@testable import LoomCompiler

final class ComponentSlotErrorTests: XCTestCase {
    private let card = """
    component Card(title) {
        VStack {
            Text(title)
            slot row(title)
            slot footer { Text("End") }
        }
    }

    """

    private func compileError(_ source: String, modules: LoomModuleResolver? = nil) -> CompileError? {
        do {
            _ = try LoomCompiler.compile(source, modules: modules)
            return nil
        } catch {
            return error as? CompileError
        }
    }

    func testAMissingSlotIsReportedAtTheCall() {
        let error = compileError(card + """
        VStack {
            Card(title: "One") { slot row(name) { Text(name) } }
            Card(title: "Two") { slot footer { Text("Done") } }
        }
        """)
        XCTAssertEqual(error?.description, "10:5: missing slot row for Card")
    }

    func testASlotWithTheWrongParametersIsReportedAtTheSlot() {
        let error = compileError(card + """
        Card(title: "One") {
            slot footer { Text("Done") }
            slot row { Text("One") }
        }
        """)
        XCTAssertEqual(error?.description, "10:5: slot row takes 1 parameters")
    }

    func testAnUnknownSlotIsReportedAtTheSlot() {
        let error = compileError(card + """
        Card(title: "One") {
            slot row(name) { Text(name) }
            slot foter { Text("Done") }
        }
        """)
        XCTAssertEqual(error?.description, "10:5: unknown slot foter for Card")
    }

    func testAMissingSlotOfAnImportedComponentIsNotReportedInTheModule() {
        let error = compileError("""
        import ui from "./card.loom"
        VStack {
            ui.Card(title: "One")
        }
        """, modules: { path, _ in LoomModuleSource(id: path, text: self.card) })
        XCTAssertEqual(error?.description, "3:5: missing slot row for Card")
        XCTAssertNil(error?.file)
    }
}
