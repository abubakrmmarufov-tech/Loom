import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class MatchedExitTests: XCTestCase {
    private func make(blockTransition: String) throws -> LoomView {
        let view = LoomView(document: try Document(data: LoomCompiler.compile("""
        state big = false
        ZStack(alignment: .topLeading) {
            if big {
                Rect().fill(.blue).frame(width: 80, height: 80).matchedGeometry("m").animation(duration: 0.3).id("new")
            } else {
                ZStack(alignment: .topLeading) {
                    Rect().fill(.red).frame(width: 40, height: 40).matchedGeometry("m").animation(duration: 0.3).id("old")
                }.frame(width: 100, height: 100)\(blockTransition).id("block")
            }
        }
        """).encoded()), frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        view.structuralAnimation = 0
        view.updateNow()
        return view
    }

    func testMatchedSourcesInsideARetiringBlockAreHiddenWhenTheirCopyTakesOver() throws {
        for transition in [#".transition("fade/0.5|fade/0.5")"#, #".transition(.fade).animation(duration: 0.5)"#] {
            let view = try make(blockTransition: transition)
            let old = try XCTUnwrap(view.element(id: "old")?.renderObject as? LoomLayer)
            view.runtime.set("big", .bool(true))
            view.updateNow()
            XCTAssertNotNil(view.element(id: "new")?.renderObject, transition)
            XCTAssertTrue(old.isHidden, transition)
        }
    }

    func testMatchedSourcesOfAPlainRemovalStayUntouchedWithoutAnimation() throws {
        let view = try make(blockTransition: "")
        let old = try XCTUnwrap(view.element(id: "old")?.renderObject as? LoomLayer)
        view.runtime.set("big", .bool(true))
        view.updateNow()
        XCTAssertFalse(old.isHidden)
    }

    func testAMatchedViewWithACornerAnchorStartsAtTheOldFrame() throws {
        let view = LoomView(document: try Document(data: LoomCompiler.compile("""
        state big = false
        ZStack(alignment: .topLeading) {
            Rect().fill(.green).frame(width: 100, height: 100)
            if big {
                Rect().fill(.blue).frame(width: 80, height: 80).anchor(.topLeading).matchedGeometry("m").animation(duration: 0.3).id("new")
            } else {
                Rect().fill(.red).frame(width: 40, height: 40).matchedGeometry("m").animation(duration: 0.3).id("old")
            }
        }
        """).encoded()), frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        view.structuralAnimation = 0
        view.updateNow()
        view.runtime.set("big", .bool(true))
        view.updateNow()
        let layer = try XCTUnwrap(view.element(id: "new")?.renderObject as? LoomLayer)
        let move = try XCTUnwrap(layer.animation(forKey: "loom.matched.position") as? CABasicAnimation)
        let from = try XCTUnwrap((move.fromValue as? NSValue)?.pointValue)
        XCTAssertEqual(from.x, layer.position.x, accuracy: 0.5)
        XCTAssertEqual(from.y, layer.position.y, accuracy: 0.5)
    }
}
