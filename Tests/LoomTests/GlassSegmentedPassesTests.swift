import XCTest
@testable import LoomCore

final class GlassSegmentedPassesTests: XCTestCase {
    private let layout = MetalGlassSegmentedLayout(labels: ["Day", "Week"], advances: [23.5, 34], size: .large)

    private func control(p: Double = 0.5, lifted: Bool = true, scale: Double = 1.25, stretch: CGSize = CGSize(width: 1, height: 1), glow: Double = 0,
                         selected: Int = 1, pillLayers: Int = 1, grouped: Bool = false) -> GlassProgramSegmented {
        var state = MetalGlassSegmentedLens.State(rect: layout.pillFrames[1], p: p, lifted: lifted, selected: selected,
                                                  platter: MetalGlassPress.State(scale: scale, glowCenter: .zero, glowSize: 96, glowOpacity: glow, bigGlowOpacity: 0, active: true),
                                                  animating: false)
        state.lensScale = stretch
        state.pillLayers = pillLayers
        state.clonesGrouped = grouped
        return GlassProgramSegmented(layout: layout, state: state, dark: false, key: true, origin: CGPoint(x: 30.5, y: 12))
    }

    private func passes(_ control: GlassProgramSegmented, labels: [CGRect?]? = nil) throws -> GlassSegmentedPasses {
        let plan = try XCTUnwrap(control.plan(canvas: [320, 100], scale: 2, gamma: 2.2)).plan
        return GlassSegmentedPasses(control, root: plan.root, labels: labels ?? [CGRect(x: 40, y: 16, width: 30, height: 20), CGRect(x: 90, y: 16, width: 40, height: 20)])
    }

    private func names(_ passes: [GlassSegmentedPasses.Pass]) -> [String] {
        passes.map { pass in
            switch pass {
            case .displacement: return "displacement"
            case let .vibrant(v, label):
                if v.glow { return "glow" }
                return label.map { v.knock != nil ? "knocked \($0)" : "label \($0)" } ?? "pill"
            }
        }
    }

    func testARestingControlDrawsThePillUnderTheSelectedLabel() throws {
        let passes = try passes(control(p: 0, lifted: false))
        XCTAssertEqual(names(passes.platter), ["pill", "label 1", "knocked 0", "knocked 1"])
        XCTAssertTrue(passes.clones.isEmpty)
        XCTAssertNil(passes.lens)
    }

    func testALiftedControlDrawsCopiesOfTheLabelsAndTheLensOnTop() throws {
        let passes = try passes(control(glow: 0.4))
        XCTAssertEqual(names(passes.platter), ["displacement", "pill", "knocked 0", "knocked 1", "glow"])
        XCTAssertEqual(names(passes.clones), ["label 0", "label 1"])
        let lens = try XCTUnwrap(passes.lens)
        XCTAssertEqual(lens.opacity, MetalGlassVibrant.layerOpacity(0.5))
        XCTAssertEqual(lens.scene.renderOptions.targetGamma, 2.2)
    }

    func testTheLensAndThePillReplaceEachOther() throws {
        let start = try passes(control(p: 0))
        XCTAssertEqual(names(start.platter), ["pill", "knocked 0", "knocked 1"])
        XCTAssertNil(start.lens)
        let end = try passes(control(p: 1))
        XCTAssertEqual(names(end.platter), ["displacement", "knocked 0", "knocked 1"])
        XCTAssertNotNil(end.lens)
        XCTAssertEqual(names(try passes(control(p: 0, pillLayers: 3)).platter).filter { $0 == "pill" }.count, 3)
    }

    func testALabelWithoutAPictureIsLeftOut() throws {
        let rect = CGRect(x: 90, y: 16, width: 40, height: 20)
        XCTAssertEqual(names(try passes(control(p: 0, lifted: false), labels: [rect, nil]).platter), ["pill", "knocked 0"])
        XCTAssertEqual(names(try passes(control(), labels: [nil, rect]).clones), ["label 1"])
        XCTAssertEqual(names(try passes(control(), labels: []).clones), [])
        XCTAssertEqual(names(try passes(control(p: 0, lifted: false, selected: 9)).platter), ["pill", "knocked 0", "knocked 1"])
    }

    func testGroupedCopiesAreDrawnOffscreen() throws {
        func offscreen(_ passes: GlassSegmentedPasses) -> [Bool] {
            passes.clones.compactMap { if case let .vibrant(v, _) = $0 { return v.offscreen8 } else { return nil } }
        }
        XCTAssertEqual(offscreen(try passes(control(grouped: true))), [true, true])
        XCTAssertEqual(offscreen(try passes(control())).first, false)
    }

    func testDisplacementIsMeasuredInPixels() throws {
        let control = control()
        guard case let .displacement(displacement)? = try passes(control).platter.first else { return XCTFail("A lifted lens displaces the platter") }
        let lens = GlassSegmentedLensShape(control).frame
        XCTAssertEqual(displacement.lens, lens)
        XCTAssertEqual(displacement.parameters(scale: 2), [Float(lens.minX * 2), Float(lens.minY * 2), Float(lens.maxX * 2), Float(lens.maxY * 2),
                                                          Float(layout.size.displacementHeight), 11.25, 1.25])
        XCTAssertEqual(displacement.scene.elements[0].gradientOvalization, 0.5)
    }

    func testLensShapeUndoesThePlatterFlexAndTheStretch() throws {
        let still = control(), plain = GlassSegmentedLensShape(still)
        XCTAssertEqual(plain.frame, still.flexed(still.state.rect))
        XCTAssertEqual(plain.radius, Double(plain.frame.height) / 2)
        XCTAssertNil(plain.transform)
        XCTAssertEqual(plain.unflexed.width, still.state.rect.width, accuracy: 1e-9)
        XCTAssertEqual(plain.unflexed.minX * 1.25, plain.frame.minX, accuracy: 1e-9)
        let pulled = control(stretch: CGSize(width: 1.1, height: 0.8)), stretched = GlassSegmentedLensShape(pulled)
        XCTAssertEqual(stretched.frame, plain.frame)
        XCTAssertEqual(stretched.unflexed.width * 1.1, plain.unflexed.width, accuracy: 1e-9)
        XCTAssertEqual(stretched.unflexed.height * 0.8, plain.unflexed.height, accuracy: 1e-9)
        XCTAssertEqual(stretched.transform, [Double(plain.unflexed.minX), Double(plain.unflexed.minY), 1.1, 0.8])
        XCTAssertEqual(try passes(pulled).lens?.scene.shapeTransform, stretched.transform)
    }

    func testLabelsFlexWithThePlatterAndClonesScaleAroundTheirAnchor() {
        let still = control(scale: 1)
        let raster = CGRect(x: 50, y: 16, width: 30, height: 20)
        XCTAssertEqual(still.labelRect(raster), raster)
        XCTAssertEqual(still.contentLabelRect(raster), raster)
        let flexed = control()
        XCTAssertEqual(flexed.labelRect(raster).width, 37.5)
        XCTAssertEqual(flexed.contentLabelRect(raster).minY, flexed.labelRect(raster).minY)
        XCTAssertEqual(flexed.contentLabelRect(raster).minX - flexed.labelRect(raster).minX, 0.0625, accuracy: 1e-9)
        let anchor = flexed.flexed(layout.cloneAnchor(1)), k = flexed.state.labelScale
        let clone = flexed.cloneRect(CGRect(x: anchor.x - 5, y: anchor.y - 2, width: 10, height: 4), of: 1)
        XCTAssertEqual(clone.midX, anchor.x, accuracy: 1e-9)
        XCTAssertEqual(clone.width, 10 * k, accuracy: 1e-9)
    }
}
