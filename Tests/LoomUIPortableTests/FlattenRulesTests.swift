import LoomCompiler
import LoomCore
@testable import LoomUI
import XCTest

final class FlattenRulesTests: XCTestCase {
    private func root<Result>(_ source: String, _ read: (Element) throws -> Result) throws -> Result {
        let runtime = LoomRuntime(document: try LoomCompiler.compile(source), trust: .app)
        return try withExtendedLifetime(runtime) { try read(XCTUnwrap(runtime.root)) }
    }

    private func check(_ sources: [String], _ expected: Bool, line: UInt = #line, _ rule: (Element) -> Bool) throws {
        for source in sources { XCTAssertEqual(try root(source, rule), expected, source, line: line) }
    }

    func testOnlyRowsWithoutLiveViewsAreOnePicture() throws {
        try check([
            #"HStack { Text("Title"); Spacer(); VStack { Image("star"); Rect(); Circle(); Divider() } }"#,
            #"HStack { for n in [1, 2] { Text("a") } }"#,
        ], true, Flattener.hasFlatKinds)
        try check([
            #"HStack { Text("a"); ScrollView { Text("b") } }"#,
            #"HStack { VStack { Toggle(value: false) } }"#,
            "state level = 0.5\nHStack { Slider(value: $level) }",
            "state tab = 0\nHStack { Segments(titles: [\"A\", \"B\"], binding: $tab) }",
            "HStack { StoryRing(count: 3, unseen: 1) }",
            "state rows = [1, 2]\nHStack { for row in rows { Text(\"a\") }.onMove { rows = rows } }",
        ], false, Flattener.hasFlatKinds)
    }

    func testATextBoxIsADrawnShapeAroundText() throws {
        let shape = #".background(.accent).cornerRadius(8, curve: "drawn")"#
        try check([
            #"HStack { Text("Badge") }"# + shape,
            #"HStack { if true { Text("a") }; for n in [1, 2] { Text("b") } }"# + shape,
        ], true, Flattener.isTextBox)
        try check([
            #"HStack { Text("Badge") }.background(.accent)"#,
            #"HStack { Text("Badge") }.background(.accent).cornerRadius(8)"#,
            #"HStack { Text("Badge") }.cornerRadius(8, curve: "drawn")"#,
            #"Text("Badge")"# + shape,
            "HStack { }" + shape,
            "HStack { Rect() }" + shape,
            #"HStack { VStack { Text("a") } }"# + shape,
            #"HStack { Text("a").opacity(0.5) }"# + shape,
            #"HStack { Text("Badge") }"# + shape + ".opacity(0.5)",
            #"HStack { Text("Badge") }"# + shape + ".border(.separator, 1)",
            #"HStack { Text("Badge") }"# + shape + ".border(bottom: 1)",
        ], false, Flattener.isTextBox)
    }

    func testEffectsAndMotionNeedALayer() throws {
        let ownLayer = { (e: Element) in Flattener.needsOwnLayer(e.style, isDrawnShape: false) }
        try check([
            "Rect()", "Rect().background(.accent)", "Rect().opacity(0.5)", "Rect().clip()", "Rect().border(.separator, 1)",
        ], false, ownLayer)
        try check([
            "Rect().blur(2)", "Rect().offset(x: 3)", "Rect().offset(y: 3)", "Rect().rotation(8)", "Rect().scale(2)", "Rect().scale(x: 0.5)",
            "Rect().scale(y: 0.5)", "Rect().zIndex(1)", "Rect().shadow()", "Rect().glassGroup(spacing: 8)", "Rect().pressScale(0.95)",
            "Rect().hoverColor(.highlight)", "Rect().ripple(.accent)", "Rect().animation(0.3)", #"Rect().transition("grow|shrink")"#,
            #"Rect().colorAnimation(duration: 0.3, curve: "easeInOut")"#, "Rect().keyframes(scale: [1, 0.5], duration: 1, repeat: true)",
            #"Text("a").contentTransition("textMorph")"#, #"Rect().flightTarget("send", hold: 0.2)"#,
        ], true, ownLayer)
    }

    func testADrawnShapeIsNoReasonForALayerOfItsOwn() throws {
        let shape = #"HStack { Text("Badge") }.background(.accent).cornerRadius(8, curve: "drawn")"#
        try root(shape) { box in
            XCTAssertTrue(Flattener.needsOwnLayer(box.style, isDrawnShape: false))
            XCTAssertFalse(Flattener.needsOwnLayer(box.style, isDrawnShape: true))
        }
        try root(shape + ".blur(2)") { XCTAssertTrue(Flattener.needsOwnLayer($0.style, isDrawnShape: true)) }
        try root(shape + ".zIndex(1)") { XCTAssertTrue(Flattener.needsOwnLayer($0.style, isDrawnShape: true)) }
    }

    func testAChildThatBlendsAsAGroupCannotBeDrawnPieceByPiece() throws {
        try check([
            #"HStack { Text("a") }"#, #"Text("a").opacity(0.5)"#, "Rect().opacity(0.5)", #"Image("star").opacity(0.5)"#, #"Image("star").background(.accent)"#,
            #"Text("a").opacity(0.5).background(.accent)"#, "Rect().opacity(0.5).border(.separator, 1)",
        ], false, Flattener.blendsAsGroup)
        try check([
            #"HStack { Text("a") }.opacity(0.5)"#, #"HStack { Text("a") }.clip()"#,
            #"Image("star").opacity(0.5).background(.accent)"#, #"Image("star").opacity(0.5).border(.separator, 1)"#,
        ], true, Flattener.blendsAsGroup)
    }
}
