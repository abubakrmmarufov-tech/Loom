import AppKit
import Metal
import simd
import XCTest
@testable import Loom3D
import LoomModelPayload
import LoomCompiler
import LoomCore
import LoomUI

final class GlyphMaterialTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Loom3D.install()
    }

    func testCompilerChecksGlyphMaterialsAndGrass() throws {
        XCTAssertNoThrow(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#a08060\", alphabet: \"stone\", scale: 2, fill: 0.1, grain: 0.4)) }.frame(height: 100)"))
        XCTAssertNoThrow(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#a08060\", alphabet: .foliage)) }.frame(height: 100)"))
        XCTAssertNoThrow(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#a08060\", alphabet: \"#o+ \")) }.frame(height: 100)"))
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#a08060\", alphabet: \"ж\")) }.frame(height: 100)"))
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#a08060\", scale: 0)) }.frame(height: 100)"))
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#a08060\", glow: 1)) }.frame(height: 100)"))
        XCTAssertNoThrow(try LoomCompiler.compile("Scene3D(background: \"#000\") { GlyphGrass(area: [10, 10], density: 12, glyphs: \"/|\", holes: [[0, 0, 2]], paths: [[-5, 0, 5, 0, 1]]).position([0, 0.1, 0]) }.frame(height: 100)"))
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { GlyphGrass(area: [10, 10], density: 1000) }.frame(height: 100)"))
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { GlyphGrass(area: [10, 10], wind: 2) }.frame(height: 100)"))
    }

    func testGlyphMaterialsShareOneTableEntryPerDistinctLook() throws {
        let doc = try LoomCompiler.compile("""
        Scene3D(background: "#000") {
            Mesh(.box).material(.glyphs("#a08060", alphabet: "stone"))
            Mesh(.sphere).position([2, 0, 0]).material(.glyphs("#405060", alphabet: "stone"))
            Mesh(.box).position([4, 0, 0]).material(.glyphs("#a08060", alphabet: "wood", scale: 2))
            Mesh(.box).position([6, 0, 0]).color("#ffffff")
        }.frame(width: 200, height: 100)
        """)
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 200, height: 100), trust: .app)
        view.startSources()
        view.updateNow()
        let scene = try XCTUnwrap(view.plugin(LoomScenePlugin.self)).scene
        scene.rebuildBatches()
        XCTAssertEqual(scene.glyphTable.count, 2, "a colour change keeps the glyph entry")
        let indices = scene.nodes.filter { $0.kind == .mesh }.map(\.glyphIndex)
        XCTAssertEqual(indices, [0, 0, 1, -1])
        let wood = GlyphMaterial3D(LoomRecord(["alphabet": .string("wood"), "scale": .double(2)]))
        XCTAssertEqual(wood.cell.x, GlyphMaterial3D.baseCell.x * 2, accuracy: 1e-6)
        XCTAssertEqual(wood.cell.y, GlyphMaterial3D.baseCell.y * 2, accuracy: 1e-6)
        let custom = GlyphMaterial3D(LoomRecord(["alphabet": .string("ab\u{1F600}c"), "fill": .double(3)]))
        XCTAssertEqual(custom.glyphs, Array("abc".utf8))
        XCTAssertEqual(custom.fill, 1)
    }

    func testGrassKeepsHolesAndPathsClearAndStaysWithinItsBudget() {
        let spec = Value.record([
            "area": .list([.double(20), .double(20)]), "density": .double(16), "patches": .double(0),
            "holes": .list([.list([.double(4), .double(4), .double(2)])]),
            "paths": .list([.list([.double(-10), .double(-5), .double(10), .double(-5), .double(2)])]),
        ])
        let grass = GlyphGrass3D(spec: spec, budget: 1_000_000)
        XCTAssertGreaterThan(grass.cards.count, 20 * 20 * 16 * 8 / 10)
        for card in grass.cards {
            XCTAssertGreaterThan(simd_length(SIMD2(card.x - 4, card.z - 4)), 2 * 0.85 - 1e-4)
            XCTAssertGreaterThan(abs(card.z + 5), 1 * 0.85 - 1e-4)
            XCTAssertTrue([UInt32(47), 92, 124].contains(card.glyph & 255))
        }
        XCTAssertEqual(GlyphGrass3D(spec: spec, budget: 1_000_000).cards.map(\.x), grass.cards.map(\.x), "the same seed gives the same field")
        XCTAssertEqual(GlyphGrass3D(spec: spec, budget: 500).cards.count, 500)
        let patchy = GlyphGrass3D(spec: .record(["area": .list([.double(20), .double(20)]), "density": .double(16), "patches": .double(0.5)]), budget: 1_000_000)
        XCTAssertLessThan(patchy.cards.count, grass.cards.count * 3 / 4)
        XCTAssertGreaterThan(patchy.cards.count, grass.cards.count / 5)
        XCTAssertEqual(GlyphGrass3D.cardBudget(.untrusted), 20_000)
    }

    func testGlyphResourcesAreBuiltOffTheMainThread() throws {
        guard let metal = Metal3D.shared() else { throw XCTSkip("Metal unavailable") }
        let deadline = Date().addingTimeInterval(10)
        var resources = metal.glyphResources(wait: false)
        while resources == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            resources = metal.glyphResources(wait: false)
        }
        let ready = try XCTUnwrap(resources)
        XCTAssertEqual(ready.atlas.texture.arrayLength, GlyphAtlas3D.count * GlyphAtlas3D.weights)
        XCTAssertGreaterThan(ready.atlas.texture.mipmapLevelCount, 4)
        XCTAssertNotNil(ready.pipelines?.grass)
        XCTAssertNotNil(ready.grassGBuffer)
        XCTAssertFalse(metal.glyphsUnavailable)
    }

    func testWaterReflectsLightsAndTheVignetteDarkensTheCorners() throws {
        XCTAssertNoThrow(try LoomCompiler.compile("Scene3D(background: \"#000\", vignette: 0.45) { Mesh(.plane).material(.water(\"#0c2030\", ripples: [\"hero\"])) }.frame(height: 100)"))
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.plane).material(.water(\"#0c2030\", fill: 0.1)) }.frame(height: 100)"))
        func pond(_ water: String, vignette: Double = 0) -> String {
            """
            Scene3D(camera: .perspective(fov: 40, position: [0, 4, 8], target: [0, 0, 0]), background: "#202020", shadows: false, vignette: \(vignette)) {
                Light(.ambient, intensity: 0.3)
                Light(.point, color: "#ffb060", intensity: 3, range: 6).position([0, 1.2, -3])
                Mesh(.plane).size([20, 1, 20]).material(\(water))
                Mesh(.box).size(0.3).position([1.5, 0.15, 1]).color("#ffffff").id("hero")
            }.frame(width: 240, height: 180)
            """
        }
        guard let lambert = try Ascii3DTests.render(pond(".lambert(\"#0c2030\")"), size: CGSize(width: 240, height: 180), time: 1),
              let water = try Ascii3DTests.render(pond(".water(\"#0c2030\", ripples: [\"hero\"])"), size: CGSize(width: 240, height: 180), time: 1),
              let shaded = try Ascii3DTests.render(pond(".lambert(\"#0c2030\")", vignette: 0.6), size: CGSize(width: 240, height: 180), time: 1) else {
            throw XCTSkip("Metal unavailable")
        }
        func luma(_ p: [UInt8], _ x: Int, _ y: Int, _ w: Int) -> Int { let i = (y * w + x) * 4; return Int(p[i]) + Int(p[i + 1]) + Int(p[i + 2]) }
        var brighter = 0, varied = Set<Int>()
        for y in stride(from: lambert.height / 2, to: lambert.height, by: 2) {
            for x in stride(from: 0, to: lambert.width, by: 2) {
                let w = luma(water.pixels, x, y, water.width)
                if w > luma(lambert.pixels, x, y, lambert.width) + 60 { brighter += 1 }
                varied.insert(w / 16)
            }
        }
        XCTAssertGreaterThan(brighter, 40, "the lantern and glints show on the water")
        var lo = SIMD2(Int.max, Int.max), hi = SIMD2(Int.min, Int.min), mid = 0, bright = 0
        for y in 0..<water.height {
            for x in 0..<water.width {
                let i = (y * water.width + x) * 4
                guard Int(water.pixels[i + 2]) > Int(water.pixels[i]) + 60 else { continue }
                let w = luma(water.pixels, x, y, water.width), l = luma(lambert.pixels, x, y, lambert.width)
                guard w > l + 250 else { if w > l + 90 { mid += 1 }; continue }
                bright += 1
                lo = SIMD2(min(lo.x, x), min(lo.y, y))
                hi = SIMD2(max(hi.x, x), max(hi.y, y))
            }
        }
        XCTAssertGreaterThan(bright, 20)
        XCTAssertGreaterThan(hi.y - lo.y, (hi.x - lo.x) * 2, "the lantern's reflection is a streak along the view")
        XCTAssertLessThan(mid, bright * 2, "strokes, not a soft halo")
        XCTAssertGreaterThan(varied.count, 6, "waves, marks and rings vary the surface")
        XCTAssertTrue(water.plugin.wantsClock, "water keeps the scene clock running")
        XCTAssertEqual(water.plugin.scene.rippleIds, ["hero"])
        let w = lambert.width, h = lambert.height
        XCTAssertLessThan(luma(shaded.pixels, 2, 2, w), luma(lambert.pixels, 2, 2, w) * 3 / 4, "corners darken")
        XCTAssertEqual(Double(luma(shaded.pixels, w / 2, h / 2, w)), Double(luma(lambert.pixels, w / 2, h / 2, w)), accuracy: 3, "the centre keeps its colour")
    }

    func testBoldAndHeavyAtlasSlicesCoverMore() throws {
        guard let metal = Metal3D.shared(), let atlas = metal.glyphResources(wait: true)?.atlas else { throw XCTSkip("Metal unavailable") }
        XCTAssertEqual(atlas.texture.arrayLength, GlyphAtlas3D.count * GlyphAtlas3D.weights)
        func coverage(_ slice: Int) -> Int {
            var pixels = [UInt8](repeating: 0, count: GlyphAtlas3D.slot.x * GlyphAtlas3D.slot.y)
            atlas.texture.getBytes(&pixels, bytesPerRow: GlyphAtlas3D.slot.x, bytesPerImage: pixels.count, from: MTLRegionMake2D(0, 0, GlyphAtlas3D.slot.x, GlyphAtlas3D.slot.y), mipmapLevel: 0, slice: slice)
            return pixels.reduce(0) { $0 + Int($1) }
        }
        let hash = Int(Character("#").asciiValue!) - 33
        let regular = coverage(hash), bold = coverage(hash + GlyphAtlas3D.count), heavy = coverage(hash + 2 * GlyphAtlas3D.count)
        XCTAssertGreaterThan(bold, regular * 11 / 10)
        XCTAssertGreaterThan(heavy, bold)
        XCTAssertEqual(GlyphMaterial3D(LoomRecord(["weight": .string("heavy")])).gpu.countSparseInk.w, 2)
        XCTAssertEqual(GlyphMaterial3D(water: LoomRecord(["weight": .string("bold")])).gpu.countSparseInk.w, 5)
        XCTAssertNoThrow(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#a08060\", weight: \"heavy\")) }.frame(height: 100)"))
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#a08060\", weight: \"thin\")) }.frame(height: 100)"))
    }

    func testShadowStrengthAmbientAndContactShadowsDarkenShade() throws {
        DemoRig3D.register(named: "rig.glb")
        func scene(_ extra: String) -> String {
            """
            Scene3D(camera: .perspective(fov: 40, position: [0, 9, 9], target: [0, 0, 0]), background: "#000000"\(extra)) {
                Light(.ambient, intensity: 0.5)
                Light(.directional, intensity: 1, direction: [1, -1, 0])
                Mesh(.plane).size([30, 1, 30]).color("#707070")
                Mesh(.box).size([2, 2, 2]).position([-3, 1, 0]).color("#707070")
                Model("rig.glb").play("idle").speed(0).position([3, 0, 0]).id("hero")
            }.frame(width: 240, height: 180)
            """
        }
        guard let plain = try Ascii3DTests.render(scene(", contactShadows: false"), size: CGSize(width: 240, height: 180)),
              let strong = try Ascii3DTests.render(scene(", shadowStrength: 1, shadowAmbient: 0.3"), size: CGSize(width: 240, height: 180)),
              let contact = try Ascii3DTests.render(scene(""), size: CGSize(width: 240, height: 180)) else {
            throw XCTSkip("Metal unavailable")
        }
        func luma(_ f: (pixels: [UInt8], width: Int, height: Int, plugin: LoomScenePlugin, cpuMs: Double), _ world: F3) -> Int {
            let c = f.plugin.viewProj * F4(world, 1)
            let x = Int((c.x / c.w + 1) / 2 * Float(f.width)), y = Int((1 - c.y / c.w) / 2 * Float(f.height))
            let i = (y * f.width + x) * 4
            return Int(f.pixels[i]) + Int(f.pixels[i + 1]) + Int(f.pixels[i + 2])
        }
        let shade = F3(-1.1, 0, 0.3), open = F3(0, 0, 3), foot = F3(2.72, 0, 0.1)
        XCTAssertLessThan(luma(plain, shade), luma(plain, open) * 9 / 10, "the box shadows the ground behind it")
        XCTAssertLessThan(luma(strong, shade) * 10, luma(plain, shade) * 6, "full strength and less ambient make the shade clearly darker")
        XCTAssertEqual(Double(luma(strong, open)), Double(luma(plain, open)), accuracy: 6, "lit ground keeps its colour")
        XCTAssertGreaterThan(strong.plugin.uniforms.clock.w, 0.5, "the skinned model is a contact occluder")
        XCTAssertLessThan(luma(contact, foot), luma(plain, foot) * 19 / 20, "the ground at the character's feet darkens")
        XCTAssertEqual(plain.plugin.uniforms.clock.w, 0)
    }

    func testFootstepDustPuffsWithoutDocumentWork() throws {
        DemoRig3D.register(named: "rig.glb")
        let doc = try LoomCompiler.compile("""
        state x = 0.0
        state events = 0
        on animationEvent(name, id, foot) { events += 1 }
        Scene3D(camera: .perspective(fov: 40, position: [0, 4, 8], target: [0, 0, 0]), background: "#000") {
            Model("rig.glb").position([x, 0, 0]).play("idle").locomotion(walk: "walk", idle: "idle").footIK(["foot_L", "foot_R"], events: false, dust: "#c9b48a").id("hero")
            Mesh(.box).size([40, 0.2, 40]).position([0, -0.1, 0])
        }.frame(width: 300, height: 200)
        """)
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 200), trust: .app)
        view.startSources()
        view.updateNow()
        let p = try XCTUnwrap(view.plugin(LoomScenePlugin.self))
        var x = 0.0
        var cards: [GrassCard] = []
        var peak = 0
        for _ in 0 ..< 150 {
            x += 1.2 / 60
            view.runtime.set("x", .double(x))
            view.updateNow()
            p.tick(1 / 60)
            p.scene.dust.cards(at: p.scene.time, into: &cards)
            peak = max(peak, cards.count)
        }
        XCTAssertGreaterThanOrEqual(p.scene.dust.particles.count, 3 * DustPuffs3D.perPuff, "each footstep leaves a puff")
        XCTAssertGreaterThan(peak, 0)
        XCTAssertEqual(view.runtime.value(of: "events")?.asInt, 0, "dust needs no document events")
        XCTAssertTrue(cards.allSatisfy { DustPuffs3D.glyphs.contains(UInt8($0.glyph & 255)) && $0.height < 0.25 })
        for _ in 0 ..< 120 { p.tick(1 / 60) }
        p.scene.dust.cards(at: p.scene.time, into: &cards)
        XCTAssertTrue(cards.isEmpty, "puffs fade out")
        XCTAssertFalse(p.scene.dust.alive(at: p.scene.time))
    }

    func testAlphabetsFollowGLTFMaterialNames() throws {
        var payload = ModelPartTests.payload()
        payload.materials[0].name = "Skin.001"
        payload.materials[1].name = "Trousers"
        let decoded = try ModelPreviewPayload.decode(payload.encoded(), limits: .standard)
        XCTAssertEqual(decoded.materials.map(\.name), ["Skin.001", "Trousers"], "names survive the payload")
        XCTAssertEqual(GlyphMaterial3D.materialKey("Skin.001"), "skin")
        XCTAssertEqual(GlyphMaterial3D.materialKey(" Leather.12 "), "leather")
        XCTAssertEqual(GlyphMaterial3D.materialKey("v1.5a"), "v1.5a")
        ModelLibrary.register(name: "named.glb", payload: decoded)
        let doc = try LoomCompiler.compile("""
        Scene3D(background: "#000") {
            Model("named.glb").material(.glyphs("#ffffff", alphabets: ["skin": "skin", "TROUSERS": ["alphabet": "=+", "scale": 0.5, "weight": "bold"]], alphabet: "stone")).id("whole")
            Model("named.glb").part("entry.b").material(.glyphs("#ffffff", alphabets: ["trousers": "#"])).id("part")
            Model("named.glb").material(.glyphs("#ffffff", alphabet: "cloth")).id("plain")
        }.frame(width: 200, height: 100)
        """)
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { Model(\"named.glb\").material(.glyphs(\"#fff\", alphabets: [\"skin\": [\"glow\": 1]])) }.frame(height: 100)"))
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { Model(\"named.glb\").material(.glyphs(\"#fff\", alphabets: [\"skin\": \"ж\"])) }.frame(height: 100)"))
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 200, height: 100), trust: .app)
        view.startSources()
        view.updateNow()
        let scene = try XCTUnwrap(view.plugin(LoomScenePlugin.self)).scene
        scene.rebuildBatches()
        let whole = try XCTUnwrap(scene.node("whole")), part = try XCTUnwrap(scene.node("part")), plain = try XCTUnwrap(scene.node("plain"))
        XCTAssertEqual(whole.glyphMaterialSlots.count, 2)
        let skin = scene.glyphTable[whole.glyphMaterialSlots[0]], trousers = scene.glyphTable[whole.glyphMaterialSlots[1]], base = scene.glyphTable[whole.glyphIndex]
        func glyphs(_ g: GlyphGPU) -> [UInt8] { (0 ..< Int(g.countSparseInk.x)).map { UInt8((g.codes[$0 >> 2] >> UInt32(($0 & 3) * 8)) & 255) } }
        XCTAssertEqual(glyphs(skin), Array("::..o".utf8))
        XCTAssertEqual(glyphs(trousers), Array("=+".utf8))
        XCTAssertEqual(trousers.cellFillGrain.x, GlyphMaterial3D.baseCell.x * 0.5, accuracy: 1e-6)
        XCTAssertEqual(trousers.countSparseInk.w, 1, "the variant's own weight")
        XCTAssertEqual(glyphs(base), Array("##ooo+++::".utf8), "the default alphabet stays for the node")
        XCTAssertEqual(glyphs(scene.glyphTable[part.glyphMaterialSlots[1]]), Array("#".utf8), "a .part maps by the same names")
        XCTAssertEqual(part.glyphMaterialSlots[0], part.glyphIndex, "unmapped materials fall back to the default alphabet")
        XCTAssertTrue(plain.glyphMaterialSlots.isEmpty)
        guard let frame = try Ascii3DTests.render("""
            Scene3D(camera: .perspective(fov: 40, position: [0, 3, 6], target: [0, 0.5, 0]), background: "#000", shadows: false) {
                Light(.ambient, intensity: 0.8)
                Model("named.glb").material(.glyphs("#ffffff", alphabets: ["skin": "skin", "trousers": "=+"], ink: 2))
            }.frame(width: 240, height: 180)
            """, size: CGSize(width: 240, height: 180)) else { throw XCTSkip("Metal unavailable") }
        XCTAssertGreaterThan(frame.pixels.enumerated().filter { $0.offset % 4 != 3 && $0.element > 120 }.count, 100, "a two-material model draws with both alphabets")
    }

    func testInkFloorKeepsStrokesLegibleInTheDark() throws {
        func night(_ floor: Double) -> String {
            """
            Scene3D(camera: .perspective(fov: 30, position: [2.2, 2.4, 4.2], target: [0, 0.6, 0]), background: "#000000", shadows: false) {
                Light(.ambient, intensity: 0.03)
                Mesh(.box).size([1.6, 1.2, 1.6]).position([0, 0.6, 0]).material(.glyphs("#e0c090", alphabet: "stone", scale: 3, inkFloor: \(floor)))
            }.frame(width: 240, height: 180)
            """
        }
        XCTAssertThrowsError(try LoomCompiler.compile(night(1.5)))
        guard let dark = try Ascii3DTests.render(night(0), size: CGSize(width: 240, height: 180)),
              let floored = try Ascii3DTests.render(night(0.6), size: CGSize(width: 240, height: 180)) else { throw XCTSkip("Metal unavailable") }
        var brightDark = 0, brightFloored = 0, raisedFill = 0
        for i in 0..<(dark.width * dark.height) {
            let a = Int(dark.pixels[i * 4]) + Int(dark.pixels[i * 4 + 1]) + Int(dark.pixels[i * 4 + 2])
            let b = Int(floored.pixels[i * 4]) + Int(floored.pixels[i * 4 + 1]) + Int(floored.pixels[i * 4 + 2])
            if a > 240 { brightDark += 1 }
            if b > 240 { brightFloored += 1 }
            if b > a + 30 && b < 120 { raisedFill += 1 }
        }
        XCTAssertEqual(brightDark, 0, "without a floor the strokes vanish at night")
        XCTAssertGreaterThan(brightFloored, 200, "the floor keeps strokes in their own colour")
        XCTAssertLessThan(raisedFill, brightFloored / 4, "the fill between strokes stays dark: no glow")
    }

    func testLiveGlyphsReRollOverTimeAndWithMotion() throws {
        XCTAssertNoThrow(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#fff\", live: true)) GlyphGrass(area: [4, 4], live: [\"rate\": 2, \"wind\": 1]) }.frame(height: 100)"))
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#fff\", live: [\"speed\": 1])) }.frame(height: 100)"))
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.box).material(.glyphs(\"#fff\", live: [\"rate\": 50])) }.frame(height: 100)"))
        XCTAssertEqual(GlyphMaterial3D(LoomRecord(["live": .bool(true)])).gpu.live, F4(0.15, 1, 1, 1))
        XCTAssertEqual(GlyphMaterial3D(LoomRecord([:])).gpu.live.w, 0, "live is off by default")
        func frame(_ material: String, at time: Double) throws -> [UInt8]? {
            try Ascii3DTests.render(Self.box(at: 0, material: material), size: CGSize(width: 240, height: 180), time: time)?.pixels
        }
        let still = ".glyphs(\"#d0b080\", alphabet: \"stone\", scale: 3)"
        let alive = ".glyphs(\"#d0b080\", alphabet: \"stone\", scale: 3, live: [\"rate\": 3, \"motion\": 0, \"wind\": 0])"
        guard let a0 = try frame(still, at: 0), let a1 = try frame(still, at: 2.5), let b0 = try frame(alive, at: 0), let b1 = try frame(alive, at: 2.5) else { throw XCTSkip("Metal unavailable") }
        func changed(_ x: [UInt8], _ y: [UInt8]) -> Int {
            stride(from: 0, to: x.count, by: 4).filter { (pixel: Int) -> Bool in
                let red: Int = abs(Int(x[pixel]) - Int(y[pixel]))
                let green: Int = abs(Int(x[pixel + 1]) - Int(y[pixel + 1]))
                return red + green > 60
            }.count
        }
        XCTAssertEqual(changed(a0, a1), 0, "without live the glyphs never change")
        XCTAssertGreaterThan(changed(b0, b1), 200, "live cells re-roll their glyphs over time")
        XCTAssertLessThan(changed(b0, b1), b0.count / 4 / 3, "only the strokes change, the box stays put")

        let (view, p) = try SwayTests().scene("""
            Mesh(.box).position([x, 0.5, 0]).material(.glyphs("#ffffff", live: ["rate": 0, "motion": 2])).id("runner")
            Mesh(.box).position([0, 0.5, -3]).material(.glyphs("#ffffff", live: ["rate": 0.5])).id("idle")
        """, states: "state x = 0.0")
        let runner = try XCTUnwrap(p.scene.node("runner"))
        for k in 1...20 {
            view.runtime.set("x", .double(Double(k) * 0.05))
            view.updateNow()
            p.tick(1 / 60)
        }
        XCTAssertGreaterThan(runner.liveSpeed, 1.5, "a moving node reads its speed")
        let params = SceneRenderer.surfaceParams(runner, material: 3, roughness: 0, metalness: 0)
        XCTAssertGreaterThan(runner.livePhase, 0.2, "travelled distance accumulates as a motion phase")
        XCTAssertEqual((params >> 16) & 255, UInt32(Int(runner.livePhase * 8)), "the phase reaches the shader")
        XCTAssertTrue(p.scene.shimmering, "an idle rate keeps the clock")
        XCTAssertTrue(p.wantsClock)
        let (_, calm) = try SwayTests().scene("Mesh(.box).material(.glyphs(\"#fff\", live: [\"rate\": 0, \"motion\": 1]))")
        calm.scene.rebuildBatches()
        XCTAssertFalse(calm.scene.shimmering, "motion-only glyphs don't keep the clock at rest")
    }

    func testLiveGlyphsStayCalmLateAndFollowLightChanges() throws {
        XCTAssertNoThrow(try LoomCompiler.compile("Scene3D(background: \"#000\") { Mesh(.plane).material(.water(\"#102030\", live: [\"rate\": 1])) Mesh(.box).material(.glyphs(\"#fff\", live: [\"light\": 2])) }.frame(height: 100)"))
        func frame(_ live: String, at time: Double, light: String = "[-0.4, -1, -0.6]") throws -> [UInt8]? {
            let source = """
            Scene3D(camera: .perspective(fov: 30, position: [2.2, 2.4, 4.2], target: [0, 0.6, 0]), background: "#000000", shadows: false) {
                Light(.ambient, intensity: 0.5)
                Light(.directional, intensity: 0.9, direction: \(light))
                Mesh(.box).size([1.6, 1.2, 1.6]).position([0, 0.6, 0]).material(.glyphs("#d0b080", alphabet: "stone", scale: 3, live: \(live)))
            }.frame(width: 240, height: 180)
            """
            return try Ascii3DTests.render(source, size: CGSize(width: 240, height: 180), time: time)?.pixels
        }
        func changed(_ x: [UInt8], _ y: [UInt8]) -> Int {
            stride(from: 0, to: x.count, by: 4).filter { (pixel: Int) -> Bool in
                let red: Int = abs(Int(x[pixel]) - Int(y[pixel]))
                let green: Int = abs(Int(x[pixel + 1]) - Int(y[pixel + 1]))
                return red + green > 60
            }.count
        }
        let windy = "[\"rate\": 0, \"motion\": 0, \"wind\": 3]"
        guard let a = try frame(windy, at: 3600), let b = try frame(windy, at: 3600 + 1.0 / 60) else { throw XCTSkip("Metal unavailable") }
        let covered = stride(from: 0, to: a.count, by: 4).filter { (pixel: Int) -> Bool in
            let sum: Int = Int(a[pixel]) + Int(a[pixel + 1]) + Int(a[pixel + 2])
            return sum > 30
        }.count
        XCTAssertLessThan(changed(a, b), covered / 12, "an hour in, wind-driven cells still change only a few per frame")
        let lit = "[\"rate\": 0, \"motion\": 0, \"wind\": 0, \"light\": 3]"
        guard let c = try frame(lit, at: 5), let d = try frame(lit, at: 9), let e = try frame(lit, at: 5, light: "[-0.9, -0.6, -0.2]") else { throw XCTSkip("Metal unavailable") }
        let lightOnly = changed(c, e), timeOnly = changed(c, d)
        XCTAssertEqual(timeOnly, 0, "with steady light nothing re-rolls")
        XCTAssertGreaterThan(lightOnly, 100, "a moving sun re-rolls cells whose lighting changed")
    }

    static func box(at x: Double, material: String) -> String {
        """
        Scene3D(camera: .perspective(fov: 30, position: [\(x + 2.2), 2.4, 4.2], target: [\(x), 0.6, 0]), background: "#000000", shadows: false) {
            Light(.ambient, intensity: 0.5)
            Light(.directional, intensity: 0.9, direction: [-0.4, -1, -0.6], shadow: false)
            Mesh(.box).size([1.6, 1.2, 1.6]).position([\(x), 0.6, 0]).material(\(material))
        }.frame(width: 240, height: 180)
        """
    }

    func testGlyphMaterialDrawsDarkCellsWithBrightStrokesFixedToTheObject() throws {
        guard let lambert = try Ascii3DTests.render(Self.box(at: 0, material: ".lambert(\"#d0b080\")"), size: CGSize(width: 240, height: 180)),
              let glyphs = try Ascii3DTests.render(Self.box(at: 0, material: ".glyphs(\"#d0b080\", alphabet: \"stone\", scale: 3)"), size: CGSize(width: 240, height: 180)),
              let moved = try Ascii3DTests.render(Self.box(at: 7.3, material: ".glyphs(\"#d0b080\", alphabet: \"stone\", scale: 3)"), size: CGSize(width: 240, height: 180)) else {
            throw XCTSkip("Metal unavailable")
        }
        func luma(_ p: [UInt8], _ i: Int) -> Int { Int(p[i * 4]) + Int(p[i * 4 + 1]) + Int(p[i * 4 + 2]) }
        let count = lambert.width * lambert.height
        var covered = 0, lambertSum = 0, glyphSum = 0, bright = 0, dark = 0, differing = 0
        for i in 0..<count where luma(lambert.pixels, i) > 30 {
            covered += 1
            lambertSum += luma(lambert.pixels, i)
            let g = luma(glyphs.pixels, i)
            glyphSum += g
            if g > luma(lambert.pixels, i) * 11 / 10 { bright += 1 }
            if g * 4 < luma(lambert.pixels, i) { dark += 1 }
            if abs(g - luma(moved.pixels, i)) > 24 { differing += 1 }
        }
        XCTAssertGreaterThan(covered, count / 6)
        XCTAssertLessThan(glyphSum, lambertSum * 3 / 4, "cells between strokes keep only the small fill")
        XCTAssertGreaterThan(bright, covered / 40, "strokes are brighter than plain shading")
        XCTAssertGreaterThan(dark, covered / 3)
        XCTAssertLessThan(differing, covered / 50, "moving the box and the camera together keeps every glyph in place")
    }

    func testGrassAndGlyphTerrainDraw() throws {
        let source = """
        Scene3D(camera: .perspective(fov: 40, position: [0, 6, 9], target: [0, 0, 0]), background: "#000000", shadows: false) {
            Light(.ambient, intensity: 0.6)
            Light(.directional, intensity: 0.8, direction: [-0.3, -1, -0.4])
            GlyphGrass(area: [14, 14], density: 30, colors: ["#30ff60"], height: 0.5, patches: 0, sway: 0, holes: [[0, 0, 3.5]])
        }.frame(width: 240, height: 180)
        """
        guard let frame = try Ascii3DTests.render(source, size: CGSize(width: 240, height: 180)) else { throw XCTSkip("Metal unavailable") }
        func green(_ x: Int, _ y: Int, _ r: Int) -> Int {
            var n = 0
            guard x >= r, y >= r, x + r <= frame.width, y + r <= frame.height else { XCTFail("\(x), \(y) is outside the frame"); return 0 }
            for yy in (y - r)..<(y + r) {
                for xx in (x - r)..<(x + r) {
                    let i = (yy * frame.width + xx) * 4
                    if Int(frame.pixels[i + 1]) > Int(frame.pixels[i + 2]) + 40 && frame.pixels[i + 1] > 60 { n += 1 }
                }
            }
            return n
        }
        let centre = frame.plugin.viewProj * F4(0, 0, 0, 1)
        let cx = Int((centre.x / centre.w + 1) / 2 * Float(frame.width)), cy = Int((1 - centre.y / centre.w) / 2 * Float(frame.height))
        let near = frame.plugin.viewProj * F4(0, 0, -5.5, 1)
        let nx = Int((near.x / near.w + 1) / 2 * Float(frame.width)), ny = Int((1 - near.y / near.w) / 2 * Float(frame.height))
        XCTAssertGreaterThan(green(nx, ny, 20), 120, "the field is drawn")
        XCTAssertLessThan(green(cx, cy + 10, 12), 10, "the hole stays clear")
        XCTAssertEqual(frame.plugin.scene.swayingGrass, false)
        let terrain = """
        Scene3D(camera: .perspective(fov: 40, position: [0, 9, 12], target: [0, 0, 0]), background: "#000000", shadows: false) {
            Light(.ambient, intensity: 0.5)
            Light(.directional, intensity: 0.9, direction: [-0.3, -1, -0.4])
            Terrain(size: [16, 16], cell: 1, height: .noise(seed: 3, amplitude: 1.5, scale: 6, octaves: 2)).material(.glyphs("#c0a070", alphabet: "soil", scale: 2))
        }.frame(width: 240, height: 180)
        """
        guard let ground = try Ascii3DTests.render(terrain, size: CGSize(width: 240, height: 180)) else { throw XCTSkip("Metal unavailable") }
        var lit = 0, ink = 0
        for i in 0..<(ground.width * ground.height) {
            let l = Int(ground.pixels[i * 4]) + Int(ground.pixels[i * 4 + 1]) + Int(ground.pixels[i * 4 + 2])
            if l > 12 { lit += 1 }
            if l > 200 { ink += 1 }
        }
        XCTAssertGreaterThan(lit, ground.width * ground.height / 4)
        XCTAssertGreaterThan(ink, lit / 60, "terrain shows glyph strokes")
        XCTAssertLessThan(ink, lit / 2)
    }
}
