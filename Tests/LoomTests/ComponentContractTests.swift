import XCTest
import LoomCore
@testable import LoomCompiler

final class ComponentContractTests: XCTestCase {
    private let pill = """
    component Pill(title, tint = "accent") {
        Button { Text(title).color(tint) }.onTap { emit("pick", title) }.id("pill").accessibility(title, role: "button")
    }
    """

    private func contract(version: Int = 1, protected: Bool = false) -> LoomComponentContract {
        LoomComponentContract(name: "Pill", family: "test", version: version, summary: "A pill", parameters: ["title", "tint"],
                              events: ["pick": [1]], ids: ["pill"], roles: ["button"], protected: protected, sample: "title: \"Hi\"")
    }

    private func compose(_ layers: [LoomSkinLayer], protected: Bool = false, version: Int = 1) -> LoomSkinComposition {
        LoomSkinComposer.compose(prelude: pill, protectedPrelude: pill, contracts: ["Pill": contract(version: version, protected: protected)],
                                 definition: { $0 == "Pill" ? self.pill : nil }, layers: layers, legacy: { _, _ in "" })
    }

    private func layer(_ id: String, _ body: String, official: Bool = false, version: Int = 1) -> LoomSkinLayer {
        LoomSkinLayer(id: id, official: official, components: ["Pill": "component Pill(title, tint = \"accent\") {\n" + body + "\n}"], versions: ["Pill": version])
    }

    func testAnImplementationKeepingTheContractReplacesTheBuiltIn() throws {
        let result = compose([layer("desk", #"Button { Text(title).font(size: 14, weight: "bold") }.onTap { emit("pick", title) }.id("pill").accessibility(title, role: "button")"#)])
        XCTAssertEqual(result.failures, [:])
        XCTAssertEqual(result.implementations, ["Pill": "desk"])
        XCTAssertNil(result.protectedPrelude)
        let document = try LoomCompiler.compile("Pill(title: \"Go\")", prelude: LoomCompiler.PreparedPrelude(result.prelude), libraries: LoomLibraries(), trust: .user)
        XCTAssertNil(contract().violation(in: document))
    }

    func testChangedParametersAnExtraEventOrALostIdFallBackToTheBuiltIn() {
        let renamed = LoomSkinLayer(id: "desk", official: false, components: ["Pill": "component Pill(label, tint = \"accent\") { Text(label) }"], versions: ["Pill": 1])
        XCTAssertNotNil(compose([renamed]).failures["component.Pill"])
        let extraEvent = compose([layer("desk", #"Button { Text(title) }.onTap { emit("steal", title) }.id("pill").accessibility(title, role: "button")"#)])
        XCTAssertTrue(extraEvent.failures["component.Pill"]?.contains("steal") == true)
        XCTAssertEqual(extraEvent.prelude, pill)
        let lostId = compose([layer("desk", #"Button { Text(title) }.onTap { emit("pick", title) }.accessibility(title, role: "button")"#)])
        XCTAssertTrue(lostId.failures["component.Pill"]?.contains("element id pill") == true)
        let lostRole = compose([layer("desk", #"Button { Text(title) }.onTap { emit("pick", title) }.id("pill")"#)])
        XCTAssertTrue(lostRole.failures["component.Pill"]?.contains("accessibility role button") == true)
    }

    func testAWrongContractVersionOrAStateSlotIsRefused() {
        XCTAssertTrue(compose([layer("desk", "Text(title)", version: 2)]).failures["component.Pill"]?.contains("version 2") == true)
        let stateful = LoomSkinLayer(id: "desk", official: false, components: ["Pill": "component Pill(title, tint = \"accent\") { Text(title) }\nstate x = 1"], versions: ["Pill": 1])
        XCTAssertNotNil(compose([stateful]).failures["component.Pill"])
    }

    func testAnIfAtTheRootIsRefusedWhenTheBuiltInHasOneRootView() {
        let branching = compose([layer("desk", #"if title == "" { Text("x") } else { Text(title) }"#)])
        XCTAssertTrue(branching.failures["component.Pill"]?.contains("one root view") == true)
        XCTAssertNotNil(compose([layer("desk", "Group { BuiltIn() }")]).failures["component.Pill"])
    }

    func testInheritedRootKeepsSkinAndCallerModifiersOnTheButton() throws {
        let result = compose([layer("base", "BuiltIn()"), layer("child", "BuiltIn().opacity(0.3)")])
        XCTAssertEqual(result.failures, [:])
        let document = try LoomCompiler.compile(#"Pill(title: "Go").offset(x: 7, y: 3).id("apply")"#,
                                                prelude: LoomCompiler.PreparedPrelude(result.prelude), libraries: LoomLibraries(), trust: .user)
        let root = document.nodes[Int(document.root)]
        XCTAssertEqual(root.kind, .button)
        XCTAssertEqual(root.props.first { $0.key == .opacity }?.value, .constant(.double(0.3)))
        XCTAssertEqual(root.props.first { $0.key == .id }?.value, .constant("apply"))
        XCTAssertTrue(root.props.contains { $0.key == .offsetX })
        XCTAssertTrue(root.props.contains { $0.key == .offsetY })
    }

    func testBuiltInExpandsToTheNextImplementationDownTheChain() throws {
        let base = layer("base", #"VStack { BuiltIn() }"#, official: true)
        let child = layer("child", #"ZStack { BuiltIn() }"#)
        let result = compose([base, child])
        XCTAssertEqual(result.failures, [:])
        XCTAssertEqual(result.implementations, ["Pill": "child"])
        XCTAssertEqual(result.probes, 2)
        XCTAssertEqual(result.preludeParses, 1, "each probe appends to the prelude parsed once")
        let unchecked = LoomSkinComposer.compose(prelude: pill, protectedPrelude: pill, contracts: ["Pill": contract()], definition: { $0 == "Pill" ? self.pill : nil },
                                                 layers: [base, child], checksOfficialLayers: false, legacy: { _, _ in "" })
        XCTAssertEqual(unchecked.probes, 1, "an official layer the packer already checked is not probed again")
        let outer = try XCTUnwrap(result.prelude.range(of: "ZStack { Group {"))
        let inner = try XCTUnwrap(result.prelude.range(of: "VStack { Group {", range: outer.upperBound..<result.prelude.endIndex))
        XCTAssertNotNil(result.prelude.range(of: "emit(\"pick\", title)", range: inner.upperBound..<result.prelude.endIndex))
        let source = #"Text("🌟 BuiltIn()") BuiltIn ( ) // BuiltIn()"#
        var lexer = Lexer(source)
        XCTAssertEqual(try LoomComponentContracts.builtInCalls(lexer.tokens(), in: source).map { String(source[$0]) }, ["BuiltIn ( )"])
        let thrice = compose([layer("desk", "VStack { BuiltIn()\nBuiltIn()\nBuiltIn() }")])
        XCTAssertNotNil(thrice.failures["component.Pill"])
    }

    func testProtectedContractsTakeOnlyOfficialLayersAndReachTheProtectedPrelude() {
        let body = #"Button { Text(title).font(size: 14, weight: "bold") }.onTap { emit("pick", title) }.id("pill").accessibility(title, role: "button")"#
        let community = compose([layer("user", body)], protected: true)
        XCTAssertTrue(community.failures["component.Pill"]?.contains("official") == true)
        XCTAssertNil(community.protectedPrelude)
        XCTAssertEqual(community.prelude, pill)
        let official = compose([layer("desk", body, official: true), layer("user", "Text(title)")], protected: true)
        XCTAssertEqual(official.implementations, ["Pill": "desk"])
        XCTAssertNotNil(official.failures["component.Pill"])
        XCTAssertNotNil(official.protectedPrelude)
        XCTAssertTrue(official.protectedPrelude?.contains("weight: \"bold\"") == true)
    }

    func testProbeSuppliesOnlyTheTextBindingsInTheSample() throws {
        let prelude = try LoomCompiler.PreparedPrelude(#"component Field(text, copy, hint) { VStack { SearchField(hint, text: text).id("search"); TextField(hint, text: copy) } }"#)
        var field = LoomComponentContract(name: "Field", family: "test", version: 1, summary: "Search", parameters: ["text", "copy", "hint"],
            events: [:], ids: ["search"], roles: [], sample: #"text: $query, copy: $query, hint: "$price""#)
        try LoomComponentContracts.check(field, prelude: prelude)
        field.sample = #"text: $query, copy: $draft, hint: "$price""#
        try LoomComponentContracts.check(field, prelude: prelude)
        field.ids = ["missing"]
        XCTAssertThrowsError(try LoomComponentContracts.check(field, prelude: prelude))
        field.ids = []
        field.sample = #"text: $query, copy: "", hint: "$price""#
        XCTAssertThrowsError(try LoomComponentContracts.check(field, prelude: prelude))
    }

    func testScreenContractsCompareOnlyTheEventsTheHostSees() throws {
        func screen(_ body: String) throws -> LoomScreenContract {
            try LoomScreenContract(LoomCompiler.compile("on dismiss() { }\n" + body, libraries: LoomLibraries(), trust: .user))
        }
        let primary = #"Button { Text("A") }.onTap { emit("primary") }"#
        let handled = try screen(primary)
        XCTAssertTrue(try handled.accepts(screen(#"VStack { \#(primary) Button { Text("Cancel") }.onTap { emit("dismiss") } }"#)))
        XCTAssertFalse(try handled.accepts(screen(#"Button { Text("A") }.onTap { emit("primary"); emit("other") }"#)))
    }

    func testFieldModifiersAtACallReachTheOnlyFieldWhenTheRootIsChrome() throws {
        let prelude = try LoomCompiler.PreparedPrelude("""
        component Framed(text) { ZStack(alignment: .leading) { Text("Search").opacity(0.5)
            SearchField("", text: text).padding(leading: 30) }.frame(minHeight: 30) }
        component Bare(text) { SearchField("", text: text) }
        component Twin(text) { VStack { SearchField("", text: text)
            SearchField("", text: text) } }
        """)
        func compiled(_ call: String) throws -> Document {
            try LoomCompiler.compile("state q = \"\"\nstate seen = \"\"\n" + call, prelude: prelude, libraries: LoomLibraries(), trust: .user)
        }
        func node(_ document: Document, _ kind: NodeKind) -> Node? { document.nodes.first { $0.kind == kind } }
        let framed = try compiled(#"Framed(text: $q).frame(height: 30).fillWidth().id("search").onChange { seen = newValue }.onFocus { seen = "focus" }"#)
        let field = try XCTUnwrap(node(framed, .searchField))
        let chrome = try XCTUnwrap(node(framed, .zstack))
        XCTAssertEqual(field.prop(.id), .constant("search"))
        XCTAssertNotNil(field.prop(.onChange))
        XCTAssertNotNil(field.prop(.onFocus))
        XCTAssertNil(chrome.prop(.id))
        XCTAssertNil(chrome.prop(.onChange))
        XCTAssertNotNil(chrome.prop(.height))
        let bare = try XCTUnwrap(node(try compiled(#"Bare(text: $q).frame(height: 30).id("search").onChange { seen = newValue }"#), .searchField))
        XCTAssertEqual(bare.prop(.id), .constant("search"))
        XCTAssertNotNil(bare.prop(.height))
        let plain = try compiled(#"Framed(text: $q).id("search")"#)
        XCTAssertEqual(node(plain, .zstack)?.prop(.id), .constant("search"), "without field events the id stays on the root")
        let twin = try compiled(#"Twin(text: $q).id("pair").onChange { seen = newValue }"#)
        XCTAssertEqual(node(twin, .vstack)?.prop(.id), .constant("pair"), "two fields keep the modifiers on the root")
    }

    func testBuiltInIgnoresBracesInCommentsAroundBaseComponent() throws {
        let baseSource = """
        // header { "ignored"
        /* block { */
        component Pill(
            // (unmatched in comment
            title,
            tint = "accent"
        ) {
            Button { Text(title).color(tint) }.onTap { emit("pick", title) }.id("pill").accessibility(title, role: "button")
        } // trailer }
        """
        let base = LoomSkinLayer(id: "base", official: false, components: ["Pill": baseSource], versions: ["Pill": 1])
        let child = layer("child", "BuiltIn().opacity(0.5)")
        let result = compose([base, child])
        XCTAssertEqual(result.failures, [:])
        XCTAssertEqual(result.implementations, ["Pill": "child"])
        let document = try LoomCompiler.compile(#"Pill(title: "Go")"#, prelude: LoomCompiler.PreparedPrelude(result.prelude), libraries: LoomLibraries(), trust: .user)
        let root = document.nodes[Int(document.root)]
        XCTAssertEqual(root.kind, .button)
        XCTAssertEqual(root.props.first { $0.key == .opacity }?.value, .constant(.double(0.5)))
        let extracted = try XCTUnwrap(LoomComponentContracts.body(of: baseSource))
        XCTAssertFalse(extracted.contains("header"))
        XCTAssertFalse(extracted.contains("trailer"))
    }
}
