import LoomCompiler
import LoomCore
@testable import LoomUI
import XCTest

final class HitTargetsTests: XCTestCase {
    private final class Host: LoomTextHitHost {
        let runtime: LoomRuntime
        var occluder: String?
        var asked = 0

        init(_ source: String) throws {
            runtime = LoomRuntime(document: try LoomCompiler.compile(source), trust: .app)
            _ = runtime.flush()
        }

        func activeTextInteractionOccluder() -> String? { occluder }

        func hit(_ e: Element, _ p: CGPoint, _ match: (Element) -> Bool) -> (Element, CGPoint)? {
            asked += 1
            for child in e.children.reversed() { if let found = hit(child, p, match) { return found } }
            return match(e) ? (e, p) : nil
        }
    }

    private func element(_ source: String) throws -> Element {
        let runtime = LoomRuntime(document: try LoomCompiler.compile("state v = 0.5\nstate on = false\nstate pick = 0\nVStack { \(source) }"), trust: .app)
        _ = runtime.flush()
        return try XCTUnwrap(runtime.root.children.first)
    }

    private func reacts(_ source: String, native: Set<NodeKind> = []) throws -> Bool {
        try element(source).isInteractive(nativeKinds: native)
    }

    func testElementsReactWhenTheyHaveSomethingToDo() throws {
        XCTAssertFalse(try reacts("Rect()"))
        XCTAssertTrue(try reacts("Rect().onTap { on = true }"))
        XCTAssertTrue(try reacts("Rect().onLongPress { on = true }"))
        XCTAssertTrue(try reacts("Rect().disabled(true).onTap { on = true }"))
        XCTAssertFalse(try reacts("Rect().disabled(true).onLongPress { on = true }"))
        XCTAssertTrue(try reacts("Button(\"Go\") { on = true }"))
        XCTAssertTrue(try reacts("PieChart([[\"value\": 1]])"))
    }

    func testSlidersReactWhenTheirValueIsUsed() throws {
        XCTAssertFalse(try reacts("Slider(v)"))
        XCTAssertTrue(try reacts("Slider(value: $v)"))
        XCTAssertTrue(try reacts("Slider(v).onChange { v = newValue }"))
        XCTAssertFalse(try reacts("Slider(value: $v).disabled(true)"))
        XCTAssertFalse(try reacts("StepSlider(value: pick, steps: [\"a\", \"b\"])"))
        XCTAssertTrue(try reacts("StepSlider(value: pick, steps: [\"a\", \"b\"]).onChange { pick = newValue }"))
    }

    func testControlsOfTheSystemHandleTheirOwnClicks() throws {
        let slider = "StepSlider(value: pick, steps: [\"a\", \"b\"]).onChange { pick = newValue }"
        XCTAssertFalse(try reacts(slider, native: [.stepSlider]))
        XCTAssertTrue(try reacts(slider, native: [.toggle, .segments]))
        XCTAssertTrue(try reacts("Segments(titles: [\"a\", \"b\"], selected: 0)"))
        XCTAssertFalse(try reacts("Segments(titles: [\"a\", \"b\"], selected: 0)", native: [.segments]))
        XCTAssertFalse(try reacts("Segments(titles: [\"a\", \"b\"], selected: 0).disabled(true)"))
        XCTAssertFalse(try reacts("Toggle(value: on)"))
        XCTAssertTrue(try reacts("Toggle(value: on).onChange { on = newValue }"))
        XCTAssertFalse(try reacts("Toggle(value: on).onChange { on = newValue }", native: [.toggle]))
        XCTAssertTrue(try reacts("Toggle($on)", native: [.toggle]))
        XCTAssertTrue(try reacts("Toggle(value: on).onTap { on = true }", native: [.toggle]))
    }

    func testTheKindsOfTheSystemAreReadOnlyForTheirControls() throws {
        var reads = 0
        func kinds() -> Set<NodeKind> { reads += 1; return [] }
        XCTAssertTrue(try element("Rect().onTap { on = true }").isInteractive(nativeKinds: kinds()))
        XCTAssertTrue(try element("Slider(value: $v)").isInteractive(nativeKinds: kinds()))
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(try element("Segments(titles: [\"a\"], selected: 0)").isInteractive(nativeKinds: kinds()))
        XCTAssertEqual(reads, 1)
    }

    private func page(occluder: String?) throws -> Host {
        let host = try Host("ZStack { Text(\"behind\").selectable().id(\"text\"); Rect().id(\"cover\"); Rect().id(\"front\") }.id(\"root\")")
        host.occluder = occluder
        return host
    }

    private func isText(_ e: Element) -> Bool { e.kind == .text && e.style.selectable }

    func testTextIsFoundWhenNothingCoversIt() throws {
        for occluder in [nil, "elsewhere"] as [String?] {
            let host = try page(occluder: occluder)
            XCTAssertEqual(host.hitTextInteraction(at: CGPoint(x: 1, y: 2), matching: isText)?.0.style.id, "text")
            XCTAssertEqual(host.hitTextInteraction(at: CGPoint(x: 1, y: 2), matching: isText)?.1, CGPoint(x: 1, y: 2))
            XCTAssertFalse(host.isTextInteractionOccluded(at: .zero, matching: isText))
            XCTAssertNil(host.hitTextInteraction(at: .zero, matching: { $0.style.id == "none" }, whenOccluded: isText))
        }
    }

    func testCoveredTextDoesNotReact() throws {
        let host = try page(occluder: "cover")
        XCTAssertNil(host.hitTextInteraction(at: .zero, matching: isText))
        XCTAssertTrue(host.isTextInteractionOccluded(at: .zero, matching: isText))
        XCTAssertEqual(host.hitTextInteraction(at: .zero, matching: isText, whenOccluded: { $0.style.id == "root" })?.0.style.id, "root")
        XCTAssertNil(host.hitTextInteraction(at: .zero, matching: isText, whenOccluded: { $0.style.id == "none" }))
        XCTAssertEqual(host.hitTextInteraction(at: .zero, matching: { $0.style.id == "front" })?.0.style.id, "front")
        XCTAssertFalse(host.isTextInteractionOccluded(at: .zero, matching: { $0.style.id == "front" }))
        XCTAssertEqual(host.hitTextInteraction(at: .zero, matching: { $0.style.id == "cover" })?.0.style.id, "cover")
    }
}
