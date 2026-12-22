import Foundation
import LoomCore
import XCTest

final class ListAnchorTests: XCTestCase {
    func testEarliestLongestRunWithMissingRowsAndTiedPositions() {
        let choices: [Int?] = [nil, 0, 1, 2]
        for length in 0...7 {
            for pattern in 0..<(1 << (length * 2)) {
                let values = (0..<length).map { choices[(pattern >> ($0 * 2)) & 3] }
                let positions = values.map { $0.map { CGFloat($0) * 0.5 - 1 } }
                let anchor = LoomListAnchor.stablePosition(count: length, at: { positions[$0] })
                XCTAssertEqual(anchor, reference(values, precedes: <=), "\(values)")
                XCTAssertEqual(LoomListAnchor.stable(values), reference(values, precedes: <), "\(values)")
            }
        }
    }

    private func reference(_ rows: [Int?], precedes: (Int, Int) -> Bool) -> Int? {
        var lengths = Array(repeating: 0, count: rows.count)
        for i in rows.indices.reversed() {
            guard let start = rows[i] else { continue }
            lengths[i] = 1
            for j in (i + 1)..<rows.count {
                if let next = rows[j], precedes(start, next) {
                    lengths[i] = max(lengths[i], lengths[j] + 1)
                }
            }
        }
        guard let best = lengths.max(), best > 0 else { return nil }
        return lengths.firstIndex(of: best)
    }
}
