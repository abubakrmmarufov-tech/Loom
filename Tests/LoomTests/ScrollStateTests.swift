import LoomCore
import XCTest

final class ScrollStateTests: XCTestCase {
    private func order(_ planes: [LoomScrollPlane]) -> [LoomScrollPlane] {
        var planes = planes
        for plane in [LoomScrollPlane.overlay, .raised] {
            guard let move = LoomScrollPlane.move(plane, in: planes), let index = planes.firstIndex(of: plane) else { continue }
            planes.remove(at: index)
            switch move {
            case let .below(ceiling): planes.insert(plane, at: index < ceiling ? ceiling - 1 : ceiling)
            case .top: planes.append(plane)
            }
        }
        return planes
    }

    func testMediaAddedOnTopGoesUnderTheRaisedLayerAndTheOverlay() {
        XCTAssertEqual(order([.media, .raised, .overlay, .media]), [.media, .media, .raised, .overlay])
        XCTAssertEqual(order([.raised, .media]), [.media, .raised])
        XCTAssertEqual(order([.overlay, .media]), [.media, .overlay])
    }

    func testTheOverlayAndTheRaisedLayerStayUnderTheTopPlane() {
        XCTAssertEqual(order([.media, .above, .raised, .overlay]), [.media, .raised, .overlay, .above])
        XCTAssertEqual(order([.raised, .media, .above]), [.media, .raised, .above])
    }

    func testAnOrderedStackDoesNotMove() {
        let planes: [LoomScrollPlane] = [.media, .media, .raised, .overlay, .above]
        XCTAssertNil(LoomScrollPlane.move(.overlay, in: planes))
        XCTAssertNil(LoomScrollPlane.move(.raised, in: planes))
        XCTAssertNil(LoomScrollPlane.move(.raised, in: [.media]))
        XCTAssertNil(LoomScrollPlane.move(.overlay, in: []))
    }

    func testSwapKeepsTheSideMotionAndInsetAndReplacesTheRow() {
        let focus = TableScrollFocus(focus: false, string: "old")
        let states: [(TableScrollState, TableScrollState)] = [
            (.top(id: 1, innerId: 2, animated: false, focus: focus, inset: 3), .top(id: 7, innerId: 8, animated: false, focus: .init(focus: true), inset: 3)),
            (.bottom(id: 1, innerId: 2, animated: true, focus: focus, inset: 4), .bottom(id: 7, innerId: 8, animated: true, focus: .init(focus: true), inset: 4)),
            (.center(id: 1, innerId: nil, animated: false, focus: focus, inset: 5), .center(id: 7, innerId: 8, animated: false, focus: .init(focus: true), inset: 5)),
            (.saveVisible(.aroundIndex(1), true), .saveVisible(.aroundIndex(1), true)),
            (.down(false), .down(false)),
        ]
        for (state, expected) in states {
            XCTAssertEqual(state.swap(to: 7, innerId: 8) { _ in .init(focus: true) }, expected)
            XCTAssertEqual(state.swap(to: 7).animated, state.animated)
        }
        XCTAssertTrue(TableScrollState.none(liveUpdate: false).animated)
    }

    func testFocusOnTextOrAnInnerItemIsNotTheWholeRow() {
        XCTAssertTrue(TableScrollFocus(focus: true).isWholeRow)
        XCTAssertFalse(TableScrollFocus(focus: true, string: "text").isWholeRow)
        XCTAssertFalse(TableScrollFocus(focus: true, innerId: 1).isWholeRow)
    }

    func testAnUnknownScrollPositionHasNoVisibleRows() {
        let position = ScrollPosition()
        XCTAssertEqual(position.visibleRows.location, NSNotFound)
        XCTAssertEqual(position.visibleRows.length, 0)
        XCTAssertEqual(position.rect, .zero)
        XCTAssertEqual(position.direction, .none)
    }
}
