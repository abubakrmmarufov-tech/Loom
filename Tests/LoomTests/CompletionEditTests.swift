import XCTest
@testable import LoomCompiler

final class CompletionEditTests: XCTestCase {
    private func accept(_ label: String, in marked: String) throws -> String {
        let marker = (marked as NSString).range(of: "|")
        let source = (marked as NSString).replacingCharacters(in: marker, with: "")
        let data = LoomCompletionData()
        let completion = LoomCompletion.complete(source, cursor: marker.location, data: data)
        let item = try XCTUnwrap(completion.items.first { $0.label == label }, label)
        let (range, text) = data.completionEdit(for: item, in: source, prefix: completion.range)
        return (source as NSString).replacingCharacters(in: range, with: text)
    }

    func testAcceptingAHandlerKeepsTheBlockBehindIt() throws {
        for marked in ["Text(\"a\").on|Tap { emit(\"tap\") }", "Text(\"a\").onTap| { emit(\"tap\") }", "Text(\"a\").on|Tap(exclusive: true) { emit(\"tap\") }"] {
            let source = marked.replacingOccurrences(of: "|", with: "")
            XCTAssertEqual(try accept("onTap", in: marked), source)
            XCTAssertEqual(try accept("onDoubleTap", in: marked.replacingOccurrences(of: "onTap|", with: "on|Tap")), source.replacingOccurrences(of: "onTap", with: "onDoubleTap"))
        }
        XCTAssertEqual(try accept("onTap", in: "Text(\"a\").on|Tap"), "Text(\"a\").onTap {  }")
        XCTAssertEqual(try accept("after", in: "Text(\"a\").onTap { aft| { emit(\"late\") } }"), "Text(\"a\").onTap { after(0.3) { emit(\"late\") } }")
    }

    func testAcceptingAWordThatIsAlreadyThereChangesNothing() throws {
        for (label, marked) in [
            ("Text", "Text| { Span(\"a\") }"),
            ("Button", "Butto|n { Text(\"a\") }"),
            ("Card", "component Card(title = \"\") { VStack { content } }\nCar|d { Text(\"a\") }"),
            ("withAnimation", "Text(\"a\").onTap { withAnim|ation { emit(\"tap\") } }"),
            ("return", "func one(x) { retur|n x }\nText(str(one(1)))"),
            ("state", "state| count = 1\nText(str(count))"),
        ] {
            XCTAssertEqual(try accept(label, in: marked), marked.replacingOccurrences(of: "|", with: ""))
        }
    }

    func testAcceptingAFunctionBeforeTheBlockOfAnIfAddsItsArguments() throws {
        XCTAssertEqual(try accept("isEmpty", in: "state list = []\nVStack { if isEmp| { Text(\"none\") } }"), "state list = []\nVStack { if isEmpty() { Text(\"none\") } }")
    }
}
