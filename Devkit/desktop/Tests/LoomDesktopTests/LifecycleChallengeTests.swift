@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest


final class LifecycleChallengeTests: XCTestCase {
    private var events: [String] = []
    private var time = 0.0


    private func make(_ source: String, width: CGFloat = 200) throws -> Screen {
        events = []
        time = 0
        let size = CGSize(width: width, height: 300)
        let s = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        s.clock.uptime = { 0 }
        s.emitted = { name, args in
            self.events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        s.frame(size, scale: 1, time: 0)
        return s
    }


    private func settle(_ s: Screen, width: CGFloat = 200) -> [String] {
        for _ in 0..<3 {
            time += 0.1
            s.frame(CGSize(width: width, height: 300), scale: 1, time: time)
        }
        defer { events = [] }
        return events
    }


    func testLazyListKeepsOwnHandlers() throws {
        for handler in ["", ".onAppear { emit(\"row\", it) }"] {
            let s = try make("""
            state flag = true
            state items = [1, 2]
            VStack {
                if flag {
                    ScrollView {
                        LazyVStack {
                            for it in items key it {
                                Text("Row").frame(height: 20)\(handler)
                            }
                        }.onAppear { emit("list") }.onDisappear { emit("gone") }
                    }.frame(width: 200, height: 200)
                }
            }
            """)
            let initial = settle(s)
            XCTAssertEqual(initial.filter { $0 == "list" }, ["list"], "row handler: \(handler)")
            XCTAssertEqual(initial.filter { $0 != "list" }.sorted(), handler.isEmpty ? [] : ["row 1", "row 2"])
            s.show(["flag": .bool(false)])
            XCTAssertEqual(settle(s), ["gone"], "row handler: \(handler)")
        }
    }


    func testConditionalRowsMatchPlainStack() throws {
        for (container, open, close) in [("VStack", "", ""), ("LazyVStack", "VStack {", "}"), ("LazyVStack", "", "")] {
            let label = "\(container) \(open)"
            let s = try make("""
            state items = [1, 2]
            state showA = true
            state showB = false
            ScrollView {
                \(container) {
                    for it in items key it {
                        \(open)
                        if showA { Text("A").frame(height: 20).onAppear { emit("inA", it) }.onDisappear { emit("outA", it) } }
                        if showB { Text("B").frame(height: 20).onAppear { emit("inB", it) }.onDisappear { emit("outB", it) } }
                        \(close)
                    }
                }
            }.frame(width: 200, height: 200)
            """)
            XCTAssertEqual(settle(s).sorted(), ["inA 1", "inA 2"], "initial \(label)")
            s.show(["showA": .bool(false), "showB": .bool(true)])
            XCTAssertEqual(settle(s).sorted(), ["inB 1", "inB 2", "outA 1", "outA 2"], "swap \(label)")
            s.show(["showA": .bool(true), "showB": .bool(true)])
            XCTAssertEqual(settle(s).sorted(), ["inA 1", "inA 2"], "both \(label)")
            s.show(["showA": .bool(false), "showB": .bool(false)])
            XCTAssertEqual(settle(s).sorted(), ["outA 1", "outA 2", "outB 1", "outB 2"], "none \(label)")
        }
    }


    func testRowArgumentsAcrossReorderReplacementAndRemoval() throws {
        let s = try make("""
        state flag = true
        state items = [1, 2]
        VStack {
            if flag {
                ScrollView {
                    LazyVStack {
                        for it in items key it {
                            Text("Row").frame(height: 20)
                                .onAppear { emit("in", it) }
                                .onDisappear { emit("out", it) }
                        }
                    }
                }.frame(width: 200, height: 200)
            }
        }
        """)
        XCTAssertEqual(settle(s).sorted(), ["in 1", "in 2"])
        s.show(["items": .list([.int(2), .int(1)])])
        XCTAssertEqual(settle(s), [], "reordering creates and removes nothing")
        s.show(["items": .list([.int(3), .int(2)])])
        XCTAssertEqual(settle(s), ["out 1", "in 3"])
        s.show(["items": .list([.int(4)])])
        let replaced = settle(s)
        XCTAssertEqual(replaced.sorted(), ["in 4", "out 2", "out 3"])
        XCTAssertEqual(replaced.last, "in 4")
        s.show(["flag": .bool(false), "items": .list([.int(5)])])
        XCTAssertEqual(settle(s), ["out 4"], "removed row keeps its own argument")
        s.show(["flag": .bool(true), "items": .list([.int(5)])])
        XCTAssertEqual(settle(s), ["in 5"])
    }


    func testDuplicateKeysStayBalanced() throws {
        let s = try make("""
        state items = [1]
        ScrollView {
            LazyVStack {
                for it in items key it {
                    Text("Row").frame(height: 20)
                        .onAppear { emit("in", it) }
                        .onDisappear { emit("out", it) }
                }
            }
        }.frame(width: 200, height: 200)
        """)
        XCTAssertEqual(settle(s), ["in 1"])
        s.show(["items": .list([.int(7), .int(7)])])
        var log = settle(s)
        s.show(["items": .list([.int(7)])])
        log += settle(s)
        s.show(["items": .list([])])
        log += settle(s)
        let entered = log.filter { $0 == "in 7" }.count
        XCTAssertGreaterThanOrEqual(entered, 1)
        XCTAssertEqual(entered, log.filter { $0 == "out 7" }.count)
        XCTAssertEqual(log.filter { $0.hasSuffix(" 1") }, ["out 1"])
    }


    func testNestedAlternativesUnderRepeatedResize() throws {
        let s = try make("""
        ViewThatFits {
            HStack { Text("Large").onAppear { emit("inLarge") }.onDisappear { emit("outLarge") } }.frame(minWidth: 600)
            ViewThatFits {
                HStack { Text("Medium").onAppear { emit("inMedium") }.onDisappear { emit("outMedium") } }.frame(minWidth: 400)
                Text("Small").onAppear { emit("inSmall") }.onDisappear { emit("outSmall") }
            }
        }.onAppear { emit("root") }.onDisappear { emit("gone") }
        """, width: 700)
        XCTAssertEqual(settle(s, width: 700).sorted(), ["inLarge", "root"])
        let steps: [(CGFloat, [String])] = [
            (200, ["outLarge", "inSmall"]), (500, ["outSmall", "inMedium"]), (700, ["outMedium", "inLarge"]),
            (500, ["outLarge", "inMedium"]), (200, ["outMedium", "inSmall"]), (200, []), (700, ["outSmall", "inLarge"]),
        ]
        for (index, step) in steps.enumerated() {
            XCTAssertEqual(settle(s, width: step.0), step.1, "step \(index) at \(step.0)")
        }
    }


    func testAlternativesAroundAndInsideLazyRows() throws {
        let outer = try make("""
        state items = [1, 2]
        ViewThatFits {
            VStack {
                ScrollView {
                    LazyVStack {
                        for it in items key it {
                            Text("Row").frame(height: 20)
                                .onAppear { emit("in", it) }
                                .onDisappear { emit("out", it) }
                        }
                    }
                }.frame(width: 200, height: 200)
            }.frame(minWidth: 400)
            Text("Small").onAppear { emit("small") }.onDisappear { emit("smallOut") }
        }
        """)
        XCTAssertEqual(settle(outer), ["small"])
        outer.show(["items": .list([.int(2), .int(3)])])
        XCTAssertEqual(settle(outer), [], "rows changed inside a hidden alternative")
        XCTAssertEqual(settle(outer, width: 500).sorted(), ["in 2", "in 3", "smallOut"])
        outer.show(["items": .list([.int(3)])])
        XCTAssertEqual(settle(outer).sorted(), ["out 2", "out 3", "small"], "row edit and resize in one frame")
        XCTAssertEqual(settle(outer, width: 500).sorted(), ["in 3", "smallOut"])


        let inner = try make("""
        state items = [1]
        ScrollView {
            LazyVStack {
                for it in items key it {
                    ViewThatFits {
                        HStack { Text("Large").onAppear { emit("large", it) }.onDisappear { emit("largeOut", it) } }.frame(minWidth: 400)
                        Text("Small").onAppear { emit("small", it) }.onDisappear { emit("smallOut", it) }
                    }.frame(height: 40)
                }
            }
        }
        """)
        XCTAssertEqual(settle(inner), ["small 1"])
        XCTAssertEqual(settle(inner, width: 500).sorted(), ["large 1", "smallOut 1"])
        XCTAssertEqual(settle(inner).sorted(), ["largeOut 1", "small 1"])
    }


    func testReentrantHandlersSettleWithoutLossOrDuplicates() throws {
        let count = 6
        let states = (0..<count).map { "state s\($0) = \($0 == 0)" }
        let views = (0..<count).map { i -> String in
            let next = i + 1 < count ? "; s\(i + 1) = true" : ""
            return "if s\(i) { Text(\"Step\").onAppear { emit(\"in\", \(i))\(next) } }"
        }
        let chain = try make((states + ["VStack {"] + views + ["}"]).joined(separator: "\n"))
        XCTAssertEqual(settle(chain), (0..<count).map { "in \($0)" }, "chain longer than one frame's passes")


        let revived = try make("""
        state flag = true
        VStack {
            Text("A").onAppear { emit("a"); flag = false }
            if flag { Text("B").onAppear { emit("in") }.onDisappear { emit("out"); flag = true } }
        }
        """)
        let first = settle(revived)
        XCTAssertEqual(first.filter { $0 != "a" }, ["in", "out", "in"])
        XCTAssertEqual(first.filter { $0 == "a" }.count, 1)
        revived.show(["flag": .bool(false)])
        XCTAssertEqual(settle(revived), ["out", "in"])


        let endless = try make("""
        state flag = true
        VStack {
            if flag { Text("C").onAppear { emit("in"); flag = false }.onDisappear { emit("out"); flag = true } }
        }
        """)
        XCTAssertLessThanOrEqual(events.count, 5, "one frame must stay bounded")
        let log = settle(endless)
        XCTAssertGreaterThanOrEqual(log.count, 2)
        XCTAssertEqual(log, log.indices.map { $0 % 2 == 0 ? "in" : "out" })
    }
}
