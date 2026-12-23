@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class VectorStepTests: XCTestCase {
    func testPathPointsStartAtTheNodeOffsetAndCloseConsumesNone() throws {
        let (vector, _) = try LoomSVG.compile("""
        <svg viewBox="0 0 64 64">
          <path d="M60 60 L61 61"/>
          <path d="M1 2 L3 4 Q5 6 7 8 C9 10 11 12 13 14 Z M15 16"/>
        </svg>
        """)
        let content = vector.content, node = try XCTUnwrap(vector.content.nodes.last)
        XCTAssertGreaterThan(node.pointStart, 0)
        var verbs: [VectorVerb] = [], coordinates: [[Double]] = []
        content.steps(node) { verb, points in
            verbs.append(verb)
            coordinates.append(points.flatMap { [$0.x, $0.y] })
        }
        XCTAssertEqual(verbs, [.move, .line, .quad, .cubic, .close, .move])
        XCTAssertEqual(coordinates, [[1, 2], [3, 4], [5, 6, 7, 8], [9, 10, 11, 12, 13, 14], [], [15, 16]])
        XCTAssertEqual(content.box(node), CGRect(x: 1, y: 2, width: 14, height: 14))
    }

    func testTheBoxOfACurveFollowsItsOutline() throws {
        func box(_ data: String) throws -> CGRect? {
            let content = try LoomSVG.compile("<svg viewBox=\"0 0 100 100\"><path d=\"\(data)\"/></svg>").vector.content
            return content.box(try XCTUnwrap(content.nodes.last))
        }
        XCTAssertEqual(try box("M0 0 Q50 100 100 0 Z"), CGRect(x: 0, y: 0, width: 100, height: 50))
        XCTAssertEqual(try box("M0 0 Q50 100 100 0 M100 80"), CGRect(x: 0, y: 0, width: 100, height: 80))
    }
}
