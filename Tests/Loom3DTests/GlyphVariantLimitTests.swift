import AppKit
import XCTest
@testable import Loom3D
import LoomCompiler
import LoomCore
import LoomModelPayload
import LoomUI

final class GlyphVariantLimitTests: XCTestCase {
    override func setUp() {
        super.setUp()
        Loom3D.install()
    }

    static func manyMaterials(_ count: Int) -> ModelPreviewPayload {
        var meshes: [ModelPreviewPayload.Mesh] = [], materials: [ModelPreviewPayload.Material] = []
        for k in 0..<count {
            let x = Float(k % 6) * 1.2, z = Float(k / 6) * 1.2
            let mesh = ModelPreviewPayload.Mesh(positions: [x, 0, z, x + 1, 0, z, x + 1, 0, z + 1, x, 0, z + 1], normals: [0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0], texcoords: [], indices: [0, 2, 1, 0, 3, 2], material: Int32(k))
            meshes.append(mesh)
            var material = ModelPreviewPayload.Material(color: SIMD4(1, 1, 1, 1), metalness: 0, roughness: 1, texture: -1, lighting: .lambert, isDoubleSided: true)
            material.name = String(format: "Part%02d.001", k)
            materials.append(material)
        }
        return ModelPreviewPayload(meshes: meshes, materials: materials, textures: [], skeleton: nil, animations: [])
    }

    func testAlphabetsMapsUpTo32MaterialsAndRejectsMore() throws {
        ModelLibrary.register(name: "many.glb", payload: try ModelPreviewPayload.decode(Self.manyMaterials(20).encoded(), limits: .standard))
        let entries = (0..<20).map { String(format: "\"part%02d\": [\"alphabet\": \"%@\", \"cutout\": 0.%d]", $0, String(repeating: "#", count: $0 % 8 + 1), $0 % 9 + 1) }
        let doc = try LoomCompiler.compile("""
        state map = [\(entries.joined(separator: ", "))]
        Scene3D(background: "#000") {
            Model("many.glb").material(.glyphs("#ffffff", alphabets: map, alphabet: "stone")).id("m")
        }.frame(width: 200, height: 100)
        """)
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 200, height: 100), trust: .app)
        view.startSources()
        view.updateNow()
        let scene = try XCTUnwrap(view.plugin(LoomScenePlugin.self)).scene
        scene.rebuildBatches()
        let node = try XCTUnwrap(scene.node("m"))
        XCTAssertEqual(node.glyph?.variants.count, 20, "a map built in state keeps every material past 16")
        XCTAssertEqual(node.glyphMaterialSlots.count, 20)
        for k in 0..<20 {
            let slot = node.glyphMaterialSlots[k]
            XCTAssertNotEqual(slot, node.glyphIndex, "material \(k) has its own alphabet")
            XCTAssertEqual(scene.glyphTable[slot].countSparseInk.x, Float(k % 8 + 1))
            XCTAssertEqual(scene.glyphTable[slot].extra.x, Float(k % 9 + 1) / 10, accuracy: 1e-6, "material \(k) keeps its cutout")
        }
        let tooMany = (0..<33).map { "\"m\($0)\": \"#\"" }.joined(separator: ", ")
        XCTAssertThrowsError(try LoomCompiler.compile("Scene3D(background: \"#000\") { Model(\"many.glb\").material(.glyphs(\"#fff\", alphabets: [\(tooMany)])) }.frame(height: 100)")) { error in
            XCTAssertTrue("\(error)".contains("at most 32 materials, got 33"), "\(error)")
        }
    }

    func testScenesDrawMoreThan64DistinctGlyphMaterials() throws {
        let glyphs = Array("#@%&*+=-:;!?/\\|<>^~oOxX0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNPQRSTUVWYZ")
        func scene(_ boxes: Int) -> String {
            let decoys = (0..<boxes - 1).map { k in "Mesh(.box).position([\(40 + k * 2), 0, 0]).material(.glyphs(\"#ffffff\", alphabet: \"\(glyphs[k % glyphs.count])\(k)\", scale: 3))" }.joined(separator: "\n")
            return """
            Scene3D(camera: .perspective(fov: 30, position: [0, 3, 5], target: [0, 0, 0]), background: "#000000", shadows: false) {
                Light(.ambient, intensity: 1)
                \(decoys)
                Mesh(.box).size([2, 2, 2]).material(.glyphs("#ffffff", alphabet: ".", scale: 3, fill: 0, cutout: 0.5))
            }.frame(width: 200, height: 150)
            """
        }
        guard let alone = try Ascii3DTests.render(scene(1), size: CGSize(width: 200, height: 150)),
              let crowded = try Ascii3DTests.render(scene(100), size: CGSize(width: 200, height: 150)) else { throw XCTSkip("Metal unavailable") }
        XCTAssertEqual(crowded.plugin.scene.glyphTable.count, 100)
        func lit(_ f: (pixels: [UInt8], width: Int, height: Int, plugin: LoomScenePlugin, cpuMs: Double)) -> Int {
            (0..<(f.width * f.height)).filter { (pixel: Int) -> Bool in
                let start: Int = pixel * 4
                let sum: Int = Int(f.pixels[start]) + Int(f.pixels[start + 1]) + Int(f.pixels[start + 2])
                return sum > 200
            }.count
        }
        XCTAssertGreaterThan(lit(alone), 50)
        XCTAssertEqual(Double(lit(crowded)), Double(lit(alone)), accuracy: Double(lit(alone)) * 0.05, "the 100th glyph material draws with its own alphabet")
    }
}
