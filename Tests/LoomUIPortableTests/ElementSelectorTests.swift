import LoomUI
import XCTest

final class ElementSelectorTests: XCTestCase {
    func testQuotedValuesKeepTheWordAndOperators() throws {
        let index = LoomElementIndex([
            ["kind": "text", "depth": 0, "id": "terms", "text": "Terms and Conditions"],
            ["kind": "text", "depth": 0, "id": "sum", "text": "a=b, 5 > 3"],
            ["kind": "button", "depth": 0, "id": "and", "text": "Terms"],
        ])
        for (selector, ids) in [
            (#"text="Terms and Conditions""#, ["terms"]),
            (#"kind=text and text~"terms and cond" and id=terms"#, ["terms"]),
            (#"text~"a=b""#, ["sum"]),
            (#"text~"5 > 3" and kind=text"#, ["sum"]),
            ("text~Terms and kind!=text", ["and"]),
            (#"text="Terms" and kind=button"#, ["and"]),
        ] {
            let matches = try XCTUnwrap(index.query(selector)["matches"] as? [[String: Any]])
            XCTAssertEqual(matches.compactMap { $0["id"] as? String }, ids, selector)
        }
        XCTAssertThrowsError(try index.query("kind=text and unknown"))
    }
}
