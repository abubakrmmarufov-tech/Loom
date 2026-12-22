import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class LanguageFeaturesTests: XCTestCase {
    private func compile(_ source: String) throws -> Document {
        let document = try LoomCompiler.compile(source)
        let bytes = document.encoded()
        let decoded = try Document(data: bytes)
        XCTAssertEqual(decoded.encoded(), bytes)
        return decoded
    }

    private func text(_ runtime: LoomRuntime) -> [String] {
        var result: [String] = []
        func collect(_ element: Element) {
            if element.kind == .text { result.append(element.style.text) }
            element.children.forEach(collect)
        }
        collect(runtime.root)
        return result
    }

    func testSubstringUsesGraphemeOffsetsAndClampsBounds() throws {
        let document = try compile("""
        state result = []
        on slice(input, from, to) {
            result = [substring(input, from, to), substring(input, from)]
        }
        Text("")
        """)
        let runtime = LoomRuntime(document: document)
        let input: Value = .string("Ae\u{301}👩🏽‍💻🇺🇸Z")
        let cases: [(Int, Int, String, String)] = [
            (1, 4, "e\u{301}👩🏽‍💻🇺🇸", "e\u{301}👩🏽‍💻🇺🇸Z"),
            (-2, 1, "A", "Ae\u{301}👩🏽‍💻🇺🇸Z"),
            (2, 1, "", "👩🏽‍💻🇺🇸Z"),
            (4, 99, "Z", "Z"),
            (7, 99, "", "")
        ]
        for (from, to, slice, suffix) in cases {
            XCTAssertTrue(runtime.handle("slice", [input, .int(from), .int(to)]))
            XCTAssertEqual(runtime.value(of: "result"), .list([.string(slice), .string(suffix)]))
        }
    }

    func testLogicalOperatorsKeepTheTypeOfTheirOperands() throws {
        let document = try compile("""
        type User { nick: string?, name: string }
        state user: User = ["nick": "", "name": "Ada"]
        state retries: int = 0
        func label(user: User) -> string = user.nick || user.name || "Anonymous"
        func shown(user: User) -> string = user.name && "Hi, " + user.name
        func attempts(n: int) -> int = n || 3
        func ready(n: int, user: User) -> bool = n > 1 && user.name != "" || n == 0
        VStack {
            Text(label(user))
            Text(shown(user))
            Text(str(attempts(retries)))
            Text(str(ready(retries, user)))
        }
        """)
        XCTAssertEqual(text(LoomRuntime(document: document)), ["Ada", "Hi, Ada", "3", "true"])
        for source in [
            "func size(a: string, b: string) -> int = a || b\nText(str(size(\"a\", \"b\")))",
            "func size(a: bool, b: bool) -> int = a && b\nText(str(size(true, false)))",
            "func flag(a: int, b: int) -> bool = a || b\nText(str(flag(1, 2)))"
        ] {
            XCTAssertThrowsError(try LoomCompiler.compile(source), source)
        }
    }

    func testDocumentFunctionsDoNotTakeTheTypeOfTheBuiltinTheyReplace() throws {
        let document = try compile("""
        func format(n) = n * 2
        func parseInt(text) = text + "!"
        func unique(list) = count(list)
        func twice(n: int) -> int = format(n)
        func loud(text: string) -> string = parseInt(text)
        func size(list: [string]) -> int = unique(list)
        VStack {
            Text(str(twice(2)))
            Text(loud("hey"))
            Text(str(size(["a", "a"])))
        }
        """)
        XCTAssertEqual(text(LoomRuntime(document: document)), ["4", "hey!", "2"])
        XCTAssertThrowsError(try LoomCompiler.compile("func twice(n: string) -> int = format(n)\nText(str(twice(\"a\")))"))
    }

    func testNamedSlotsUseTheirLexicalScopeAndDefaults() throws {
        let document = try compile("""
        state number = 4
        component Panel(label = "Default", suffix = label + "!") {
            VStack {
                slot header { Text(suffix) }
                slot row(number + 1)
                content
            }
        }
        VStack {
            let label = "Caller"
            Panel {
                slot row(value) { Text(label + str(value)) }
                Text(label)
            }
            Panel(label: "Custom") {
                slot header { Text(label) }
                slot row(value) { Text(value) }
            }
        }
        """)
        XCTAssertEqual(text(LoomRuntime(document: document)), ["Default!", "Caller5", "Caller", "Caller", "5"])
    }

    func testSortKeepsStringOrderAndMixedNumberCoercion() throws {
        let document = try compile("""
        state result = []
        on sortInput(input) { result = sort(input) }
        Text("")
        """)
        let runtime = LoomRuntime(document: document)

        XCTAssertTrue(runtime.handle("sortInput", [["2", "10", "20", "3"]]))
        XCTAssertEqual(runtime.value(of: "result"), ["10", "2", "20", "3"])

        XCTAssertTrue(runtime.handle("sortInput", [["10", 2, 20]]))
        XCTAssertEqual(runtime.value(of: "result"), [2, "10", 20])
    }

    func testImportsRequireAnExplicitResolver() {
        XCTAssertThrowsError(try compile("""
        import widgets from "./widgets.loom"
        widgets.Tile()
        """)) { error in
            XCTAssertTrue(String(describing: error).contains("resolver"), String(describing: error))
        }
    }

    func testSortByFieldKeepsTiesStableAndUsesTheRequestedField() throws {
        let document = try compile("""
        state result = []
        on sortRows(rows, key) { result = sort(rows, key) }
        Text("")
        """)
        let runtime = LoomRuntime(document: document)
        let rows: [Value] = [
            .record(["rank": 2, "name": "B"]),
            .record(["rank": 1, "name": "C"]),
            .record(["rank": 2, "name": "A"])
        ]
        XCTAssertTrue(runtime.handle("sortRows", [.list(rows), "rank"]))
        XCTAssertEqual(runtime.value(of: "result"), .list([rows[1], rows[0], rows[2]]))
        XCTAssertTrue(runtime.handle("sortRows", [.list(rows), "name"]))
        XCTAssertEqual(runtime.value(of: "result"), .list([rows[2], rows[0], rows[1]]))

        XCTAssertTrue(runtime.handle("sortRows", [[[2, 3], [1]], "count"]))
        XCTAssertEqual(runtime.value(of: "result"), [[1], [2, 3]])

        let names: [Value] = ["b", ["upper": "A", "lower": "a"], "A", "a", "B"]
        for field in ["upper", "lower"] {
            XCTAssertTrue(runtime.handle("sortRows", [.list(names), .string(field)]))
            XCTAssertEqual(runtime.value(of: "result"), .list([names[1], names[2], names[3], names[0], names[4]]))
        }
    }

    func testSortPlacesNilKeysLastInSourceOrder() throws {
        let runtime = LoomRuntime(document: try compile("""
        state result = []
        on sortValues(values) { result = sort(values) }
        on sortField(rows) { result = sort(rows, "rank") }
        on sortLambda(rows) { result = sortBy(rows, r => r.rank) }
        Text("")
        """))
        XCTAssertTrue(runtime.handle("sortValues", [.list([3, .null, 1])]))
        XCTAssertEqual(runtime.value(of: "result"), .list([1, 3, .null]))

        let rows: [Value] = [
            .record(["rank": 30]),
            .record(["rank": 10]),
            .record(["name": "A"]),
            .record(["rank": 20]),
            .record(["name": "B"]),
            .record(["rank": 5])
        ]
        for action in ["sortField", "sortLambda"] {
            XCTAssertTrue(runtime.handle(action, [.list(rows)]))
            XCTAssertEqual(runtime.value(of: "result"), .list([rows[5], rows[1], rows[3], rows[0], rows[2], rows[4]]), action)
        }
    }

    func testCaseSortKeepsOriginalStringsAndStableTies() throws {
        let runtime = LoomRuntime(document: try compile("""
        state result = []
        on sortRows(rows, key) { result = sort(rows, key) }
        Text("")
        """))
        let ascii = ["beta", "BETA", "a", "A", "A!", "a!", "a_b", "[", "Z", "z", "", "a\r\n", "a\n", "@"]
        let prefix = String(repeating: "Ab", count: 16)
        let long = [prefix + "x", prefix, prefix + "X", prefix + "[", prefix + "a"]
        let mixed = ascii + ["ß", "SS", "İ", "i", "Σ", "café", "cafe\u{301}"]
        for names in [ascii, long, mixed] {
            for field in ["lower", "upper"] {
                let key: (String) -> String = { field == "upper" ? $0.uppercased() : $0.lowercased() }
                let expected = names.sorted { key($0) < key($1) }
                XCTAssertTrue(runtime.handle("sortRows", [.list(names.map(Value.string)), .string(field)]))
                let result = try XCTUnwrap(runtime.value(of: "result")?.asList)
                XCTAssertEqual(result.map { Array($0.text.utf8) }, expected.map { Array($0.utf8) })
            }
        }
    }

    func testComponentDefaultsKeepEarlierArgumentsAndValidateLiteralTypes() throws {
        let document = try compile("""
        enum Tone { plain, accent }
        state name = "First"
        on change() { name = "Next" }
        component Label(title: string = "Default", tone: Tone = .plain, gap: int = 2, suffix: string = "!",
                        tags: [string] = [], caption = title + suffix, width = gap + 1 + count(tags)) {
            Text(caption + str(width) + (tone == .plain ? "P" : "A"))
        }
        VStack {
            Label()
            Label(title: name, tone: .accent, gap: 4)
            Label(suffix: "?", tags: ["x"], caption: "Custom")
        }
        """)
        let runtime = LoomRuntime(document: document)
        XCTAssertEqual(text(runtime), ["Default!3P", "First!5A", "Custom4P"])
        XCTAssertTrue(runtime.handle("change", []))
        _ = runtime.flush()
        XCTAssertEqual(text(runtime), ["Default!3P", "Next!5A", "Custom4P"])
        for (parameter, message) in [("value: int = false", "expected int, got bool"), ("value: Tone = .other", "unknown case other on Tone")] {
            let source = "enum Tone { plain }\ncomponent Label(\(parameter)) { Text(value) }\nLabel()"
            XCTAssertThrowsError(try LoomCompiler.compile(source)) { error in
                XCTAssertEqual((error as? CompileError)?.message, message)
            }
        }
    }

    func testComponentDefaultLambdasKeepTheLocalsOfTheLoopAroundTheCall() throws {
        let document = try compile("""
        enum Badge { number(int), none }
        state rows = [["id": "a", "max": 3], ["id": "b", "max": 1]]
        component Row(row, badge: Badge = Badge.none,
                      below = filter([0, 1, 2, 3], x => x < row.max),
                      label = match(badge, Badge.number, n => "\\(row.id)\\(n)", row.id)) {
            Text(join(below, ","))
            Text(label)
        }
        VStack {
            for row, index in rows key row.id { Row(row: row, badge: Badge.number(index)) }
        }
        """)
        let runtime = LoomRuntime(document: document)
        _ = runtime.flush()
        XCTAssertEqual(text(runtime), ["0,1,2", "a0", "0", "b1"])
        runtime.set("rows", .list([.record(["id": .string("c"), "max": .int(2)])]))
        _ = runtime.flush()
        XCTAssertEqual(text(runtime), ["0,1", "c0"])
    }

    func testTypedRecordsAndEnumCases() throws {
        let document = try compile("""
        type Message { id: string, text: string, date: int? }
        enum Tab { all, unread, archived }
        state messages: [Message] = [["id": "1", "text": "Hello"]]
        state tab: Tab = .unread
        func title(message: Message) -> string = message.text
        VStack { for message in messages key message.id { Text(title(message)) }; Text(Tab.unread == tab ? "Unread" : "Other") }
        """)
        XCTAssertEqual(text(LoomRuntime(document: document)), ["Hello", "Unread"])
        XCTAssertThrowsError(try compile("""
        type Message { text: string }
        state message: Message = ["text": "Hello"]
        Text(message.missing)
        """))
    }

    func testEnumComparisonsCheckShorthandOnEitherSide() throws {
        let declarations = """
        enum Tab { all, unread }
        state tab: Tab = .unread
        """
        let document = try compile("""
        \(declarations)
        VStack { Text(tab == .unread ? "yes" : "no"); Text(.all != tab ? "yes" : "no") }
        """)
        XCTAssertEqual(text(LoomRuntime(document: document)), ["yes", "yes"])
        for comparison in ["tab == .missing", ".missing != tab"] {
            XCTAssertThrowsError(try compile("\(declarations)\nText(\(comparison))")) { error in
                XCTAssertTrue(String(describing: error).contains("unknown case missing on Tab"))
                XCTAssertEqual((error as? CompileError)?.line, 3, comparison)
            }
        }
    }

    func testFunctionsThatTakeAClosureKeepTheirLetBindings() throws {
        let document = try compile("""
        state name = "Hi"
        state shown = "state"
        func decorate(label: string, format: fn) {
            let shown: string = label + "!"
            return format(shown)
        }
        VStack {
            Text(decorate(name, x => "[" + x + "]"))
            Text(decorate("Bye", x => x + x))
        }
        """)
        let runtime = LoomRuntime(document: document)
        XCTAssertEqual(text(runtime), ["[Hi!]", "Bye!Bye!"])
        runtime.set("name", .string("Hello"))
        _ = runtime.flush()
        XCTAssertEqual(text(runtime), ["[Hello!]", "Bye!Bye!"])
    }

    func testStandardLibraryValuesAndRegexBounds() throws {
        let document = try compile("""
        state grouped = groupBy([1, 2, 3], x => x % 2)
        state distinct = unique([3, 1, 3, 2])
        state pairs = zip([1, 2], ["a"])
        state hash = sha256("abc")
        state regex = regexMatches("wallet42", "^[a-z]+[0-9]+$")
        state bounded = regexMatches("aaaa!", "(a+)+$")
        state rejected = regexMatches("aaaa!", "(?=a)")
        Text(hash)
        """)
        let runtime = LoomRuntime(document: document)
        XCTAssertEqual(VM.field(runtime.value(of: "grouped") ?? .null, "1"), .list([.int(1), .int(3)]))
        XCTAssertEqual(runtime.value(of: "distinct"), .list([.int(3), .int(1), .int(2)]))
        XCTAssertEqual(runtime.value(of: "pairs"), .list([.list([.int(1), .string("a")])]))
        XCTAssertEqual(runtime.value(of: "hash"), .string("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        XCTAssertEqual(runtime.value(of: "regex"), .bool(true))
        XCTAssertEqual(runtime.value(of: "bounded"), .bool(false))
        XCTAssertEqual(runtime.value(of: "rejected"), .null)
    }

    func testRecordLambdasKeepKeyOrderAndEntryValues() throws {
        let document = try compile("""
        state firstMatch = nil
        state firstIndex = -1
        state names = []
        state ranked = []
        on process(rows, value) {
            firstMatch = find(rows, entry => entry.value == value)
            firstIndex = findIndex(rows, entry => entry.value == value)
            names = map(rows, entry => entry.key)
            ranked = sortBy(rows, entry => entry.value)
        }
        Text("")
        """)
        let runtime = LoomRuntime(document: document)
        let rows: Value = ["delta": 1, "beta": 2, "alpha": 2]
        let alpha: Value = ["key": "alpha", "value": 2]
        let beta: Value = ["key": "beta", "value": 2]
        let delta: Value = ["key": "delta", "value": 1]
        XCTAssertTrue(runtime.handle("process", [rows, 2]))
        XCTAssertEqual(runtime.value(of: "firstMatch"), alpha)
        XCTAssertEqual(runtime.value(of: "firstIndex"), .int(0))
        XCTAssertEqual(runtime.value(of: "names"), ["alpha", "beta", "delta"])
        XCTAssertEqual(runtime.value(of: "ranked"), .list([delta, alpha, beta]))
        XCTAssertTrue(runtime.handle("process", [rows, 0]))
        XCTAssertEqual(runtime.value(of: "firstMatch"), .null)
        XCTAssertEqual(runtime.value(of: "firstIndex"), .int(-1))
    }

    private final class ManualTimers {
        final class Entry {
            let kind: LoomTimerKind
            let delay: Double
            let fire: () -> Void
            var cancelled = false
            init(kind: LoomTimerKind, delay: Double, fire: @escaping () -> Void) {
                self.kind = kind
                self.delay = delay
                self.fire = fire
            }
        }
        var entries: [Entry] = []
        func schedule(_ kind: LoomTimerKind, _ delay: Double, _ fire: @escaping () -> Void) -> () -> Void {
            let entry = Entry(kind: kind, delay: delay, fire: fire)
            entries.append(entry)
            return { entry.cancelled = true }
        }
        func fireAll(maxDelay: Double = .infinity) {
            let due = entries.filter { !$0.cancelled && $0.delay <= maxDelay }.sorted { $0.delay < $1.delay }
            for entry in due where !entry.cancelled { entry.fire() }
        }
    }

    func testAfterDebounceAndCancelledInterval() throws {
        let timers = ManualTimers()
        LoomActionTimers.scheduleFactory = timers.schedule
        defer { LoomActionTimers.scheduleFactory = nil }
        let document = try compile("""
        state count = 0
        on start {
            let clock = every(0.02) { count += 100 }
            clock.cancel()
            after(0.02) { count += 1 }
            debounce("search", 0.03) { count += 1000 }
            debounce("search", 0.03) { count += 10 }
        }
        Text(count)
        """)
        let runtime = LoomRuntime(document: document)
        XCTAssertTrue(runtime.handle("start"))
        timers.fireAll()
        XCTAssertEqual(runtime.value(of: "count"), .int(11))
    }

    func testSplitPreservesEmptyFieldsAndLiteralUnicode() throws {
        let document = try compile("""
        state result = []
        on separate(input, separator) { result = split(input, separator) }
        Text("")
        """)
        let runtime = LoomRuntime(document: document)
        let cases: [(String, String, [String])] = [
            (",項目,,👩🏽‍💻,", ",", ["", "項目", "", "👩🏽‍💻", ""]),
            ("", ",", [""]),
            ("no delimiter 🌏", ",", ["no delimiter 🌏"]),
            ("a\r\nb\n", "\n", ["a\r", "b", ""]),
            ("1️⃣", "1", ["", "\u{fe0f}\u{20e3}"]),
            ("a::::b::", "::", ["a", "", "b", ""]),
            ("画面・・設定", "・", ["画面", "", "設定"])
        ]
        for (input, separator, expected) in cases {
            XCTAssertTrue(runtime.handle("separate", [.string(input), .string(separator)]))
            let parts = try XCTUnwrap(runtime.value(of: "result")?.asList)
            XCTAssertEqual(parts.map { Array($0.text.utf8) }, expected.map { Array($0.utf8) })
        }
    }

    func testModulesHaveLexicalVisibilityAndLinkOnlyOnce() throws {
        let modules = [
            "./shared.loom": """
            let prefix = "Module"
            func formatTitle(value) = prefix + ": " + value
            """,
            "./parts.loom": """
            import "./shared.loom"
            let label = "Shared"
            func heading() = formatTitle(label)
            component Tile(title = heading()) { Text(title); content }
            """,
        ]
        let source = """
        import parts from "./parts.loom"
        import shared from "./shared.loom"
        state prefix = "Screen"
        VStack { parts.Tile { Text(parts.label) }; Text(shared.formatTitle(prefix)) }
        """
        let document = try LoomCompiler.compile(source, modules: { path, _ in
            LoomModuleSource(id: path, text: try XCTUnwrap(modules[path]))
        })
        XCTAssertEqual(document.state.map(\.name), ["prefix"])
        XCTAssertTrue(document.functions.isEmpty)
        XCTAssertEqual(text(LoomRuntime(document: try Document(data: document.encoded()))), ["Module: Shared", "Shared", "Module: Screen"])
    }

    func testModuleFuncsMadeOfOnePureCallAreLinked() throws {
        let modules = [
            "./base.loom": "func shout(value) { upper(value) }",
            "./size.loom": """
            import format
            func size(value) { format.bytes(value) }
            """,
            "./parts.loom": """
            import "./base.loom"
            func heading(value) { shout(value) }
            component Tile { Text(heading("component")) }
            """,
        ]
        let document = try LoomCompiler.compile("""
        import parts from "./parts.loom"
        import "./size.loom"
        func total(value) { size(value) }
        VStack { parts.Tile(); Text(parts.heading("direct")); Text(total(1536)) }
        """, modules: { path, _ in
            LoomModuleSource(id: path, text: try XCTUnwrap(modules[path]))
        })
        XCTAssertEqual(text(LoomRuntime(document: document, libraries: .standard)), ["COMPONENT", "DIRECT", "1.5 KB"])
        XCTAssertThrowsError(try LoomCompiler.compile("""
        import actions from "./actions.loom"
        Text(actions.save("entry"))
        """, modules: { path, _ in
            LoomModuleSource(id: path, text: "func save(value) { store(value) }")
        })) { error in
            XCTAssertTrue(String(describing: error).contains("actions.save is not a function actions exports"), "\(error)")
        }
    }

    func testModuleCyclesAndConflictingExportsAreDiagnosed() throws {
        XCTAssertThrowsError(try LoomCompiler.compile("""
        import "./a.loom"
        Text("entry")
        """, modules: { path, _ in
            LoomModuleSource(id: path, text: path == "./a.loom" ? "import \"./b.loom\"" : "import \"./a.loom\"")
        })) { error in
            XCTAssertTrue(String(describing: error).contains("module import cycle"), String(describing: error))
        }
        XCTAssertThrowsError(try LoomCompiler.compile("""
        import "./a.loom"
        import "./b.loom"
        Text("entry")
        """, modules: { path, _ in
            LoomModuleSource(id: path, text: "let same = 1")
        })) { error in
            XCTAssertTrue(String(describing: error).contains("duplicate imported declaration same"), String(describing: error))
        }
    }

    func testSumPreservesIntegerOverflowAndMixedValues() throws {
        let document = try compile("""
        state total = 0
        on addValues(values) { total = sum(values) }
        on addFields(values) { total = sum(values, "count") }
        Text(total)
        """)
        let runtime = LoomRuntime(document: document)
        let cases: [([Value], Value)] = [
            ([], .int(0)),
            ([.int(3), .int(-1), .int(4)], .int(6)),
            ([.int(3), .double(0.5), .int(4)], .double(7.5)),
            ([.int(2), .string(" items"), .int(3)], .string("2 items3")),
            ([.int(Int.max), .int(1), .int(-Int.max)], .double(0)),
        ]
        for (values, expected) in cases {
            XCTAssertTrue(runtime.handle("addValues", [.list(values)]))
            XCTAssertEqual(runtime.value(of: "total"), expected)
        }
        let rows: Value = .list([.record(["count": .int(3)]), .record(["count": .int(4)])])
        XCTAssertTrue(runtime.handle("addFields", [rows]))
        XCTAssertEqual(runtime.value(of: "total"), .int(7))
    }

    func testSumKeepsAdditionOrderAndResumesAtTheFirstNonNumber() {
        let cases: [[Value]] = [
            [.double(1e16), .int(1), .double(-1e16), .double(0.25)],
            [.int(Int.max), .int(1), .int(-Int.max), .double(0.5)],
            [.int(Int.min), .int(-1), .double(0.125)],
            [.int(3), .double(0.5), .int(4), .string(" kg"), .int(2)],
            [.double(0.5), .double(0.25), .bool(true), .double(0.5)],
            [.double(0.5), .int(1), .null, .int(2)],
            [.double(-0.0), .double(-0.0)],
        ]
        for values in cases {
            let expected = values.reduce(Value.int(0)) { VM.binary(.add, $0, $1) }
            let actual = VM.call(.sum, [.list(values)], nil)
            if case let .double(number) = expected {
                guard case let .double(sum) = actual else { return XCTFail("Expected a double") }
                XCTAssertEqual(sum.bitPattern, number.bitPattern)
            } else {
                XCTAssertEqual(actual, expected)
            }
        }
    }

    func testSlotArityMissingFallbackAndUnknownSlots() throws {
        let declaration = "component Panel { VStack { slot detail(42) } }\n"
        for (source, diagnostic) in [
            ("Panel()", "missing slot detail"),
            ("Panel { slot detail { Text(1) } }", "takes 1 parameters"),
            ("Panel { slot detail(x) { Text(x) }; slot typo {} }", "unknown slot typo"),
            ("Panel { slot detail(x, x) { Text(x) } }", "duplicate slot parameter"),
        ] {
            XCTAssertThrowsError(try LoomCompiler.compile(declaration + source)) { error in
                XCTAssertTrue(String(describing: error).contains(diagnostic), String(describing: error))
            }
        }
    }

    func testRecordSpreadReplacesExistingFieldsAndPreservesShapeRules() throws {
        let document = try compile("""
        state output = ["done": false]
        on update(base, patch) { output = { ...base, ...patch } }
        Text(output)
        """)
        let runtime = LoomRuntime(document: document)
        let base: Value = ["done": false, "label": "sample"]
        let replacement: Value = ["done": true, "label": "replacement"]
        let cases: [(Value, Value)] = [
            (["done": true], ["done": true, "label": "sample"]),
            (["done": .null], ["done": .null, "label": "sample"]),
            (replacement, replacement),
            (["rank": 1], ["done": false, "label": "sample", "rank": 1]),
            (.null, base),
        ]
        for (patch, expected) in cases {
            XCTAssertTrue(runtime.handle("update", [base, patch]))
            XCTAssertEqual(runtime.value(of: "output"), expected)
        }
        let full = Value.record(Dictionary(uniqueKeysWithValues: (0..<256).map { ("item\($0)", .int($0)) }))
        XCTAssertTrue(runtime.handle("update", [full, ["extra": 1]]))
        XCTAssertEqual(runtime.value(of: "output"), .null)
    }

    func testTypedAssignmentsAndLambdaFields() throws {
        let header = """
        type Message { text: string, date: int? }
        enum Tab { all, unread }
        state tab: Tab = Tab.all
        state messages: [Message] = [["text": "Hello", "date": nil]]
        """
        let document = try compile(header + "\nText(join(map(messages, item => item.text), \",\"))")
        XCTAssertEqual(text(LoomRuntime(document: document)), ["Hello"])
        for (source, diagnostic) in [
            ("Text(map(messages, item => item.typo))", "unknown field typo"),
            ("Button(\"Bad\") { messages[0].date = \"today\" }", "expected int"),
            ("Button(\"Bad\") { messages.append([\"date\": 100]) }", "missing field text"),
            ("Text(tab == .typo ? 1 : 0)", "unknown case typo"),
            ("Text(Tab.typo)", "unknown case typo"),
        ] {
            XCTAssertThrowsError(try compile(header + "\n" + source)) { error in
                XCTAssertTrue(String(describing: error).contains(diagnostic), String(describing: error))
            }
        }
    }

    func testTypedMemberChecksThroughARecordSubscript() throws {
        let header = """
        type Message { text: string }
        type Envelope { message: Message }
        state envelope: Envelope = ["message": ["text": "Hello"]]
        """
        let document = try compile(header + "\nText(envelope[\"message\"].text)")
        XCTAssertEqual(text(LoomRuntime(document: document)), ["Hello"])
        XCTAssertThrowsError(try compile(header + "\nText(envelope[\"message\"].typo)")) { error in
            XCTAssertTrue(String(describing: error).contains("unknown field typo on Message"), String(describing: error))
        }
    }

    func testAnUntypedStateShadowsAnEnumNameInExpressions() throws {
        let document = try compile("""
        enum Tab { all, unread }
        state Tab = ["all": "From state"]
        Text(Tab.all)
        """)
        XCTAssertEqual(text(LoomRuntime(document: document)), ["From state"])
    }

    func testTypeAndModuleCompletion() {
        func labels(_ text: String, data: LoomCompletionData = .init()) -> [String] {
            let source = text as NSString
            let cursor = source.range(of: "|").location
            return LoomCompletion.complete(source.replacingCharacters(in: NSRange(location: cursor, length: 1), with: ""), cursor: cursor, data: data).items.map(\.label)
        }
        XCTAssertEqual(labels("""
        type Message { text: string, date: int? }
        state messages: [Message] = [["text": "Hello"]]
        VStack { for message in messages { Text(message.te|) } }
        """), ["text", "date"])
        XCTAssertEqual(labels("""
        type Message { text: string }
        type Envelope { message: Message }
        state envelope: Envelope = ["message": ["text": "Hello"]]
        Text(envelope["message"].te|)
        """), ["text"])
        XCTAssertEqual(labels("enum Tab { all, unread }\nText(Tab.|)"), ["all", "unread"])
        var data = LoomCompletionData()
        data.moduleResolver = { path, _ in LoomModuleSource(id: path, text: "component Tile { Text(1) }; let title = \"Inbox\"") }
        XCTAssertEqual(labels("import parts from \"./parts.loom\"\nparts.|", data: data), ["Tile", "title"])
        let browser = LoomCompletion.browserSections(source: "import parts from \"./parts.loom\"", data: data)
        let module = browser.first { $0.title == "Imported Modules" }
        XCTAssertEqual(module?.items.map(\.qualifiedName), ["parts.Tile", "parts.title"])
        XCTAssertEqual(module?.items.last?.insertTemplate, "parts.title")
    }

    func testFormattingEncodingAndExtremeInputsAreBounded() throws {
        let document = try compile("""
        state words = split("a,,b", ",")
        state chunks = chunk([1, 2, 3], 2)
        state padding = padStart("1", 4, "ab")
        state replaced = replace("aaaa", "aa", "b")
        state number = clamp(12, 0, 5)
        state encoded = base64Decode(base64("héllo"))
        state identifier = uuid("inbox:42")
        state regex = regexMatches("é23", "^(é|a)[0-9]+$")
        state oversized = regexMatches(padEnd("a", 5000), "a")
        state patternLimit = regexMatches("a", padEnd("a", 129, "a"))
        Text(format("{0}:{1}:%%", count(words), replaced))
        """)
        let runtime = LoomRuntime(document: document)
        XCTAssertEqual(runtime.value(of: "chunks"), [[1, 2], [3]])
        XCTAssertEqual(runtime.value(of: "padding"), "aba1")
        XCTAssertEqual(runtime.value(of: "number"), 5)
        XCTAssertEqual(runtime.value(of: "encoded"), "héllo")
        XCTAssertEqual(runtime.value(of: "regex"), true)
        XCTAssertEqual(runtime.value(of: "oversized"), .null)
        XCTAssertEqual(runtime.value(of: "patternLimit"), .null)
        XCTAssertEqual(runtime.value(of: "identifier")?.asString?.split(separator: "-").map(\.count), [8, 4, 4, 4, 12])
        XCTAssertEqual(text(runtime), ["3:bb:%"])
    }

    func testBase64DecodeAcrossOutputChunks() throws {
        let runtime = LoomRuntime(document: try compile("""
        state result = nil
        on decode(input) { result = base64Decode(input) }
        Text("")
        """))
        for size in [0, 1, 2, 3071, 3072, 3073, 6145] {
            let bytes = Data((0..<size).map { UInt8(65 + $0 % 26) })
            XCTAssertTrue(runtime.handle("decode", [.string(bytes.base64EncodedString())]))
            XCTAssertEqual(runtime.value(of: "result"), .string(String(decoding: bytes, as: UTF8.self)))
        }
        let prefix = Data(repeating: 65, count: 3072).base64EncodedString()
        for suffix in ["A", "A===", "AA=A", "AA!A", "AB==", "AAB="] {
            XCTAssertTrue(runtime.handle("decode", [.string(prefix + suffix)]))
            XCTAssertEqual(runtime.value(of: "result"), .null)
        }
    }

    func testFormatPreservesUnicodeAndPlaceholderOrdering() throws {
        let document = try compile("""
        state output = []
        on render(template, first, second) {
            output = [format(template, first, second), l10n(template, first, second)]
        }
        Text("")
        """)
        let runtime = LoomRuntime(document: document)
        let cases: [(template: String, result: String)] = [
            ("👩🏽‍💻 %2$@ / %d · e\u{301} {1} %%", "👩🏽‍💻 9 / 7 · e\u{301} 9 %"),
            ("%.0f %8$d {7} {0000} {}", "%.0f %8$d {7} {0000} {}"),
            ("%@/%@/%@", "7/9/%@"),
            ("ページ 👩🏽‍💻", "ページ 👩🏽‍💻")
        ]
        for test in cases {
            XCTAssertTrue(runtime.handle("render", [.string(test.template), 7, 9]))
            let results = try XCTUnwrap(runtime.value(of: "output")?.asList)
            XCTAssertEqual(results.compactMap { $0.asString.map { Array($0.utf8) } }, [Array(test.result.utf8), Array(test.result.utf8)])
        }
    }

    func testRegexProgramsKeepScalarPatternIdentityAndCaptureMode() throws {
        let document = try compile("""
        state result = nil
        on matches(text, pattern) { result = regexMatches(text, pattern) }
        on capture(text, pattern) { result = regexFindAll(text, pattern, 4, 1) }
        Text("")
        """)
        let runtime = LoomRuntime(document: document)
        XCTAssertTrue(runtime.handle("matches", ["K", "^(K)$"]))
        XCTAssertEqual(runtime.value(of: "result"), .bool(true))
        XCTAssertTrue(runtime.handle("matches", ["K", "^(K)$"]))
        XCTAssertEqual(runtime.value(of: "result"), .bool(false))
        XCTAssertTrue(runtime.handle("capture", ["K", "^(K)$"]))
        XCTAssertEqual(runtime.value(of: "result"), ["K"])
        XCTAssertTrue(runtime.handle("capture", ["K", "^(K)$"]))
        XCTAssertEqual(runtime.value(of: "result"), [])
        XCTAssertTrue(runtime.handle("matches", [.string(String(repeating: "K", count: 4_097)), "^(K)$"]))
        XCTAssertEqual(runtime.value(of: "result"), .null)
    }

    func testLocalizedFormattingUsesTheRuntimeEnvironment() throws {
        final class Environment: LoomEnvironment {
            let loomLocale = Locale(identifier: "de_DE")
            let loomTimeZone = TimeZone(secondsFromGMT: 0)!
            var calls: [[Value]] = []
            func localized(_ key: String) -> String { key }
            func formatted(_ key: String, _ args: [Value]) -> String? {
                guard key == "Inbox.Messages_other" else { return nil }
                calls.append(args)
                return "Nachrichten"
            }
        }
        let environment = Environment()
        let document = try compile("""
        VStack {
            Text(formatNumber(1234.5, 1))
            Text(formatDate(0, "long"))
            Text(l10nPlural("Inbox.Messages", 4, "inbox"))
        }
        """)
        XCTAssertEqual(text(LoomRuntime(document: document, environment: environment)), ["1.234,5", "1. Januar 1970", "Nachrichten"])
        XCTAssertEqual(environment.calls, [[4, "inbox"]])
    }

    func testVersion7GoldenWithTimersAndBuiltin() throws {
        let source = """
        state input = "abc"
        state output = ""
        on run { after(0.5) { output = sha256(input) } }
        Text(output)
        """
        let document = try compile(source)
        let hex = document.encoded().map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hex, "4c4f4f4d0700050005696e70757403616263066f75747075740372756e0000020105020305000003010101010004000000000000e03f02010009330101010c00010000010001020103000100010000000104000000070000")
        var malformed = document.encoded()
        malformed[4] = 6
        XCTAssertThrowsError(try Document(data: malformed))
    }

    func testTimersCaptureLocalsAndCancelWhenRuntimeIsReplaced() throws {
        let timers = ManualTimers()
        LoomActionTimers.scheduleFactory = timers.schedule
        defer { LoomActionTimers.scheduleFactory = nil }
        let document = try compile("""
        state count = 0
        on schedule(amount) {
            var local = amount
            throttle("key", 1) { count += 100 }
            after(0.02) { count += local }
            local = 999
        }
        Text(count)
        """)
        let runtime = LoomRuntime(document: document, trust: .user)
        XCTAssertTrue(runtime.handle("schedule", [4]))
        XCTAssertTrue(runtime.handle("schedule", [5]))
        timers.fireAll(maxDelay: 0.5)
        XCTAssertEqual(runtime.value(of: "count"), 109)
        XCTAssertTrue(runtime.handle("schedule", [6]))
        let replacement = LoomRuntime(document: document)
        runtime.replacement = replacement
        timers.fireAll()
        XCTAssertEqual(runtime.value(of: "count"), 109)
        XCTAssertEqual(replacement.value(of: "count"), 0)
    }

    func testUserTimerLimitsAndRuntimeLifetime() throws {
        let timers = ManualTimers()
        LoomActionTimers.scheduleFactory = timers.schedule
        defer { LoomActionTimers.scheduleFactory = nil }
        let schedules = Array(repeating: "after(0.03) { count += 1 }", count: 33).joined(separator: "\n")
        let document = try compile("state count = 0\non start { \(schedules) }\nText(count)")
        var runtime: LoomRuntime? = LoomRuntime(document: document, trust: .user)
        XCTAssertTrue(runtime?.handle("start") == true)
        timers.fireAll()
        XCTAssertEqual(runtime?.value(of: "count"), 32)
        XCTAssertTrue(runtime?.handle("start") == true)
        weak let weakRuntime = runtime
        runtime = nil
        XCTAssertNil(weakRuntime)
    }

    func testRejectedDebouncePreservesPendingWorkAndReturnsNil() throws {
        let timers = ManualTimers()
        LoomActionTimers.scheduleFactory = timers.schedule
        defer { LoomActionTimers.scheduleFactory = nil }
        let document = try compile("""
        state result = ""
        state rejected = "previous handle"
        on schedule {
            debounce("search", 0.02) { result = "valid" }
            rejected = debounce("search", 301) { result = "invalid" }
        }
        Text(result)
        """)
        let runtime = LoomRuntime(document: document, trust: .user)
        runtime.handle("schedule")
        XCTAssertEqual(runtime.lastActionError, "timer limit")
        XCTAssertEqual(runtime.value(of: "rejected"), "previous handle")
        timers.fireAll()
        XCTAssertEqual(runtime.value(of: "result"), "valid")
    }

    func testDocCatalogPreservesPipesInsideCodeSpansInMarkdownTables() throws {
        let views = Dictionary(uniqueKeysWithValues: LoomDocCatalog.viewEntries.map { ($0.name, $0.detail) })

        let toggle = try XCTUnwrap(views["Toggle"])
        XCTAssertTrue(toggle.hasPrefix("A switch, 44x24."), toggle)
        XCTAssertTrue(toggle.contains("Tests `tap` it."), toggle)

        let codeField = try XCTUnwrap(views["CodeField"])
        XCTAssertTrue(codeField.contains("\"type\" | \"delete\" | \"paste\""), codeField)
        XCTAssertTrue(codeField.contains("shakes it for a wrong code."), codeField)

        let lazyGrid = try XCTUnwrap(views["LazyGrid"])
        XCTAssertTrue(lazyGrid.contains("`.section()` or `.sticky()`"), lazyGrid)
        XCTAssertTrue(lazyGrid.contains("Use it instead of a `List` of chunked `HStack` rows;"), lazyGrid)

        let searchField = try XCTUnwrap(views["SearchField"])
        XCTAssertTrue(searchField.contains("`onFocus { … }`"), searchField)
        XCTAssertTrue(searchField.contains("tests read the slot."), searchField)

        let chart = try XCTUnwrap(views["Chart"])
        XCTAssertTrue(chart.hasPrefix("An interactive chart drawn by Loom"), chart)
        XCTAssertTrue(chart.contains("`onZoom` and `onZoomOut`."), chart)

        let cols = LoomDocCatalog.splitTableRow("| `Row` | `a | b` | ``c | `d` | e`` and x\\|y trailing |")
        XCTAssertEqual(cols, ["", "`Row`", "`a | b`", "``c | `d` | e`` and x|y trailing", ""])

        let unclosed = LoomDocCatalog.splitTableRow("| `Row` | lone ` tick | kept |")
        XCTAssertEqual(unclosed, ["", "`Row`", "lone ` tick", "kept", ""])

        let prelude = LoomDocCatalog.parsePreludeTable("| `ColorStrip(a:)` | transition `softGrow|softShrink` and trailing text |")
        XCTAssertEqual(prelude["ColorStrip"], "transition `softGrow|softShrink` and trailing text")
    }


    func testImportedGenericParameterCanShadowModuleType() throws {
        let module = """
        type Item { label: string }
        func identity<Item>(value: Item) -> Item {
            let copy: Item = value
            return copy
        }
        func first<Item>(values: [Item]) -> Item = values[0]
        func label(item: Item) -> string = item.label
        """
        let resolver: LoomModuleResolver = { path, _ in LoomModuleSource(id: path, text: module) }
        let control = try LoomCompiler.compile(#"import tools from "./tools.loom"; Text(tools.label(["label": "Record"]))"#, modules: resolver)
        XCTAssertEqual(LoomRuntime(document: control).root.style.text, "Record")
        let source = #"""
        import tools from "./tools.loom"
        VStack { Text(tools.identity("Generic")); Text(tools.first(["List"])); Text(tools.label(["label": "Record"])) }
        """#
        let document = try LoomCompiler.compile(source, modules: resolver)
        XCTAssertEqual(text(LoomRuntime(document: document)), ["Generic", "List", "Record"])
    }

    func testAGenericParameterAcceptsAnImportedTypeUnderBothOfItsNames() throws {
        let module = """
        type Note { text: string }
        func draft() -> Note = ["text": "Draft"]
        """
        let resolver: LoomModuleResolver = { path, _ in LoomModuleSource(id: path, text: module) }
        let document = try LoomCompiler.compile("""
        import "./notes.loom"
        state saved: Note = ["text": "Saved"]
        func pick<T>(first: T, second: T) -> T = second
        VStack {
            Text(pick(saved, draft()).text)
            Text(pick(draft(), saved).text)
        }
        """, modules: resolver)
        XCTAssertEqual(text(LoomRuntime(document: document)), ["Draft", "Saved"])
    }

    func testImportedFunctionKeepsGenericKeysAndValuesDistinctFromQualifiedTypes() throws {
        let helpers = """
        import schema from "./schema.loom"
        type Key { id: int }
        type Item { label: string }
        func pick<Key, Item>(key: Key, fallback: Item, groups: [Key: [Item]?], row: schema.Item) -> Item {
            let entries: [Key: [Item]?] = groups
            return row.active ? entries[key][0] : fallback
        }
        """
        let resolver: LoomModuleResolver = { path, _ in
            LoomModuleSource(id: path, text: path == "./helpers.loom" ? helpers : "type Item { active: bool }")
        }
        let source = #"""
        import helpers from "./helpers.loom"
        Text(helpers.pick("active", "Empty", ["active": ["Shown"]], ["active": true]))
        """#
        let document = try LoomCompiler.compile(source, modules: resolver)
        XCTAssertEqual(LoomRuntime(document: document).root.style.text, "Shown")
        let invalid = source.replacingOccurrences(of: #"["active": true]"#, with: #"["label": "Wrong"]"#)
        XCTAssertThrowsError(try LoomCompiler.compile(invalid, modules: resolver)) { error in
            XCTAssertTrue(String(describing: error).contains("unknown field label"))
        }
    }
}
