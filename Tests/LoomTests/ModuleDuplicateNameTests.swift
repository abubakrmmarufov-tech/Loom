import LoomCore
import XCTest
@testable import LoomCompiler

final class ModuleDuplicateNameTests: XCTestCase {
    private func compileError(_ source: String, module: String = "component Label(text) { Text(text) }") -> CompileError? {
        do {
            _ = try LoomCompiler.compile(source, modules: { path, _ in LoomModuleSource(id: path, text: module) })
            return nil
        } catch let error as CompileError {
            return error
        } catch {
            return CompileError(message: "\(error)", line: 0, column: 0)
        }
    }

    func testAStateDeclaredTwiceIsReportedAtTheSecondWithImportsToo() {
        for header in ["import \"./shared.loom\"", "import time"] {
            let error = compileError("""
            \(header)
            state query = ""
            state query = "a"
            Text(query)
            """)
            XCTAssertEqual(error?.description, "3:7: duplicate state query", header)
        }
    }

    func testAnImportDoesNotForbidAStateAndAFunctionWithOneName() {
        let document = """
        state total = 2
        func total(items) = count(items)
        Text("\\(total) \\(total([1]))")
        """
        XCTAssertNil(compileError(document))
        XCTAssertNil(compileError("import \"./shared.loom\"\n" + document))
    }

    func testADuplicateInAModuleIsReportedInItsFile() {
        let error = compileError("import \"./shared.loom\"\nLabel(\"a\")", module: """
        component Label(text) { Text(text) }
        let inset = 4
        let inset = 8
        """)
        XCTAssertEqual(error?.description, "3:5: duplicate declaration inset")
        XCTAssertEqual(error?.file, "./shared.loom")
    }
}
