import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class PieChartTests: XCTestCase {
    let source = """
    state items = [["id": 1, "count": 60, "color": "#3478F6"], ["id": 2, "count": 30, "color": "#FF9500"], ["id": 3, "count": 10, "color": "#34C759"], ["id": 4, "count": 0, "color": "#FF2D55"]]
    state picked = ""
    ZStack { PieChart(items, text: "1.2 GB").borderColor(.background).lineWidth(1).color(.text).tint(.white).frame(width: 300, height: 200).id("c").onChange { picked = newValue } }
    """

    override func setUp() {
        super.setUp()
        PieChartLayer.reduceMotion = { true }
    }

    override func tearDown() {
        PieChartLayer.reduceMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        super.tearDown()
    }

    func view(_ text: String? = nil) throws -> LoomView {
        let doc = try Document(data: LoomCompiler.compile(text ?? source).encoded())
        var theme = LoomTheme.light
        let particle = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!.makeImage()!
        theme.images = { $0 == "spark" ? particle : nil }
        let view = LoomView(document: doc, context: LoomUIContext(theme: theme, localize: { $0 }), frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        view.updateNow()
        return view
    }

    func layer(_ v: LoomView) throws -> PieChartLayer {
        try XCTUnwrap(v.element(id: "c")?.renderObject as? PieChartLayer)
    }

    func testSectionsFollowTheVisibleItems() throws {
        let v = try view()
        let l = try layer(v)
        XCTAssertEqual(l.model.items.map { $0.id }, ["1", "2", "3", "4"])
        XCTAssertEqual(l.model.text, "1.2 GB")
        let chart = try XCTUnwrap(l.sublayers?.first)
        XCTAssertEqual(chart.sublayers?.count, 3)
        let section = try XCTUnwrap(chart.sublayers?.first as? PieChartLayer.Section)
        XCTAssertEqual(section.frame, CGRect(x: 50, y: 0, width: 200, height: 200))
        XCTAssertEqual(section.gradient.type, .radial)
        XCTAssertEqual(section.gradient.locations, [0.5, 0.65, 0.75, 0.85, 1])
        XCTAssertTrue(section.mask === section.shape)
        XCTAssertNotNil(section.label.contents)
        v.runtime.set("items", .list([.record(["id": .int(1), "count": .int(5), "color": .string("#3478F6")])]))
        v.updateNow()
        XCTAssertEqual(chart.sublayers?.count, 1)
        XCTAssertTrue(try XCTUnwrap(chart.sublayers?.first as? PieChartLayer.Section).label.isHidden)
    }

    func testHoverShrinksTheOtherSectionsOnLegacySteps() throws {
        let v = try view()
        let l = try layer(v)
        let blue = CGPoint(x: 150 - 70, y: 100)
        XCTAssertEqual(l.item(at: blue)?.id, "1")
        XCTAssertNil(l.item(at: CGPoint(x: 150, y: 100)))
        XCTAssertNil(l.item(at: CGPoint(x: 1, y: 1)))
        l.hover(blue)
        XCTAssertEqual(l.hovered, "1")
        XCTAssertTrue(l.isHoverAnimating)
        XCTAssertTrue(l.isTicking)
        let chart = try XCTUnwrap(l.sublayers?.first)
        let sections = try XCTUnwrap(chart.sublayers as? [PieChartLayer.Section])
        let now = l.convertTime(CACurrentMediaTime(), from: nil)
        XCTAssertEqual(sections[1].key?.radius, 91)
        l.tick(at: now + 8.0 / 120)
        XCTAssertEqual(sections[0].key?.radius, 91)
        XCTAssertEqual(sections[1].key?.radius ?? 0, 91 - 5 * 0.064 * 8, accuracy: 0.0001)
        l.tick(at: now + 1)
        XCTAssertEqual(sections[1].key?.radius ?? 0, 86, accuracy: 0.0001)
        XCTAssertFalse(l.isTicking)
        XCTAssertTrue((sections[1].shape.animationKeys() ?? []).isEmpty)
        let rest = PieChartLayer.HoverState(selection: ["1": 1], radius: ["2": 1, "3": 1, "4": 1])
        XCTAssertEqual(l.simulateHover(from: rest).count, 1)
        l.hover(nil)
        XCTAssertNil(l.hovered)
        XCTAssertEqual(l.simulateHover(from: rest).count, 32)
    }

    func testLabelsShowExactWholePercentages() throws {
        let v = try view()
        let l = try layer(v)
        v.runtime.set("items", .list([.record(["id": .int(1), "count": .int(29), "color": .string("#3478F6")]), .record(["id": .int(2), "count": .int(71), "color": .string("#FF9500")])]))
        v.updateNow()
        let chart = try XCTUnwrap(l.sublayers?.first)
        let sections = try XCTUnwrap(chart.sublayers as? [PieChartLayer.Section])
        XCTAssertEqual(sections.compactMap { $0.labelKey?.0 }, ["29%", "71%"])
    }

    func testHugeCountsDoNotOverflowTheTotal() throws {
        let v = try view()
        let l = try layer(v)
        v.runtime.set("items", .list([.record(["id": .int(1), "count": .double(1e19), "color": .string("#3478F6")]), .record(["id": .int(2), "count": .double(1e19), "color": .string("#FF9500")])]))
        v.updateNow()
        let chart = try XCTUnwrap(l.sublayers?.first)
        let sections = try XCTUnwrap(chart.sublayers as? [PieChartLayer.Section])
        XCTAssertEqual(sections.compactMap { $0.labelKey?.0 }, ["50%", "50%"])
        XCTAssertEqual(l.item(at: CGPoint(x: 80, y: 100))?.id, "1")
        l.hover(CGPoint(x: 220, y: 100))
        XCTAssertEqual(l.hovered, "2")
    }

    func testCountUpSurvivesHugeAndNegativeCounts() throws {
        PieChartLayer.reduceMotion = { false }
        let v = try view("""
        state items = [["id": 1, "count": -10000000000000000000.0, "color": "#3478F6"], ["id": 2, "count": 10000000000000000000.0, "color": "#FF9500"], ["id": 3, "count": 10000000000000000000.0, "color": "#34C759"]]
        ZStack { PieChart(items, text: "1 KB").frame(width: 300, height: 200).id("c") }
        """)
        let l = try layer(v)
        v.runtime.set("items", .list([.record(["id": .int(1), "count": .double(1e19), "color": .string("#3478F6")])]))
        v.updateNow()
        l.tick(at: l.convertTime(CACurrentMediaTime(), from: nil) + 10)
        XCTAssertFalse(l.isCounting)
        XCTAssertEqual(l.model.items.map { $0.count }, [9_200_000_000_000_000_000])
    }

    func testClickReportsTheItemUnderThePointer() throws {
        let v = try view()
        let l = try layer(v)
        XCTAssertEqual(l.click(at: CGPoint(x: 150 + 70, y: 100)), "2")
        XCTAssertEqual(l.click(at: CGPoint(x: 150, y: 100)), nil)
    }

    func testCentreTextShrinksToTheInnerCircle() {
        let small = PieChartText.counter("1.2 GB", limit: 80)
        XCTAssertLessThanOrEqual(small.size.width, 80)
        XCTAssertEqual(small.cells.count, 6)
        let long = PieChartText.counter("Nothing to show here at all", limit: 80)
        XCTAssertLessThanOrEqual(long.size.width, 80)
        XCTAssertLessThan(long.size.height, small.size.height)
    }

    func testCountUpStepsAtSixtyHertzAndStops() throws {
        PieChartLayer.reduceMotion = { false }
        let v = try view()
        let l = try layer(v)
        XCTAssertTrue(l.isCounting)
        XCTAssertEqual(l.counting.count, 4)
        let first = l.counting["1"]?.value ?? 0
        XCTAssertGreaterThan(first, 25)
        XCTAssertLessThan(first, 60)
        let now = l.convertTime(CACurrentMediaTime(), from: nil)
        l.tick(at: now + 10.0 / 60)
        XCTAssertGreaterThan(l.counting["1"]?.value ?? 60, first)
        l.tick(at: now + 10)
        XCTAssertFalse(l.isCounting)
        XCTAssertFalse(l.isTicking)
        v.runtime.set("items", .list([.record(["id": .int(1), "count": .int(10), "color": .string("#3478F6")]), .record(["id": .int(2), "count": .int(30), "color": .string("#FF9500")])]))
        v.updateNow()
        XCTAssertEqual(l.counting["1"]?.value, 59)
        XCTAssertNil(l.counting["2"])
    }

    func testTooltipShowsTheHoveredBadgeAndFades() throws {
        let v = try view("""
        state items = [["id": 1, "count": 60, "color": "#3478F6", "badge": [["text": "60%", "weight": "medium"], ["text": "  Videos"]]], ["id": 2, "count": 40, "color": "#FF9500"]]
        ZStack { PieChart(items, text: "1 KB").frame(width: 300, height: 200).id("c") }
        """)
        let l = try layer(v)
        l.hover(CGPoint(x: 80, y: 100))
        let tip = try XCTUnwrap(l.tooltip)
        XCTAssertNotNil(tip.text.contents)
        XCTAssertNotNil(tip.animation(forKey: "opacity"))
        XCTAssertEqual(tip.cornerCurve, .continuous)
        l.hover(CGPoint(x: 220, y: 100))
        XCTAssertNil(l.tooltip)
        XCTAssertEqual(tip.opacity, 0)
        XCTAssertNil(l.click(at: CGPoint(x: 150, y: 100)))
    }

    func testParticlesRunOnCoreAnimationUnderTheSectionMask() throws {
        PieChartLayer.reduceMotion = { false }
        let v = try view("""
        state items = [["id": 1, "count": 60, "color": "#3478F6", "particle": "spark"], ["id": 2, "count": 40, "color": "#FF9500"]]
        ZStack { PieChart(items, text: "1 KB").frame(width: 300, height: 200).id("c") }
        """)
        let l = try layer(v)
        let chart = try XCTUnwrap(l.sublayers?.first)
        let sections = try XCTUnwrap(chart.sublayers as? [PieChartLayer.Section])
        let withParticles = try XCTUnwrap(sections.first { $0.particleBox != nil })
        let box = try XCTUnwrap(withParticles.particleBox)
        XCTAssertEqual(box.sublayers?.count, 3)
        XCTAssertEqual((box as? CAReplicatorLayer)?.instanceCount, 8)
        XCTAssertEqual(withParticles.sublayers?.firstIndex(of: box), 1)
        let particle = try XCTUnwrap(box.sublayers?.first)
        XCTAssertEqual(particle.bounds.size, CGSize(width: 4, height: 4))
        let cycle = try XCTUnwrap(particle.animation(forKey: "cycle") as? CAKeyframeAnimation)
        XCTAssertEqual(cycle.repeatCount, .infinity)
        XCTAssertEqual(cycle.values?.count, PieChartParticles.lives * 2)
        for track in PieChartParticles.tracks {
            for life in track.cycle {
                XCTAssertTrue((20 ..< 40).contains(life.velocity))
                XCTAssertTrue((0.1 ..< 0.4).contains(life.alpha))
                XCTAssertTrue((0.11 ... 0.22).contains(life.scale))
            }
        }
        XCTAssertEqual(sections.filter { $0.particleBox != nil }.count, 1)
        l.particlesFrozen = true
        XCTAssertEqual(box.speed, 0)
        l.particlesFrozen = false
        XCTAssertEqual(box.speed, 1)
    }
}
