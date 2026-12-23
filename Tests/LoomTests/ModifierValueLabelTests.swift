import LoomCore
import XCTest
@testable import LoomCompiler

final class ModifierValueLabelTests: XCTestCase {
    private func compiled(_ view: String) throws -> [UInt8] {
        [UInt8](try LoomCompiler.compile("state on = true\n" + view).encoded())
    }

    func testADocumentedLabelSetsTheModifierItBelongsTo() throws {
        let pairs = [
            (".hidden(condition: on)", ".hidden(on)"),
            (".disabled(condition: on)", ".disabled(on)"),
            (".opacity(value: 0.5)", ".opacity(0.5)"),
            (".blur(radius: 8)", ".blur(8)"),
            (".tooltip(text: \"Close\")", ".tooltip(\"Close\")"),
            (".grow(weight: 2)", ".grow(2)"),
            (".textAlign(alignment: .center)", ".textAlign(.center)"),
            (".pressScale(scale: 0.9)", ".pressScale(0.9)"),
            (".matchedGeometry(id: \"photo\")", ".matchedGeometry(\"photo\")"),
            (".rotation(degrees: 45)", ".rotation(45)"),
            (".mask(shape: \"circle\")", ".mask(\"circle\")"),
            (".background(color: .red)", ".background(.red)"),
            (".tint(color: .red)", ".tint(.red)"),
            (".color(token: .red, opacity: 0.5)", ".color(.red, opacity: 0.5)"),
        ]
        for (labelled, plain) in pairs {
            XCTAssertEqual(try compiled("Text(\"Close\")" + labelled), try compiled("Text(\"Close\")" + plain), labelled)
        }
    }

    func testNoDocumentedLabelSetsAnotherProperty() throws {
        for entry in LoomDocCatalog.modifierEntries where !entry.name.hasPrefix("on") {
            guard let label = entry.parameters.first?.name, let own = PropKey.named(entry.name),
                  let document = try? LoomCompiler.compile("Text(\"a\").\(entry.name)(\(label): 3)") else { continue }
            let keys = document.nodes.flatMap(\.props).map(\.key).filter { $0 != .text }
            XCTAssertTrue(keys.contains(own) || !keys.contains { $0 == PropKey.named(label) }, ".\(entry.name)(\(label):) sets \(keys)")
        }
    }

    func testPieChartTakesItsDocumentedItemsLabel() throws {
        XCTAssertEqual(try compiled("PieChart(items: [[\"value\": 1]])"), try compiled("PieChart([[\"value\": 1]])"))
    }

    func testOtherLabelsKeepSettingTheirProperty() throws {
        XCTAssertEqual(try compiled("Text(\"a\").background(.card, cornerRadius: 8)"), try compiled("Text(\"a\").background(.card).cornerRadius(8)"))
        XCTAssertEqual(try compiled("Text(\"a\").lineLimit(lines: 2)"), try compiled("Text(\"a\").lineLimit(2)"))
    }
}
