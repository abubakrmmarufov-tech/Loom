import XCTest
import LoomCore
@testable import LoomCompiler

final class CompilerSymbolScanTests: XCTestCase {

    func testHoverAndDefinitionFollowShadowedBindings() throws {
        let source = """
        state title: int = 1
        component Badge(title: string) {
            VStack {
                Text(title + "/before")
                VStack {
                    let title =
                        title + "/initializer"
                    Text(title + "/inside")
                }
                Text(title + "/after")
            }
        }
        VStack {
            Badge(title: "parameter")
            VStack {
                let title = title + 1
                Text(title)
            }
            Text(str(title))
        }
        """
        let symbols = DocumentSymbols.scan(source)
        XCTAssertEqual(symbols.locals.map(\.name), ["title", "title", "title"])
        let text = source as NSString
        let data = LoomCompletionData()
        let identifierLength = "title".utf16.count
        let nestedDeclaration = "title =\n"
        for (reference, declaration, signature) in [
            (#"title + "/before""#, "title: string", "let title: string"),
            (#"title + "/initializer""#, "title: string", "let title: string"),
            (#"title + "/inside""#, nestedDeclaration, "let title"),
            (#"title + "/after""#, "title: string", "let title: string"),
            ("title + 1", "title: int", "state title: int"),
            ("title))", "title: int", "state title: int"),
        ] {
            let use = text.range(of: reference).location
            let definition = text.range(of: declaration).location
            let hover = try XCTUnwrap(LoomCompletion.documentation(source, at: use + 1, data: data), reference)
            XCTAssertEqual(hover.range, NSRange(location: use, length: identifierLength), reference)
            XCTAssertEqual(hover.doc.signature, signature, reference)
            XCTAssertEqual(hover.doc.sourceLocation, .document(NSRange(location: definition, length: identifierLength)), reference)
        }
    }

    func testHoverInIncompleteInitializerUsesOuterBinding() throws {
        let source = """
        state title: int = 1
        VStack {
            let title = title +
            ¿
        """
        let text = source as NSString
        let reference = text.range(of: "title +").location
        let declaration = text.range(of: "title: int").location
        let hover = try XCTUnwrap(LoomCompletion.documentation(source, at: reference + 1, data: LoomCompletionData()))
        XCTAssertEqual(hover.doc.signature, "state title: int")
        XCTAssertEqual(hover.doc.sourceLocation, .document(NSRange(location: declaration, length: "title".utf16.count)))
    }

    func testHoverIgnoresIdentifiersInComponentParameterDefaults() throws {
        let source = """
        state title: int = 1
        component Badge(label: int = max(0, title), suffix) {
            Text(str(title))
        }
        """
        let symbols = DocumentSymbols.scan(source)
        XCTAssertEqual(symbols.locals.map(\.name), ["label", "suffix"])
        let text = source as NSString
        let reference = text.range(of: "title))").location
        let declaration = text.range(of: "title: int").location
        let hover = try XCTUnwrap(LoomCompletion.documentation(source, at: reference + 1, data: LoomCompletionData()))
        XCTAssertEqual(hover.doc.signature, "state title: int")
        XCTAssertEqual(hover.doc.sourceLocation, .document(NSRange(location: declaration, length: "title".utf16.count)))
    }

    func testHoverInTypeAnnotationUsesTypeWithSameNamedLocal() throws {
        let source = """
        type Row { title: string }
        enum Style { compact, regular }
        state row: Row?
        VStack {
            let Row = 1
            let Style = 2
            let value: Row? = row
            let style: Style? = nil
            Text(str(Row))
        }
        """
        let text = source as NSString
        let data = LoomCompletionData()
        for (name, signature) in [("Row", "type Row { title: string }"), ("Style", "enum Style { compact, regular }")] {
            let reference = text.range(of: "\(name)? =", options: .backwards).location
            let declaration = text.range(of: "\(name) {").location
            let hover = try XCTUnwrap(LoomCompletion.documentation(source, at: reference + 1, data: data))
            XCTAssertEqual(hover.doc.signature, signature)
            XCTAssertEqual(hover.doc.sourceLocation, .document(NSRange(location: declaration, length: name.utf16.count)))
        }
        let valueReference = text.range(of: "Row))").location
        let localDeclaration = text.range(of: "Row =").location
        let valueHover = try XCTUnwrap(LoomCompletion.documentation(source, at: valueReference + 1, data: data))
        XCTAssertEqual(valueHover.doc.signature, "let Row")
        XCTAssertEqual(valueHover.doc.sourceLocation, .document(NSRange(location: localDeclaration, length: "Row".utf16.count)))
    }

    func testHoverFollowsActionVarAfterInitializer() throws {
        let source = """
        state total: int = 1
        on increment() {
            var total = total + 1
            emit("changed", total)
        }
        """
        let text = source as NSString
        let data = LoomCompletionData()
        for (reference, declaration) in [("total +", "total: int"), ("total)", "total =")] {
            let use = text.range(of: reference).location
            let definition = text.range(of: declaration).location
            let hover = try XCTUnwrap(LoomCompletion.documentation(source, at: use + 1, data: data))
            XCTAssertEqual(hover.doc.sourceLocation, .document(NSRange(location: definition, length: "total".utf16.count)))
        }
    }

    func testLocalVisibilityAcrossCompletedNestedSiblingAndOpenScopes() throws {
        let source = """
        state entries: [string] = ["A"]
        async func refresh(seed: int) {
            for entry, position in entries {
                let label = str(position)
                emit inside(label)
            }
            emit outside(seed)
        }
        VStack {
            let outer = "A"
            HStack {
                let inner = outer
                Text(insideView)
            }
            Text(afterSibling)
        }
        VStack {
            let unfinished = "B"
            Text(atEnd)
        """
        let symbols = DocumentSymbols.scan(source)
        let text = source as NSString
        func visible(_ marker: String) -> Set<String> {
            Set(symbols.localsInScope(at: text.range(of: marker).location).map(\.name))
        }
        XCTAssertEqual(visible("inside(label)"), ["seed", "entry", "position", "label"])
        XCTAssertEqual(visible("outside(seed)"), ["seed"])
        XCTAssertEqual(visible("insideView"), ["outer", "inner"])
        XCTAssertEqual(visible("afterSibling"), ["outer"])
        XCTAssertEqual(visible("atEnd"), ["unfinished"])
        XCTAssertEqual(try XCTUnwrap(symbols.locals.first { $0.name == "unfinished" }).scopeEnd, text.length)
    }

    func testPreludeEntriesScanTypedAndNestedDefaultParameters() {
        let source = """
        component Empty {
            Spacer()
        }

        component Card(
            title: string,
            counts: [string: int] = ["a": 1, "b": (2 + 3)],
            tags: [string]? = [fmt("x", "y"), "z"],
            flag: bool = false
        ) {
            VStack {
                Text(title)
                Text("1")
                Text("2")
                Text("3")
                Text("4")
                Text("5")
                Text("6")
                Text("7")
                Text("8")
                Text("9")
                Text("10")
                Text("11")
            }
        }
        """
        let entries = LoomDocCatalog.preludeEntries(from: source)
        XCTAssertEqual(entries.map(\.name), ["Empty", "Card"])
        XCTAssertTrue(entries[0].parameters.isEmpty)
        XCTAssertEqual(entries[0].signature, "Empty()")
        XCTAssertEqual(entries[0].insertTemplate, "Empty()")

        let params = entries[1].parameters
        XCTAssertEqual(params.count, 4)
        XCTAssertEqual(params[0].name, "title")
        XCTAssertEqual(params[0].type, "string")
        XCTAssertNil(params[0].defaultValue)
        XCTAssertFalse(params[0].optional)

        XCTAssertEqual(params[1].name, "counts")
        XCTAssertEqual(params[1].type, "[string: int]")
        XCTAssertEqual(params[1].defaultValue, "[\"a\": 1, \"b\": (2 + 3)]")
        XCTAssertTrue(params[1].optional)

        XCTAssertEqual(params[2].name, "tags")
        XCTAssertEqual(params[2].type, "[string]?")
        XCTAssertEqual(params[2].defaultValue, "[fmt(\"x\", \"y\"), \"z\"]")
        XCTAssertTrue(params[2].optional)

        XCTAssertEqual(params[3].name, "flag")
        XCTAssertEqual(params[3].type, "bool")
        XCTAssertEqual(params[3].defaultValue, "false")
        XCTAssertTrue(params[3].optional)

        if case let .prelude(symbol, _, snippet)? = entries[1].sourceLocation {
            XCTAssertEqual(symbol, "Card")
            XCTAssertTrue(snippet.hasSuffix("\n    …"))
        } else {
            XCTFail("expected prelude sourceLocation")
        }
    }

    func testDocumentSymbolsScanComponentsFunctionsTypesAndDeepestScope() {
        let source = """
        type Row {
            id: string,
            meta: [string: int]?
        }
        enum Status { idle, busy }
        state items: [Row] = []
        func helper(a: [string], b: int?) -> string {
            return "ok"
        }
        component Badge(label: string, config: [string: any] = ["n": fn(1, 2), "k": [3, 4]], active: bool = true) {
            VStack {
                Text(label).onTap {
                    let tapped = active
                }
            }
        }
        VStack {
            Badge(label: "hi")
        }
        """
        let symbols = DocumentSymbols.scan(source)

        XCTAssertEqual(symbols.types["Row"]?.fields.map(\.0), ["id", "meta"])
        XCTAssertEqual(symbols.types["Row"]?.fields.map(\.1), ["string", "[string: int]?"])
        XCTAssertEqual(symbols.enums["Status"]?.cases, ["idle", "busy"])
        XCTAssertEqual(symbols.functions.map(\.name), ["helper"])
        XCTAssertEqual(symbols.functions[0].params.map(\.type), ["[string]", "int?"])
        XCTAssertEqual(symbols.functions[0].returnType, "string")

        XCTAssertEqual(symbols.components.count, 1)
        let badge = symbols.components[0]
        XCTAssertEqual(badge.name, "Badge")
        XCTAssertEqual(badge.params.count, 3)
        XCTAssertEqual(badge.params[0].name, "label")
        XCTAssertEqual(badge.params[0].type, "string")
        XCTAssertNil(badge.params[0].defaultValue)
        XCTAssertEqual(badge.params[1].name, "config")
        XCTAssertEqual(badge.params[1].type, "[string: any]")
        XCTAssertEqual(badge.params[1].defaultValue, "[\"n\": fn(1, 2), \"k\": [3, 4]]")
        XCTAssertEqual(badge.params[2].name, "active")
        XCTAssertEqual(badge.params[2].type, "bool")
        XCTAssertEqual(badge.params[2].defaultValue, "true")

        let ns = source as NSString
        let actionOffset = ns.range(of: "let tapped").location
        let viewOffset = ns.range(of: "Text(label)").location
        XCTAssertEqual(symbols.scope(at: actionOffset), .action)
        XCTAssertEqual(symbols.scope(at: viewOffset), .view)
        XCTAssertEqual(symbols.scope(at: 0), .topLevel)

        let nestedScopes = """
        state x: string
        state y from store.
        VStack {
            Text {
                Span("hi")
            }
            Scene3D {
                Box()
            }
        }
        """
        let nestedSymbols = DocumentSymbols.scan(nestedScopes)
        let nestedNS = nestedScopes as NSString
        XCTAssertEqual(nestedSymbols.scope(at: nestedNS.range(of: "string").location + 3), .typeAnnotation)
        XCTAssertEqual(nestedSymbols.scope(at: nestedNS.range(of: "store.").location + 6), .source)
        XCTAssertEqual(nestedSymbols.scope(at: nestedNS.range(of: "Span").location), .textSpans)
        XCTAssertEqual(nestedSymbols.scope(at: nestedNS.range(of: "Box").location), .scene3D)
    }

    func testIncrementalCompletionTokensMatchFreshLexingThroughEdits() throws {
        let editedTails = [
            "    Text(val)\n}",
            "    Text(value)\n}",
            "    Text(value)",
            "    Text(value)\n}\n",
            "    Text(\"Café\")\n}",
            "    Text(\"Cafe\u{301}\")\n}",
            "    Text(\"Café 👩🏽‍💻\")\n}",
            "    Text(\"Café \\(value)\")\n}",
            "    Text(\"Café \\(value\")\n}",
            "    Text(\"Café \\(value)\")\n}",
            "    Text(\"\"\"\n    multi\n    line\n    \"\"\")\n}",
            "    Text(\"\"\"\n    multi\n    other\n    \"\"\")\n}",
            "    Text(\"\"\"\n    multi\n    other\n",
            "    /* closed\n    */ Text(value)\n}",
            "    /* open\n",
            "    /* open\n    still a comment\n    */ Text(value)\n}",
            "    Text(20%)\n}",
            "    Text(20% 3)\n}",
            "    Text(20%\n    3)\n}",
            "    Text(20%    3)\n}",
            "    Text(20%\n    3)\n}",
            "    § Text(value)\n}",
            "    Text(value)\n}"
        ]
        let prefix = "state value: string = \"👩🏽‍💻\"\n// change this comment\n" +
            String(repeating: "// an unchanged comment with no token\n", count: 18) + "VStack {\n"
        for lineEnding in ["\n", "\r\n"] {
            var sources = editedTails.map {
                (prefix + $0).replacingOccurrences(of: "\n", with: lineEnding)
            }
            let last = try XCTUnwrap(sources.last)
            let extended = last + lineEnding +
                String(repeating: "// added comment with no token" + lineEnding, count: 18)
            sources.append(extended + "Text(1)")
            sources.append(extended + "Text(2)")
            let editedPrefix = last.replacingOccurrences(of: "change this comment", with: "edited comment")
            sources.append(editedPrefix)
            sources.append(editedPrefix.replacingOccurrences(of: "state value", with: "state item"))
            var previousSource: String?
            var previous: CompletionTokenSnapshot?
            for source in sources {
                let updated = CompletionTokenSnapshot.scan(source, previousSource: previousSource, previous: previous)
                let fresh = DocumentSymbols.scan(source).tokens
                XCTAssertEqual(updated.tokens.count, fresh.count, source)
                for (token, expected) in zip(updated.tokens, fresh) {
                    XCTAssertEqual(token.kind, expected.kind, source)
                    XCTAssertEqual(token.loc.offset, expected.loc.offset, source)
                    XCTAssertEqual(token.loc.line, expected.loc.line, source)
                    XCTAssertEqual(token.loc.column, expected.loc.column, source)
                    XCTAssertEqual(token.end, expected.end, source)
                    XCTAssertEqual(token.contentLine, expected.contentLine, source)
                    XCTAssertEqual(token.interpolations.map(\.offset), expected.interpolations.map(\.offset), source)
                    XCTAssertEqual(token.interpolations.map(\.line), expected.interpolations.map(\.line), source)
                    XCTAssertEqual(token.interpolations.map(\.column), expected.interpolations.map(\.column), source)
                }
                previous = updated
                previousSource = source
            }
        }
    }

    func testIncrementalCompletionResultsMatchFreshSymbolScans() {
        let uncached = LoomCompletionData()
        var cached = LoomCompletionData()
        cached.enableDocumentSymbolCaching()
        let markedSources = [
            "state value: string = \"👩🏽‍💻\"\r\nVStack {\r\n    let pending = value\r\n    Text(§pen)\r\n}",
            "state value: string = \"👩🏽‍💻\"\r\nVStack {\r\n    let pending = value\r\n    Text(pe§n)\r\n}",
            "state value: string = \"👩🏽‍💻\"\r\nVStack {\r\n    let queued = value\r\n    Text(qu§e)\r\n}",
            "state value: string = \"👩🏽‍💻\"\r\nVStack {\r\n    let queued = value\r\n}\r\nText(qu§e)",
            "state value: string = \"👩🏽‍💻\"\r\nVStack {\r\n    let queued = value\r\n\r\nText(qu§e)"
        ]
        for markedSource in markedSources {
            let cursor = (markedSource as NSString).range(of: "§").location
            let source = markedSource.replacingOccurrences(of: "§", with: "")
            let fresh = LoomCompletion.complete(source, cursor: cursor, data: uncached)
            let updated = LoomCompletion.complete(source, cursor: cursor, data: cached)
            XCTAssertEqual(updated.range, fresh.range)
            XCTAssertEqual(updated.items, fresh.items)
        }
    }

    func testTypedMemberResultsStayInSyncWithTheSourceAndPrefix() {
        var cached = LoomCompletionData()
        cached.enableDocumentSymbolCaching()
        let fresh = LoomCompletionData()
        let base = """
        type Address { postalCode: string, phone: string, region: string }
        type Customer { address: Address }
        state customer: Customer = ["address": ["postalCode": "A", "phone": "B", "region": "C"]]
        Text(customer.address.
        """
        for (start, end) in [(base, ")"), (base, ""), (base.replacingOccurrences(of: "postalCode", with: "postcode"), ")"),
                             (base.replacingOccurrences(of: "customer.address", with: "customer[\"address\"]"), ")")] {
            for prefix in ["", "p", "po", "pos", "p", "r"] {
                let source = start + prefix + end
                let cursor = (start + prefix).utf16.count
                let reference = LoomCompletion.complete(source, cursor: cursor, data: fresh)
                let actual = LoomCompletion.complete(source, cursor: cursor, data: cached)
                XCTAssertEqual(actual.range, reference.range)
                XCTAssertEqual(actual.items, reference.items)
                XCTAssertEqual(actual.items.first?.kind, .field)
            }
        }
    }

    func testMemberCompletionKeepsBuiltinDatesWhenOnlyAnnotationsEnableTypeChecking() {
        var data = LoomCompletionData()
        data.enableDocumentSymbolCaching()
        for declaration in ["state seed: int = 0", "let seed: int = 0", "var seed: int = 0",
                            "func read(d: date) = d", "func one() -> int = 1", "func identity<T>(a) = a"] {
            let prefix = declaration + "\nText(dateParse(\"type\").se"
            for suffix in [")", "", ")\nText(\""] {
                let result = LoomCompletion.complete(prefix + suffix, cursor: prefix.utf16.count, data: data)
                XCTAssertEqual(result.items.map(\.label), ["seconds"], declaration)
            }
        }
    }

    func testMemberProbeRequiresTheSameBytesOffsetAndCompilerInputs() {
        var cached = LoomCompletionData()
        cached.enableDocumentSymbolCaching()
        var calls = 0
        func lookup(_ data: LoomCompletionData, _ probe: String = "Café", _ offset: Int = 0) {
            _ = data.typedMembers(for: probe, at: offset) { _ in
                calls += 1
                return TypeCompletion(fields: [("value", "string")], isEnum: false)
            }
        }
        lookup(cached)
        lookup(cached)
        XCTAssertEqual(calls, 1)
        lookup(cached, "Cafe\u{301}")
        lookup(cached, "Cafe\u{301}", 1)
        lookup(cached)
        XCTAssertEqual(calls, 4)
        var copy = cached
        copy.prelude = "let rate = 3"
        lookup(copy)
        copy.sourceID = "main.loom"
        lookup(copy)
        copy.libraries = []
        lookup(copy)
        copy.trust = .user
        lookup(copy)
        lookup(copy)
        lookup(cached)
        XCTAssertEqual(calls, 8)
    }

    func testMemberProbeRetriesFailedAndResourceDependentLookups() {
        var data = LoomCompletionData()
        data.enableDocumentSymbolCaching()
        var calls = 0
        for expected in [nil, "first", "second"] {
            let result = data.typedMembers(for: "probe", at: 0) { resources in
                calls += 1
                guard let expected else { return nil }
                XCTAssertNil(resources?("icon.svg"))
                return TypeCompletion(fields: [(expected, "string")], isEnum: false)
            }
            XCTAssertEqual(result?.fields.first?.0, expected)
        }
        XCTAssertEqual(calls, 3)
    }

    func testTypedMemberCompletionResolvesAnImportAgainForEachRequest() {
        let start = """
        import parts from "./parts.loom"
        type Item { label: string }
        type Wrapper { item: Item }
        state box: Wrapper = ["item": ["label": "Value"]]
        Text(box.item.
        """
        let range = NSRange(location: start.utf16.count, length: 1)
        var data = LoomCompletionData()
        data.enableDocumentSymbolCaching()
        var module = "component Tile { Text(1) }"
        data.moduleResolver = { path, _ in LoomModuleSource(id: path, text: module) }
        XCTAssertEqual(LoomCompletion.typedMembers(start + "l)", replacing: range, data: data)?.map(\.label), ["label"])
        module = "component Tile {"
        XCTAssertNil(LoomCompletion.typedMembers(start + "l)", replacing: range, data: data))
    }

    func testModuleSuggestionsRespectTheFirstImportAndStopAtLexicalErrors() {
        var data = LoomCompletionData()
        data.enableDocumentSymbolCaching()
        var name = "First"
        data.moduleResolver = { path, _ in
            let component = path == "./one.loom" ? name : "Second"
            return LoomModuleSource(id: path, text: "component \(component) { Text(1) }")
        }
        let line = "import parts from \"./one.loom\"\r\n"
        let next = "import parts from \"./two.loom\"\r\n"
        func labels(_ imports: String) -> [String] {
            let text = imports + "parts."
            return LoomCompletion.complete(text, cursor: text.utf16.count, data: data).items.map(\.label)
        }
        XCTAssertEqual(labels(line + next), ["First"])
        name = "Revised"
        XCTAssertEqual(labels(line + next), ["Revised"])
        XCTAssertEqual(labels(line + "¿\r\n" + next), ["Revised"])
        XCTAssertFalse(labels("¿\r\n" + next).contains("Second"))
        XCTAssertEqual(labels(next), ["Second"])
    }

    func testModuleHelpUsesTheEditedPathAndOnlyCompleteImports() throws {
        let prefix = String(repeating: " ", count: 300) + "\n"
        var data = LoomCompletionData()
        data.enableDocumentSymbolCaching()
        data.moduleResolver = { path, _ in
            let field = path == "./one.loom" ? "first" : "second"
            return LoomModuleSource(id: path, text: "func captionFor(\(field): string) -> string = \(field)")
        }
        for (path, field) in [("one", "first"), ("two", "second")] {
            let code = prefix + "import \"./\(path).loom\"\nText(captionFor("
            let cursor = code.utf16.count
            let help = try XCTUnwrap(LoomCompletion.signatureHelp(code, cursor: cursor, data: data))
            XCTAssertEqual(help.parameters.first?.name, field)
            XCTAssertEqual(LoomCompletion.documentation(code, at: cursor - 2, data: data)?.doc, help.doc)
        }
        let broken = prefix + "¿\nimport \"./two.loom\"\nText(captionFor("
        XCTAssertNil(LoomCompletion.signatureHelp(broken, cursor: broken.utf16.count, data: data))
        XCTAssertNil(LoomCompletion.documentation(broken, at: broken.utf16.count - 2, data: data))
    }

    func testTypeValidationAndModuleRemappingPinRecordEnumAndImportSemantics() throws {
        let validSource = """
        type Card {
            title: string,
            subtitle: string?
        }
        enum Kind { plain, accent }
        state kind: Kind = Kind.plain
        state card: Card = ["title": "Hello"]
        VStack {
            Text(card.title)
        }
        """
        _ = try LoomCompiler.compile(validSource, trust: .app)

        let missingField = """
        type Card {
            title: string,
            count: int
        }
        state card: Card = ["title": "Hello"]
        VStack { Text(card.title) }
        """
        XCTAssertThrowsError(try LoomCompiler.compile(missingField, trust: .app)) { error in
            XCTAssertTrue("\(error)".contains("missing field count"))
        }

        let unknownField = """
        type Card { title: string }
        state card: Card = ["title": "Hello", "extra": 1]
        VStack { Text(card.title) }
        """
        XCTAssertThrowsError(try LoomCompiler.compile(unknownField, trust: .app)) { error in
            XCTAssertTrue("\(error)".contains("unknown field extra"))
        }

        let unknownEnumCase = """
        enum Kind { plain, accent }
        state kind: Kind = Kind.missing
        VStack { Text("x") }
        """
        XCTAssertThrowsError(try LoomCompiler.compile(unknownEnumCase, trust: .app)) { error in
            XCTAssertTrue("\(error)".contains("unknown case missing"))
        }

        let moduleSource = """
        type Box { label: string }
        let defaultLabel: string = "FromModule"
        func formatLabel(box: Box) -> string {
            return box.label
        }
        component Pill(box: Box) {
            Text(formatLabel(box))
        }
        """
        let mainSource = """
        import m from "./mod.loom"
        state item: m.Box = ["label": m.defaultLabel]
        VStack {
            m.Pill(box: item)
        }
        """
        let doc = try LoomCompiler.compile(mainSource, trust: .app, modules: { path, _ in
            XCTAssertEqual(path, "./mod.loom")
            return LoomModuleSource(id: "mod.loom", text: moduleSource)
        })
        let rt = LoomRuntime(document: try Document(data: doc.encoded()), trust: .app)
        _ = rt.flush()
        XCTAssertEqual(rt.value(of: "item"), Value.record(["label": .string("FromModule")]))
    }

    func testSyntaxTokensPreserveValidMultilinePrefixWhenALaterLineHasAnError() {
        let source = #"""
        VStack {
          Text("""
            Café 👩🏽‍💻
                 preserved indent
          """)
          Text(¿)
          // End-of-line comment
          Text("Later")
        }
        """#
        let literal = #"""
        """
            Café 👩🏽‍💻
                 preserved indent
          """
        """#
        for input in [source, source.replacingOccurrences(of: "¿", with: #""OK""#)] {
            for ending in ["\n", "\r\n"] {
                let text = input.replacingOccurrences(of: "\n", with: ending)
                let ns = text as NSString
                let tokens = LoomSyntax.tokens(text)
                let expectedLiteral = ns.range(of: literal.replacingOccurrences(of: "\n", with: ending))
                XCTAssertTrue(tokens.contains { $0.kind == .string && $0.range == expectedLiteral })
                XCTAssertTrue(tokens.contains { $0.kind == .comment && $0.range == ns.range(of: "// End-of-line comment") })
                XCTAssertTrue(tokens.contains { $0.kind == .string && $0.range == ns.range(of: #""Later""#) })
            }
        }
    }
}
