import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class RelayoutFuzzTests: XCTestCase {
    final class Measurer: TextMeasurer {
        var calls = 0
        var lineBreakQueries = 0
        /// The width each text was last laid out at, like the text box LoomUI keeps on the element.
        var laidOut: [ObjectIdentifier: CGFloat] = [:]

        func measureText(_ element: Element, maxWidth: CGFloat) -> CGSize {
            calls += 1
            laidOut[ObjectIdentifier(element)] = maxWidth
            return Measurer.measure(element, maxWidth)
        }

        func textBrokeLines(_ element: Element) -> Bool? {
            lineBreakQueries += 1
            guard let width = laidOut[ObjectIdentifier(element)] else { return nil }
            return Measurer.measure(element, .infinity).width > width
        }

        static func measure(_ element: Element, _ maxWidth: CGFloat) -> CGSize {
            let size = element.effectiveFont.size ?? 13
            let advance = (size / 2).rounded(.up)
            let limit = element.storedStyle.lineLimit
            var lines: CGFloat = 1, line: CGFloat = 0, widest: CGFloat = 0
            for word in element.style.text.split(separator: " ") {
                let w = CGFloat(word.count) * advance
                if line == 0 {
                    line = w
                } else if line + advance + w <= maxWidth {
                    line += advance + w
                } else {
                    widest = max(widest, line)
                    if limit > 0, Int(lines) >= limit { line = 0; break }
                    lines += 1
                    line = w
                }
            }
            widest = max(widest, line)
            return CGSize(width: min(widest, maxWidth).rounded(.up), height: lines * (size + 4))
        }

        func imageSize(_ element: Element) -> CGSize { CGSize(width: 20, height: 20) }

        func firstBaseline(_ element: Element) -> CGFloat? {
            element.kind == .text ? (element.effectiveFont.size ?? 13) + 1 : nil
        }
    }

    struct Generator {
        var state: UInt64

        mutating func next(_ upperBound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(upperBound))
        }

        mutating func pick<T>(_ list: [T]) -> T { list[next(list.count)] }
    }

    static let words = ["", "a", "go", "short", "two words", "a few more words here", "one two three four five six seven eight nine ten", "longwordwithoutanyspaces", "mixed length words that wrap at narrow widths"]
    static let numbers: [Value] = [.null, .int(0), .int(4), .int(10), .double(37.5), .int(80), .int(150), .int(300)]
    static let strings = 5, numberSlots = 6, bools = 4, counts = 2

    final class FNode {
        enum Form { case leaf, block, branch }
        var form: Form
        var head: String
        var mods: [String]
        var kids: [FNode]
        var elseKids: [FNode]

        init(_ form: Form, _ head: String, mods: [String] = [], kids: [FNode] = [], elseKids: [FNode] = []) {
            self.form = form
            self.head = head
            self.mods = mods
            self.kids = kids
            self.elseKids = elseKids
        }

        func copy() -> FNode { FNode(form, head, mods: mods, kids: kids.map { $0.copy() }, elseKids: elseKids.map { $0.copy() }) }

        var rendered: String {
            switch form {
            case .leaf: return head + mods.joined()
            case .block: return head + " {\n" + kids.map(\.rendered).joined(separator: "\n") + "\n}" + mods.joined()
            case .branch: return head + " {\n" + kids.map(\.rendered).joined(separator: "\n") + "\n} else {\n" + elseKids.map(\.rendered).joined(separator: "\n") + "\n}"
            }
        }
    }

    struct Source {
        var gen: Generator
        var nodes = 0

        mutating func number() -> String {
            gen.next(3) == 0 ? "\(gen.pick([0, 4, 8, 12, 30, 60, 120]))" : "n\(gen.next(RelayoutFuzzTests.numberSlots))"
        }

        mutating func flag() -> String { "b\(gen.next(RelayoutFuzzTests.bools))" }

        mutating func modifiers(_ kind: String) -> [String] {
            var out: [String] = []
            var used = Set<Int>()
            for _ in 0..<gen.next(4) {
                let roll = gen.next(17)
                let category = [0: 0, 1: 0, 12: 0, 2: 2, 14: 2, 4: 4, 13: 4][roll] ?? roll
                guard used.insert(category).inserted else { continue }
                switch roll {
                case 0: out.append(".padding(\(number()))")
                case 1: out.append(".padding(h: \(number()), v: \(number()))")
                case 2: out.append(".frame(width: \(number()))")
                case 3: out.append(".frame(height: \(number()))")
                case 4: out.append(".frame(maxWidth: \(flag()) ? .infinity : \(number()))")
                case 5: out.append(".frame(maxHeight: \(flag()) ? .infinity : \(number()))")
                case 6: out.append(".frame(minWidth: \(number()))")
                case 7: out.append(".font(size: \(flag()) ? 18 : 12)")
                case 8: out.append(".grow(\(flag()) ? 1 : 0)")
                case 9: out.append(".priority(\(number()))")
                case 10: out.append(".hidden(\(flag()))")
                case 11: out.append(".alignSelf(\(gen.pick([".leading", ".trailing", ".center", ".topLeading"])))")
                case 12: out.append(kind == "Text" ? ".lineLimit(\(gen.pick(["0", "1", "2"])))" : ".padding(2)")
                case 13: out.append(".frame(maxWidth: .infinity)")
                case 14: out.append(".frame(width: \(flag()) ? \"50%\" : \(number()))")
                case 15: out.append(".margin(\(number()))")
                default: out.append(".background(\(flag()) ? .red : .blue)")
                }
            }
            return out
        }

        mutating func textValue() -> String {
            switch gen.next(4) {
            case 0: return "\"\(gen.pick(RelayoutFuzzTests.words))\""
            case 1: return "\"\\(s\(gen.next(RelayoutFuzzTests.strings))) end\""
            default: return "s\(gen.next(RelayoutFuzzTests.strings))"
            }
        }

        mutating func leaf() -> FNode {
            nodes += 1
            switch gen.next(9) {
            case 0: return FNode(.leaf, "Spacer()", mods: gen.next(3) == 0 ? [".frame(height: \(number()))"] : [])
            case 1: return FNode(.leaf, "Circle()", mods: modifiers("Circle"))
            case 2: return FNode(.leaf, "Divider()")
            case 3: return FNode(.leaf, "Rect()", mods: modifiers("Rect"))
            default:
                let head = "Text(\(textValue()))"
                return FNode(.leaf, head, mods: modifiers("Text"))
            }
        }

        mutating func children(_ depth: Int) -> [FNode] {
            var out: [FNode] = []
            for _ in 0..<(1 + gen.next(4)) { out.append(node(depth + 1)) }
            return out
        }

        mutating func node(_ depth: Int) -> FNode {
            guard depth < 6, nodes < 70, gen.next(10) >= 3 else { return leaf() }
            nodes += 1
            let spacing = gen.next(2) == 0 ? "" : "spacing: \(number())"
            switch gen.next(12) {
            case 0, 1, 2:
                let align = gen.pick(["", "align: .leading", "align: .trailing"])
                let args = [spacing, align].filter { !$0.isEmpty }.joined(separator: ", ")
                let kids = children(depth)
                return FNode(.block, "VStack(\(args))", mods: modifiers("VStack"), kids: kids)
            case 3, 4, 5:
                let align = gen.pick(["", "", "align: .firstBaseline", "align: .top", "align: .bottom"])
                let args = [spacing, align].filter { !$0.isEmpty }.joined(separator: ", ")
                let kids = children(depth)
                return FNode(.block, "HStack(\(args))", mods: modifiers("HStack"), kids: kids)
            case 6, 7:
                let head = "ZStack(\(gen.pick(["", "align: .topLeading", "align: .bottomTrailing"])))"
                let kids = children(depth)
                return FNode(.block, head, mods: modifiers("ZStack"), kids: kids)
            case 8:
                let kids = children(depth)
                return FNode(.block, "ViewThatFits", mods: modifiers("ViewThatFits"), kids: kids)
            case 9:
                let head = "if \(flag())"
                let kids = children(depth)
                return FNode(.branch, head, kids: kids, elseKids: children(depth))
            case 10:
                let head = "for i in range(c\(gen.next(RelayoutFuzzTests.counts)))"
                return FNode(.block, head, kids: children(depth))
            default:
                guard depth < 3 else { return leaf() }
                let kid = node(depth + 1)
                return FNode(.block, "ScrollView", mods: modifiers("ScrollView"), kids: [kid])
            }
        }
    }

    static func tree(seed: UInt64) -> FNode {
        var s = Source(gen: Generator(state: 0x00f0_22e5_7a11_0000 &+ seed &* 0x9e37_79b9_7f4a_7c15))
        return FNode(.block, "VStack", kids: [s.node(0)])
    }

    static func source(_ tree: FNode) -> String {
        var head = ""
        for i in 0..<strings { head += "state s\(i) = \"\(words[(i * 3 + 1) % words.count])\"\n" }
        for i in 0..<numberSlots { head += "state n\(i) = \([4, 10, 37.5, 80, 150, 0][i])\n" }
        for i in 0..<bools { head += "state b\(i) = \(i % 2 == 0 ? "false" : "true")\n" }
        for i in 0..<counts { head += "state c\(i) = \(i + 1)\n" }
        return head + tree.rendered + "\n"
    }

    static func reductions(_ root: FNode) -> [FNode] {
        var out: [FNode] = []
        func paths(_ n: FNode, _ path: [Int], _ into: inout [[Int]]) {
            into.append(path)
            for (i, k) in n.kids.enumerated() { paths(k, path + [i], &into) }
            for (i, k) in n.elseKids.enumerated() { paths(k, path + [-1 - i], &into) }
        }
        var all: [[Int]] = []
        paths(root, [], &all)
        func at(_ r: FNode, _ path: [Int]) -> FNode {
            var n = r
            for i in path { n = i >= 0 ? n.kids[i] : n.elseKids[-1 - i] }
            return n
        }
        for path in all where !path.isEmpty {
            let i = path.last!
            let parentPath = Array(path.dropLast())
            let removed = root.copy()
            let p = at(removed, parentPath)
            if i >= 0 {
                if p.kids.count > 1 { p.kids.remove(at: i); out.append(removed) }
            } else if p.elseKids.count > 1 {
                p.elseKids.remove(at: -1 - i)
                out.append(removed)
            }
            let node = at(root, path)
            for k in 0..<(node.kids.count + node.elseKids.count) {
                let hoisted = root.copy()
                let hp = at(hoisted, parentPath)
                let src = at(hoisted, path)
                let kid = k < src.kids.count ? src.kids[k] : src.elseKids[k - src.kids.count]
                if i >= 0 { hp.kids[i] = kid } else { hp.elseKids[-1 - i] = kid }
                out.append(hoisted)
            }
            for m in 0..<node.mods.count {
                let dropped = root.copy()
                at(dropped, path).mods.remove(at: m)
                out.append(dropped)
            }
        }
        return out
    }

    static func names() -> [String] {
        (0..<strings).map { "s\($0)" } + (0..<numberSlots).map { "n\($0)" } + (0..<bools).map { "b\($0)" } + (0..<counts).map { "c\($0)" }
    }

    static func randomValue(_ name: String, _ gen: inout Generator) -> Value {
        switch name.first {
        case "s": return .string(gen.pick(words))
        case "n": return gen.pick(numbers)
        case "b": return .bool(gen.next(2) == 0)
        default: return .int(gen.next(4))
        }
    }

    struct Shot: Equatable {
        var frames: [CGRect] = []
        var content: [CGSize] = []
        var choices: [Int] = []
        /// Visible texts whose last layout doesn't break lines as their frame does: a renderer would draw a stale box.
        var stale: [Int] = []
    }

    static func shot(_ e: Element, _ out: inout Shot, _ measurer: Measurer? = nil) {
        if e.storedStyle.hidden {
            out.frames.append(.null)
            return
        }
        if let measurer, e.kind == .text, e.frame.width > 0, let w = measurer.laidOut[ObjectIdentifier(e)] {
            let inner = max(0, e.frame.width - e.storedStyle.padding.horizontal)
            if Measurer.measure(e, w) != Measurer.measure(e, inner) { out.stale.append(out.frames.count) }
        }
        out.frames.append(e.frame)
        if e.kind == .scroll || e.kind == .hscroll { out.content.append(e.contentSize) }
        if e.kind == .fits { out.choices.append(e.fitsChoice) }
        for c in e.children { shot(c, &out, measurer) }
    }

    static func settle(_ e: Element) {
        e.dirty = []
        e.touched = false
        for c in e.children { settle(c) }
    }

    static func fresh(_ document: Document, _ state: [String: Value], _ size: CGSize) -> Shot {
        let runtime = LoomRuntime(document: document, initialState: state)
        LayoutEngine(measurer: Measurer()).layout(runtime.root, in: size)
        var out = Shot()
        shot(runtime.root, &out)
        return out
    }

    struct Outcome {
        var failure: String?
        var steps = 0
        var measures = 0
        var compiled = true
        var log: [String] = []
    }

    static func run(seed: UInt64, steps: Int, tree given: FNode? = nil, trace: Bool = false) -> Outcome {
        let text = source(given ?? tree(seed: seed))
        guard let document = try? LoomCompiler.compile(text) else { return Outcome(compiled: false) }
        let names = names()
        var state: [String: Value] = [:]
        let runtime = LoomRuntime(document: document)
        for name in names { state[name] = runtime.value(of: name) }
        let measurer = Measurer()
        let engine = LayoutEngine(measurer: measurer)
        let widths: [CGFloat] = [90, 150, 233.5, 320, 500]
        let heights: [CGFloat] = [260, 800, .infinity]
        var size = CGSize(width: 320, height: 800)
        engine.layout(runtime.root, in: size)
        settle(runtime.root)
        var gen = Generator(state: 0xbeef_0000_1234_5678 &+ seed &* 0x2545_f491_4f6c_dd1d)
        var outcome = Outcome()
        for step in 0..<steps {
            let roll = gen.next(10)
            if roll < 2 {
                size.width = gen.pick(widths)
                if gen.next(4) == 0 { size.height = gen.pick(heights) }
                if trace { outcome.log.append("step \(step): size \(size)") }
            } else {
                for _ in 0..<(1 + gen.next(roll == 9 ? 3 : 1)) {
                    let name = gen.pick(names)
                    let v = randomValue(name, &gen)
                    state[name] = v
                    runtime.set(name, v)
                    if trace { outcome.log.append("step \(step): \(name) = \(v)") }
                }
            }
            _ = runtime.flush()
            let before = engine.measureCount
            engine.layout(runtime.root, in: size)
            outcome.measures += engine.measureCount - before
            settle(runtime.root)
            var a = Shot()
            shot(runtime.root, &a, measurer)
            let b = fresh(document, state, size)
            outcome.steps = step + 1
            if a != b {
                var at = 0
                while at < min(a.frames.count, b.frames.count), a.frames[at] == b.frames[at], !a.stale.contains(at) { at += 1 }
                var kinds: [Element] = []
                func walk(_ e: Element) { kinds.append(e); if e.storedStyle.hidden { return }; for c in e.children { walk(c) } }
                walk(runtime.root)
                var path = ""
                if at < kinds.count { var x: Element? = kinds[at]; while let y = x { path = "\(y.kind)" + (path.isEmpty ? "" : ">") + path; x = y.parent } }
                runtime.root.invalidateSubtreeLayout()
                engine.layout(runtime.root, in: size)
                var full = Shot()
                shot(runtime.root, &full)
                outcome.failure = "seed \(seed) step \(step) size \(size) full-relayout-matches-fresh \(full == b) path \(path): element \(at) \(at < a.frames.count ? "\(a.frames[at])" : "-") vs fresh \(at < b.frames.count ? "\(b.frames[at])" : "-"); stale texts \(a.stale); content \(a.content) vs \(b.content); choices \(a.choices) vs \(b.choices)\n\(text)"
                return outcome
            }
        }
        return outcome
    }

    func testRandomWidthsMatchFreshLayout() throws {
        for seed in 0..<300 {
            var gen = Generator(state: 0xe8a3_3ad1_024c_137b &+ UInt64(seed) &* 0x9e37_79b9_7f4a_7c15)
            let source = Self.source(Self.tree(seed: UInt64(seed)))
            let document = try LoomCompiler.compile(source)
            let runtime = LoomRuntime(document: document)
            let measurer = Measurer()
            let engine = LayoutEngine(measurer: measurer)
            for step in 0..<32 {
                let width = CGFloat(gen.next(3200)) / 4
                let size = CGSize(width: width, height: 800)
                engine.layout(runtime.root, in: size)
                Self.settle(runtime.root)
                var result = Shot()
                Self.shot(runtime.root, &result, measurer)
                let expected = Self.fresh(document, [:], size)
                if result != expected {
                    XCTFail("seed \(seed), step \(step), width \(width)\n\(source)\n\(result) vs \(expected)")
                    break
                }
            }
        }
    }

    func testNarrowerProposalsReuseWholeBoxes() throws {
        for source in [
            "VStack { Text(\"one two\"); Text(\"three\") }.padding(4)",
            "ZStack { Text(\"one two\"); Circle().frame(width: 20, height: 20) }",
            "HStack { Text(\"one two\"); Text(\"three\") }.padding(4)",
            "VStack { HStack { Text(\"one\"); Text(\"two\") }; Text(\"three\") }"
        ] {
            let runtime = LoomRuntime(document: try LoomCompiler.compile(source))
            let engine = LayoutEngine(measurer: Measurer())
            func measure(_ width: CGFloat) -> CGSize {
                engine.size(runtime.root, CGSize(width: width, height: 800))
            }
            let wide = measure(400)
            let before = engine.measureCount
            XCTAssertEqual(measure(233.5), wide, source)
            XCTAssertEqual(measure(wide.width), wide, source)
            XCTAssertEqual(engine.measureCount, before, source)
            _ = measure(wide.width - 0.25)
            XCTAssertGreaterThan(engine.measureCount, before, source)
            let narrow = engine.measureCount
            XCTAssertEqual(measure(300), wide, source)
            XCTAssertEqual(engine.measureCount, narrow, source)
        }
    }

    func testOnlyEligibleTextConsultsTheLineBreakReport() throws {
        for modifier in ["", ".frame(width: 200)", ".frame(maxWidth: 200)", ".frame(maxWidth: .infinity)",
                         ".frame(width: \"50%\")", ".margin(4)"] {
            let document = try LoomCompiler.compile("Text(\"short\")" + modifier)
            let runtime = LoomRuntime(document: document)
            let measurer = Measurer()
            let engine = LayoutEngine(measurer: measurer)
            let proposal = CGSize(width: 400, height: 500)
            _ = engine.size(runtime.root, proposal)
            _ = engine.size(runtime.root, proposal)
            XCTAssertEqual(measurer.calls, 1, modifier)
            XCTAssertEqual(measurer.lineBreakQueries, modifier.isEmpty ? 1 : 0, modifier)
            XCTAssertEqual(runtime.root.widthRange, modifier.isEmpty ? .narrower : .exact, modifier)
        }
    }

    func testSameWidthRootEditSkipsChildScanUntilResize() throws {
        let document = try LoomCompiler.compile("""
        state label = "one"
        VStack { Text(label); Text("two") }.padding(4)
        """)
        let runtime = LoomRuntime(document: document)
        let engine = LayoutEngine(measurer: Measurer())
        let proposal = CGSize(width: 400, height: 500)
        engine.layout(runtime.root, in: proposal)
        Self.settle(runtime.root)
        XCTAssertEqual(runtime.root.widthRange, .narrower)

        runtime.set("label", .string("much longer"))
        _ = runtime.flush()
        engine.layout(runtime.root, in: proposal)
        XCTAssertEqual(runtime.root.widthRange, .exact)
        XCTAssertTrue(runtime.root.layoutChildren.allSatisfy { $0.widthRange == .narrower })

        engine.layout(runtime.root, in: CGSize(width: 350, height: 500))
        XCTAssertEqual(runtime.root.widthRange, .narrower)
        let before = engine.measureCount
        _ = engine.size(runtime.root, CGSize(width: 300, height: 500))
        XCTAssertEqual(engine.measureCount, before)
    }

    func testWrappedAndTruncatedTextsDoNotCertifyTheirParents() throws {
        for limit in [1, 2, 0] {
            let source = "VStack { Text(\"one two three four five six\").lineLimit(\(limit)) }"
            let runtime = LoomRuntime(document: try LoomCompiler.compile(source))
            let engine = LayoutEngine(measurer: Measurer())
            let size = engine.size(runtime.root, CGSize(width: 88, height: 800))
            XCTAssertLessThan(size.width, 88)
            let before = engine.measureCount
            _ = engine.size(runtime.root, CGSize(width: 87, height: 800))
            XCTAssertGreaterThan(engine.measureCount, before)
        }
    }

    func testBoundaryLosesItsRangeWhenTheSameSizeTextTruncates() throws {
        let document = try LoomCompiler.compile("""
        state label = "one"
        VStack { Text(label).lineLimit(1) }
        """)
        let runtime = LoomRuntime(document: document)
        let engine = LayoutEngine(measurer: Measurer())
        let proposal = CGSize(width: 100, height: 500)
        engine.layout(runtime.root, in: proposal)
        Self.settle(runtime.root)
        let original = runtime.root.measured
        XCTAssertEqual(runtime.root.widthRange, .narrower)

        runtime.set("label", .string("one longwordwithoutanyspaces"))
        _ = runtime.flush()
        engine.layout(runtime.root, in: proposal)
        XCTAssertEqual(runtime.root.measured, original)
        XCTAssertEqual(runtime.root.widthRange, .exact)
    }

    func testIdealRowSurvivesSeveralConstrainedProbes() throws {
        let document = try LoomCompiler.compile("""
        HStack { Text("one two three four"); Text("five six seven") }
        """)
        let runtime = LoomRuntime(document: document)
        let engine = LayoutEngine(measurer: Measurer())
        func measure(_ width: CGFloat) -> CGSize {
            engine.size(runtime.root, CGSize(width: width, height: 500))
        }
        let ideal = measure(500)
        for width in [100, 90, 80, 70] { _ = measure(CGFloat(width)) }
        let before = engine.measureCount
        XCTAssertEqual(measure(350), ideal)
        XCTAssertEqual(measure(600), ideal)
        XCTAssertEqual(engine.measureCount, before)
    }

    func testNestedBaselineRowWithCircleAfterResizing() throws {
        let doc = try LoomCompiler.compile("""
        VStack {
            HStack(spacing: 4, align: .firstBaseline) {
                HStack(spacing: 37.5, align: .firstBaseline) {
                    Text("longwordwithoutanyspaces end")
                    Circle()
                }.frame(maxWidth: .infinity)
                Text("a")
            }
        }
        """)
        let runtime = LoomRuntime(document: doc)
        let engine = LayoutEngine(measurer: Measurer())
        let size = CGSize(width: 320, height: 800)
        for width in [size.width, 150, size.width] {
            engine.layout(runtime.root, in: CGSize(width: width, height: size.height))
            Self.settle(runtime.root)
        }
        var afterResize = Shot()
        Self.shot(runtime.root, &afterResize)
        XCTAssertEqual(afterResize, Self.fresh(doc, [:], size))
    }

    func testRandomTreesAndEditsLayOutLikeAFreshRuntime() {
        let env = ProcessInfo.processInfo.environment
        if let m = env["RELAYOUT_FUZZ_MINIMIZE"], let seed = UInt64(m) {
            var best = RelayoutFuzzTests.tree(seed: seed)
            var outcome = RelayoutFuzzTests.run(seed: seed, steps: 120, tree: best)
            guard outcome.failure != nil else { return print("seed \(seed) passes") }
            var shrinking = true
            while shrinking {
                shrinking = false
                for candidate in RelayoutFuzzTests.reductions(best) {
                    let o = RelayoutFuzzTests.run(seed: seed, steps: 120, tree: candidate)
                    if o.compiled, o.failure != nil {
                        best = candidate
                        outcome = o
                        shrinking = true
                        break
                    }
                }
            }
            outcome = RelayoutFuzzTests.run(seed: seed, steps: 120, tree: best, trace: true)
            let reason = outcome.failure?.split(separator: "\n").first.map(String.init) ?? ""
            let report: [String] = ["MINIMIZED seed \(seed)", RelayoutFuzzTests.source(best), outcome.log.joined(separator: "\n"), reason]
            print(report.joined(separator: "\n"))
            return
        }
        let seeds = Int(env["RELAYOUT_FUZZ_SEEDS"] ?? "") ?? 300
        let first = Int(env["RELAYOUT_FUZZ_FIRST"] ?? "") ?? 0
        let steps = Int(env["RELAYOUT_FUZZ_STEPS"] ?? "") ?? 120
        var compiled = 0, failures = 0, measures = 0
        for seed in first..<(first + seeds) {
            let outcome = RelayoutFuzzTests.run(seed: UInt64(seed), steps: steps)
            guard outcome.compiled else { continue }
            compiled += 1
            measures += outcome.measures
            if let failure = outcome.failure {
                failures += 1
                if failures <= 3 { XCTFail(failure) }
                if env["RELAYOUT_FUZZ_REPORT"] != nil { print("FAIL " + (failure.split(separator: "\n").first.map(String.init) ?? "")) }
            }
        }
        if env["RELAYOUT_FUZZ_REPORT"] != nil { print("relayout fuzz: \(compiled) trees, \(failures) failed, \(measures) measures") }
        XCTAssertGreaterThan(compiled, seeds * 9 / 10)
        XCTAssertEqual(failures, 0)
    }
}
