import LoomCore
import XCTest
@testable import LoomCompiler

final class EffectOptionLintTests: XCTestCase {
    private func warnings(_ modifiers: String) throws -> [CompileError] {
        var found: [CompileError] = []
        _ = try LoomCompiler.compile("Rect()\n    " + modifiers, warnings: { found.append($0) })
        return found
    }

    func testMisspelledOptionsAreReported() throws {
        let cases = [
            (".shadow(colour: \"black\", radius: 4)", 13, ".shadow has no colour:, so this argument does nothing (did you mean color:?)"),
            (".animation(duratin: 0.3)", 16, ".animation has no duratin:, so this argument does nothing (did you mean duration:?)"),
            (".keyframes(opacity: [0, 1], duration: 1, repeats: true)", 46, ".keyframes has no repeats:, so this argument does nothing (did you mean repeat:?)"),
            (".glass(raduis: 20)", 12, ".glass has no raduis:, so this argument does nothing (did you mean radius:?)"),
            (".gradient(colors: [\"red\", \"blue\"], angel: 90)", 40, ".gradient has no angel:, so this argument does nothing (did you mean angle:?)"),
            (".rotation3D(30, around: \"x\")", 21, ".rotation3D has no around:, so this argument does nothing (`loomc docs rotation3D` lists the options)"),
        ]
        for (modifier, column, message) in cases {
            let found = try warnings(modifier)
            XCTAssertEqual(found.map(\.description), ["2:\(column): \(message)"], modifier)
            XCTAssertTrue(found.allSatisfy(\.strict), modifier)
        }
    }

    func testAnUnknownModifierWithPropertyLabelsIsReported() throws {
        XCTAssertEqual(try warnings(".dropShadow(color: \"black\", radius: 4)").map(\.description), ["2:6: unknown modifier .dropShadow (did you mean .shadow?); its labels set properties of the view itself"])
        XCTAssertEqual(try warnings(".hover(background: \"track\")").map(\.description), ["2:6: unknown modifier .hover (did you mean .hoverColor, .hoverImage, .hoverTint?); its labels set properties of the view itself"])
        XCTAssertEqual(try warnings(".box(width: 20)").map(\.description), ["2:6: unknown modifier .box; its labels set properties of the view itself"])
    }

    func testMisspelledSceneOptionsAreReported() throws {
        var found: [CompileError] = []
        _ = try LoomCompiler.compile("Scene3D(camer: .perspective(fov: 40)) { Mesh(.box) }", warnings: { found.append($0) })
        XCTAssertEqual(found.map(\.description), ["1:9: Scene3D has no camer:, so this argument does nothing (did you mean camera:?)"])
        found = []
        _ = try LoomCompiler.compile("Scene3D(\n    camera: .perspective(fow: 40, position: [0, 2, 5])\n) { Mesh(.box) }", warnings: { found.append($0) })
        XCTAssertEqual(found.map(\.description), ["2:5: the camera .perspective has no fow:, so this argument does nothing (did you mean fov:?)"])
        found = []
        for camera in [".perspective(50, position: [0, 2, 5], target: [0, 0, 0])", ".ortho(size: 9, position: [6, 4, 12], target: [0, 0, 0])", ".follow(\"hero\", offset: [0, 5, 5])"] {
            _ = try LoomCompiler.compile("Scene3D(camera: \(camera)) { Mesh(.box) }", warnings: { found.append($0) })
        }
        _ = try LoomCompiler.compile("Scene3D(perspective: 800) { Rect() }", warnings: { found.append($0) })
        XCTAssertEqual(found.map(\.message), [])
    }

    func testDocumentedOptionsAreKnown() throws {
        for modifier in [
            ".shadow(color: \"black\", radius: 4, x: 0, y: 1, opacity: 0.3, path: false)",
            ".animation(duration: 0.3, curve: \"easeInOut\", delay: 0.1)",
            ".animation(mass: 1, stiffness: 300, damping: 30, springDuration: 0.5, duration: 0.4)",
            ".animation(spring: 0.4, bounce: 0.2, appear: \"fade\")",
            ".colorAnimation(duration: 0.2, curve: \"linear\")",
            ".keyframes(maskWidth: [1, 2], maskCurve: \"continuous\", opacity: [0, 1], opacityCurve: \"easeIn\", foreground: [\"red\", \"blue\"], colorCurve: \"linear\", times: [0, 1], duration: 1, since: 0, settle: 0.2)",
            ".gradient(type: \"radial\", colors: [\"red\", \"blue\"], stops: [0, 1], start: [0, 0], end: [1, 1])",
            ".glass(radius: 20, tint: \"accent\", tintAlpha: 0.9, appearance: \"dark\", interactive: true, border: true, shadow: false)",
            ".backdrop(material: \"menu\", blur: 20, saturation: 1.8)",
            ".rotation3D(30, axis: \"x\", perspective: 800)",
            ".frame(width: 20, height: 20, alignment: .leading)",
        ] {
            XCTAssertEqual(try warnings(modifier).map(\.message), [], modifier)
        }
    }
}
