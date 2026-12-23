import LoomCore
import XCTest
@testable import LoomCompiler

final class ModifierValueCompletionTests: XCTestCase {
    func testModifiersOfferTheirOwnValuesInsteadOfColours() {
        let data = LoomCompletionData(colorTokens: ["accent", "text"])
        for (use, value) in [
            (#"Text("").weight(.§)"#, "semibold"),
            (#"Text("").fontWeight(.§)"#, "bold"),
            (#"Image("a").symbol(size: 18, weight: .§)"#, "semibold"),
            (#"Text("").frame(width: 20, maxWidth: .§)"#, "infinity"),
            (#"Text("").layoutDirection(.§)"#, "leftToRight"),
            (#"ZStack(alignment: .§) { Text("") }"#, "topLeading"),
            (#"ScrollView(anchor: .§) { Text("") }"#, "bottom"),
        ] {
            XCTAssertNoThrow(try LoomCompiler.compile(use.replacingOccurrences(of: "§", with: value)), use)
            let caret = (use as NSString).range(of: "§").location
            let labels = LoomCompletion.complete(use.replacingOccurrences(of: "§", with: ""), cursor: caret, data: data).items.map(\.label)
            XCTAssertTrue(labels.contains(value), use)
            XCTAssertFalse(labels.contains("accent"), use)
        }
    }
}
