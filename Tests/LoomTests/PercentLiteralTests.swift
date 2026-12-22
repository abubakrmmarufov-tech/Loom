import LoomCompiler
import XCTest

final class PercentLiteralTests: XCTestCase {
    func testBarePercentInBothBranchesOfAConditional() throws {
        let header = "state wide = true\nstate a = 7\n"
        let quoted = try LoomCompiler.compile(header + #"Text("\(a % 4)").frame(width: wide ? "50%" : "100%", height: 10)"#)
        for size in ["wide ? 50% : 100%", "wide ? 50%:100%", "wide ? 50% /* Half. */ : 100%"] {
            let bare = try LoomCompiler.compile(header + #"Text("\(a % 4)").frame(width: "# + size + ", height: 10)")
            XCTAssertEqual(bare.encoded(), quoted.encoded(), size)
        }
    }
}
