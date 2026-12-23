import XCTest
@testable import LoomCompiler

final class BraceErrorTests: XCTestCase {
    private func diagnostic(_ source: String) -> String {
        do {
            _ = try LoomCompiler.compile(source)
            return "compiled"
        } catch {
            return "\(error)"
        }
    }

    func testAMissingBraceIsReportedAtTheBlockItBelongsTo() {
        XCTAssertEqual(diagnostic("""
        component Row(title) {
            VStack {
                Text(title)
            }

        component Card(title) {
            Text(title)
        }

        VStack { Row(title: "a"); Card(title: "b") }
        """), "1:22: expected '}': this { is never closed")
        XCTAssertEqual(diagnostic("""
        VStack {
            HStack {
                Text("a")
            Text("b")
        }
        """), "2:12: expected '}': this { is never closed")
        XCTAssertEqual(diagnostic("""
        state n = 0
        func add() {
            if n < 3 {
                n += 1
        }
        on reset() { n = 0 }
        Button("Add") { add() }
        """), "3:14: expected '}': this { is never closed")
        XCTAssertEqual(diagnostic("""
        state n = 0
        VStack {
            Button("Add") {
                n += 1
            Text("\\(n)")
        }
        """), "3:19: expected '}': this { is never closed")
    }

    func testUnreadableTextIsNotTakenForAMissingBrace() {
        XCTAssertEqual(diagnostic("Text(\"one\ntwo\")\nVStack {\n    Text(\"a\")\n    '\n}"), "5:5: unexpected character '''")
        XCTAssertEqual(diagnostic("VStack {\n    Text(\"One\") /* the title\n    Text(\"Two\")\n}"), "2:17: unterminated comment")
    }

    func testASurplusBraceIsReportedWhereItIs() {
        XCTAssertEqual(diagnostic("""
        component Row(title) {
            VStack {
                Text(title)
            }
            }
        }
        Row(title: "a")
        """), "5:5: unexpected '}': every { is already closed")
        XCTAssertEqual(diagnostic("Text(\"a\")\n}"), "2:1: unexpected '}': every { is already closed")
    }

    func testADeclarationInsideABlockIsNamed() {
        let place = "belongs at the top level of the document, outside views, components and actions"
        XCTAssertEqual(diagnostic("""
        component Counter() {
            state count = 0
            Text("\\(count)")
        }
        Counter()
        """), "2:5: state \(place)")
        XCTAssertEqual(diagnostic("VStack { func half(n) = n / 2; Text(\"a\") }"), "1:10: func \(place)")
        XCTAssertEqual(diagnostic("on start() {\n    on stop() { }\n}\nText(\"a\")"), "2:5: on \(place)")
    }

    func testViewsNamedLikeDeclarationsKeepWorking() {
        XCTAssertEqual(diagnostic("component state(title) { Text(title) }\nVStack { state(title: \"a\"); Text(\"b\") }"), "compiled")
        XCTAssertEqual(diagnostic("state on = true\nVStack { if on { Text(\"a\") }; Button(\"b\") { on = false } }"), "compiled")
    }
}
