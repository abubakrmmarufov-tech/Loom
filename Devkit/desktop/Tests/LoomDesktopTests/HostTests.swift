@testable import LoomDesktop
import LoomCompiler
import LoomCore
import XCTest

final class HostTests: XCTestCase {
    private let size = CGSize(width: 200, height: 100), point = CGPoint(x: 50, y: 50)

    private func open(_ source: String, rightToLeft: Bool = false) throws -> Screen {
        try Screen(document: try LoomCompiler.compile(source), title: "", size: size, state: [:], rightToLeft: rightToLeft)
    }

    private func click(_ screen: Screen) {
        screen.down(point, button: 0, clicks: 1, modifiers: 0)
        screen.up(point, button: 0, clicks: 1, modifiers: 0)
    }

    func testOnlyTheChosenAlternativeAppearsOnDesktop() throws {
        let screen = try open("""
        ViewThatFits {
            HStack { Text("wide").onAppear { emit("wide") }.onDisappear { emit("hideWide") } }.frame(minWidth: 500)
            Text("narrow").onAppear { emit("narrow") }.onDisappear { emit("hideNarrow") }
        }
        """)
        var events: [String] = []
        screen.emitted = { name, _ in
            events.append(name)
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(events, ["narrow"])
        let wide = CGSize(width: 600, height: 100)
        screen.frame(wide, scale: 1, time: 1)
        screen.frame(wide, scale: 1, time: 2)
        XCTAssertEqual(events, ["narrow", "hideNarrow", "wide"])
        screen.frame(size, scale: 1, time: 3)
        XCTAssertEqual(events, ["narrow", "hideNarrow", "wide", "hideWide", "narrow"])
    }

    private func geometryWidths(_ screen: Screen, _ frames: () -> Void) -> [Int] {
        screen.clock.uptime = { 0 }
        var widths: [Int] = []
        screen.emitted = { _, args in
            if let width = args.first?.asInt { widths.append(width) }
            return true
        }
        frames()
        return widths
    }

    func testGeometryReturnsToAnEarlierWindowSize() throws {
        let screen = try open("""
        state bounds = nil
        Rect().fillWidth().fillHeight().geometry($bounds).onChange { emit("width", newValue.width) }
        """)
        let widths = geometryWidths(screen) {
            for (frame, width) in [200, 400, 200, 200].enumerated() {
                screen.frame(CGSize(width: width, height: 100), scale: 1, time: Double(frame) / 60)
            }
        }
        XCTAssertEqual(widths, [200, 400, 200])
    }

    func testGeometryAcceptsALaterReturnWithoutResizingTheWindow() throws {
        let screen = try open("""
        state width = 50
        state bounds = nil
        HStack {
            Rect().frame(width: width, height: 10).geometry($bounds).onChange { emit("width", newValue.width) }
            Spacer()
        }
        """)
        let widths = geometryWidths(screen) {
            screen.frame(size, scale: 1, time: 0)
            screen.show(["width": .int(100)])
            screen.frame(size, scale: 1, time: 1)
            screen.show(["width": .int(50)])
            screen.frame(size, scale: 1, time: 2)
        }
        XCTAssertEqual(widths, [50, 100, 50])
    }

    func testGeometryFeedbackDoesNotOscillateDuringLayout() throws {
        let screen = try open("""
        state bounds = nil
        HStack {
            Rect().frame(width: bounds.width == 50 ? 100 : 50, height: 10).geometry($bounds).onChange { emit("width", newValue.width) }
            Spacer()
        }
        """)
        let widths = geometryWidths(screen) {
            screen.frame(size, scale: 1, time: 0)
            for time in [0.1, 0.5, 1, 2] { screen.frame(size, scale: 1, time: time) }
        }
        XCTAssertEqual(widths, [50, 100])
    }

    func testControlClickUsesThePlatformContextMenuGesture() throws {
        let screen = try open("""
        Rect().fillWidth().fillHeight()
            .onTap { emit("tap", contains(modifiers, "ctrl")) }
            .onMenu { emit("menu") }
        """)
        var events: [String] = []
        screen.emitted = { name, args in
            events.append(name + (args.first.map { " " + $0.text } ?? ""))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        click(screen)
        screen.down(point, button: 0, clicks: 1, modifiers: 2)
        screen.up(point, button: 0, clicks: 1, modifiers: 2)
        screen.down(point, button: 1, clicks: 1, modifiers: 2)
        screen.up(point, button: 1, clicks: 1, modifiers: 2)
        #if os(macOS)
        XCTAssertEqual(events, ["tap false", "menu", "menu"])
        #else
        XCTAssertEqual(events, ["tap false", "tap true", "menu"])
        #endif
    }

    func testThemeSwitchReusesPlainTextLayoutAndPreservesSpanColors() throws {
        let runtime = LoomRuntime(document: try LoomCompiler.compile("""
        VStack {
            Text("Hello 👋").id("plain")
            Text(spans: [["text": "one", "color": "red"], ["text": "two"]]).id("rich")
        }.font(size: 16).lineHeight(1.25).color(.accent)
        """))
        _ = runtime.flush()
        var plain: Element?, rich: Element?
        runtime.root.forEachDescendant {
            if $0.style.id == "plain" { plain = $0 }
            if $0.style.id == "rich" { rich = $0 }
        }
        let label = try XCTUnwrap(plain), formatted = try XCTUnwrap(rich)
        let type = try Typesetter(palette: Palette(file: nil, name: "Day"), images: Images(icons: nil, media: nil))
        let day = type.content(label)
        let block = type.block(label, content: day, width: 120)
        XCTAssertEqual(day.tint, type.palette.colors["accent"])
        XCTAssertEqual(block.height, 20)

        type.palette = try Palette(file: nil, name: "Night")
        let night = type.content(label)
        XCTAssertEqual(night.tint, type.palette.colors["accent"])
        XCTAssertNotEqual(night.tint, day.tint)
        XCTAssertTrue(block === type.block(label, content: night, width: 120))
        XCTAssertFalse(block === type.block(label, content: night, width: 60))
        let runs = type.content(formatted)
        XCTAssertNil(runs.tint)
        XCTAssertEqual(runs.spans.map(\.ink), [try XCTUnwrap(type.palette.colors["red"]), try XCTUnwrap(night.tint)])
        XCTAssertEqual(runs.lineHeight, 20)
    }

    func testRichTextRunBoundariesPreserveMarkByteOffsets() throws {
        let pieces = ["🎉e", "\u{301}🪁", "中"]
        let spans = Value.list([.record(["text": .string(pieces[0])]),
                                .record(["text": .string(pieces[1]), "link": .string("target")]),
                                .record(["text": .string(pieces[2]), "italic": .bool(true)])])
        let document = try LoomCompiler.compile("state runs = []; VStack { Text(spans: runs) }")
        let runtime = LoomRuntime(document: document, initialState: ["runs": spans])
        _ = runtime.flush()
        var label: Element?
        runtime.root.forEachDescendant { if $0.kind == .text { label = $0 } }
        let type = try Typesetter(palette: Palette(file: nil, name: "Day"), images: Images(icons: nil, media: nil))
        let content = type.content(try XCTUnwrap(label))
        XCTAssertEqual(content.spans.map { Array($0.text.utf8) }, pieces.map { Array($0.utf8) })
        XCTAssertEqual(content.marks.count, 1)
        let mark = try XCTUnwrap(content.marks.first)
        XCTAssertEqual(mark.link, "target")
        XCTAssertEqual(mark.start..<mark.end, 5..<11)
    }

    func testSourcesFeedTheirState() throws {
        let screen = try open("""
        import time
        state now = 0 from time.now(1000)
        Rect().fillWidth().fillHeight().onTap { emit("now", now > 0) }
        """)
        var value = ""
        screen.emitted = { value = $0 + " " + ($1.first?.text ?? ""); return true }
        screen.frame(size, scale: 1, time: 0)
        click(screen)
        XCTAssertEqual(value, "now true")
    }

    func testTheDocumentStartsWithTheDirection() throws {
        for rightToLeft in [false, true] {
            let screen = try open("""
            VStack { Rect().onAppear { emit("appeared", env.rtl) }.onChange(of: env.rtl) { emit("changed", env.rtl) } }
            """, rightToLeft: rightToLeft)
            var events: [String] = []
            screen.emitted = { events.append(([$0] + $1.map(\.text)).joined(separator: " ")); return true }
            screen.frame(size, scale: 1, time: 0)
            XCTAssertEqual(events, ["appeared \(rightToLeft)"])
        }
    }

    func testAnEmbeddedScreenTakesThePress() throws {
        let window = try open("Media(\"screen:child\").fillWidth().fillHeight()"), child = try open("Rect().fillWidth().fillHeight().onTap { emit(\"tap\") }")
        var events: [String] = []
        window.embedded = { $0 == "screen:child" ? child : nil }
        child.emitted = { name, _ in events.append(name); return true }
        window.frame(size, scale: 1, time: 0)
        click(window)
        XCTAssertEqual(events, ["tap"])
    }

    func testDocumentTokensFollowTheirStateAndTheTheme() throws {
        let screen = try open("""
        meta background = "card"
        meta tokens = ["card": "accent"]
        meta tokensState = "t"
        state t = ["card": "#ff0000"]
        Rect().fillWidth().fillHeight().onTap { t = ["card": "text"] }
        """)
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(screen.background, Ink(rgb: 0xff0000))
        click(screen)
        screen.frame(size, scale: 1, time: 1)
        XCTAssertEqual(screen.ink("card"), Ink(rgb: 0x000000))
        screen.repaint(dark: true)
        XCTAssertEqual(screen.ink("card"), Ink(rgb: 0xffffff))
        XCTAssertEqual(screen.background, Ink(rgb: 0xffffff))
    }

    private func focus(_ screen: Screen) throws -> UInt64 {
        var session: UInt64?
        screen.onFieldSync = { field, _ in session = field?.editor.sessionID }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(screen.focus(on: "input"))
        return try XCTUnwrap(session)
    }

    func testBoundTextChangeRunsOnceAfterEachCommit() throws {
        let screen = try open("""
        state name = ""
        VStack { TextField("Name", text: $name).id("input").onChange { emit("changed", name, newValue) } }
        """)
        var edits: [[String]] = []
        screen.emitted = { _, args in edits.append(args.map(\.text)); return true }
        let session = try focus(screen)
        XCTAssertTrue(screen.imeSetComposingText("に", cursor: 1, session: session))
        XCTAssertTrue(edits.isEmpty)
        XCTAssertTrue(screen.imeCommitText("日", cursor: 1, session: session))
        XCTAssertTrue(screen.imeCommitText("本", cursor: 1, session: session))
        XCTAssertEqual(edits, [["日", "日"], ["日本", "日本"]])
        screen.change(0) { XCTAssertEqual($0.userActions, 2) }
    }

    func testRepeatedInputAfterTheHandlerClearsTheField() throws {
        let screen = try open("""
        state name = ""
        TextField("Name", text: $name).id("input").onChange { emit("edit", name); name = "" }
        """)
        var edits: [String] = []
        screen.emitted = { _, args in edits.append(args.first?.text ?? ""); return true }
        _ = try focus(screen)
        screen.type("a")
        screen.type("a")
        screen.frame(size, scale: 1, time: 1)
        screen.type("a")
        XCTAssertEqual(edits, ["a", "a", "a"])
    }

    func testNextCommitUsesTheHandlersReplacementAfterABatch() throws {
        let screen = try open("""
        state name = ""
        TextField("Name", text: $name).id("input").onChange { emit("edit", name); name = "x" }
        """)
        var edits: [String] = []
        screen.emitted = { _, args in edits.append(args.first?.text ?? ""); return true }
        let session = try focus(screen)
        XCTAssertTrue(screen.imeBatch(begin: true, session: session))
        XCTAssertTrue(screen.imeCommitText("日", cursor: 1, session: session))
        XCTAssertTrue(screen.imeCommitText("本", cursor: 1, session: session))
        XCTAssertTrue(edits.isEmpty)
        XCTAssertTrue(screen.imeBatch(begin: false, session: session))
        XCTAssertTrue(screen.imeCommitText("!", cursor: 1, session: session))
        XCTAssertEqual(edits, ["日本", "x!"])
    }

    func testBoundCodeChangeSendsOnlyTheEditRecord() throws {
        let screen = try open("""
        state code = ""
        VStack { CodeField(count: 4, code: $code).id("input").onChange { emit("changed", code, newValue.code, newValue.kind) } }
        """)
        var edits: [[String]] = []
        screen.emitted = { _, args in edits.append(args.map(\.text)); return true }
        let session = try focus(screen)
        XCTAssertTrue(screen.imeCommitText("7", cursor: 1, session: session))
        screen.frame(size, scale: 1, time: 1)
        XCTAssertTrue(screen.imeDeleteSurrounding(before: 1, after: 0, codePoints: false, session: session))
        XCTAssertEqual(edits, [["7", "7", "type"], ["", "", "delete"]])
    }

    func testCodePasteReplacesAllCellsAndSubmitsOnce() throws {
        let screen = try open("""
        state code = ""
        VStack {
            CodeField(count: 4, code: $code).id("input")
                .onChange { emit("changed", code, newValue.code, newValue.kind) }
                .onTap { emit("submit", code) }
        }
        """)
        var events: [[String]] = []
        screen.emitted = { events.append([$0] + $1.map(\.text)); return true }
        let session = try focus(screen)
        XCTAssertTrue(screen.imeCommitText("9", cursor: 1, session: session))
        screen.frame(size, scale: 1, time: 1)
        screen.type("1234")
        screen.frame(size, scale: 1, time: 2)
        XCTAssertEqual(events, [["changed", "9", "9", "type"], ["changed", "1234", "1234", "paste"], ["submit", "1234"]])
        for text in ["56-78", "５６-٧٨"] {
            events.removeAll()
            screen.edit(4, session: UInt32(session), range: nil, text: text, selected: nil)
            XCTAssertEqual(events, [["changed", "5678", "5678", "paste"], ["submit", "5678"]])
        }
    }

    func testCodePasteRejectsWrongLengthWithoutChangingSelection() throws {
        let screen = try open("""
        state code = "98"
        VStack {
            CodeField(count: 4, code: $code).id("input")
                .onChange { emit("changed") }.onTap { emit("submit") }
        }
        """)
        var events: [String] = []
        screen.emitted = { name, _ in events.append(name); return true }
        let session = try focus(screen)
        XCTAssertTrue(screen.imeSetSelection(start: 0, end: 1, session: session))
        for text in ["", "abc", "123", "12345", "12⑩34"] { screen.type(text) }
        XCTAssertTrue(events.isEmpty)
        screen.onFieldSync = { field, _ in
            XCTAssertEqual(field?.edit.text, "78")
        }
        XCTAssertTrue(screen.imeCommitText("7", cursor: 1, session: session))
        XCTAssertEqual(events, ["changed"])
    }

    func testSecretCodePasteKeepsDigitsOutOfTheChangeRecord() throws {
        let screen = try open("""
        VStack {
            CodeField(count: 4).secretField("input")
                .onChange { emit("changed", newValue.kind, newValue.length, newValue.code == nil) }
        }
        """)
        var edits: [[String]] = [], submissions: [String] = []
        screen.emitted = { _, args in edits.append(args.map(\.text)); return true }
        screen.submitted = { _, value in submissions.append(value) }
        let session = try focus(screen)
        screen.edit(4, session: UInt32(session), range: nil, text: "12 34", selected: nil)
        XCTAssertEqual(edits, [["paste", "4", "true"]])
        XCTAssertEqual(submissions, ["1234"])
    }

    func testBoundSliderChangeRunsOncePerStep() throws {
        let screen = try open("""
        state volume = 0
        Slider(value: $volume, min: 0, max: 4, step: 1).frame(width: 200, height: 100)
            .onChange { emit("changed", volume, newValue) }
        """)
        var edits: [[String]] = []
        screen.emitted = { _, args in edits.append(args.map(\.text)); return true }
        screen.frame(size, scale: 1, time: 0)
        let end = CGPoint(x: 150, y: 50)
        let start = CGPoint(x: 8, y: 50)
        screen.down(point, button: 0, clicks: 1, modifiers: 0)
        screen.move(end, held: true)
        screen.move(end, held: true)
        screen.move(start, held: true)
        screen.up(start, button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(edits, [["1", "1"], ["3", "3"], ["0", "0"]])
    }

    func testPaddedVerticalSliderUsesTheKnobCentersAsItsLimits() throws {
        let screen = try open("""
        state volume = 0
        Slider(value: $volume, min: 0, max: 10, step: 1, vertical: true).padding(h: 6, v: 11)
            .frame(width: 30, height: 100).onChange { emit("volume", newValue) }
        """)
        var changes: [Int] = []
        screen.emitted = { _, args in
            if let value = args.first?.asInt { changes.append(value) }
            return true
        }
        screen.frame(CGSize(width: 30, height: 100), scale: 1, time: 0)
        let bottom = CGPoint(x: 15, y: 81), top = CGPoint(x: 15, y: 19)
        screen.down(bottom, button: 0, clicks: 1, modifiers: 0)
        screen.move(CGPoint(x: 15, y: 50), held: true)
        screen.move(top, held: true)
        screen.move(CGPoint(x: 15, y: 2), held: true)
        screen.move(bottom, held: true)
        screen.up(bottom, button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(changes, [5, 10, 0])
    }

    func testVerticalSliderWithoutKnobTravelStillAcceptsInput() throws {
        for height in [8, 16] {
            let screen = try open("""
            state volume = 0
            Slider(value: $volume, min: 0, max: 4, step: 1, vertical: true)
                .frame(width: 30, height: \(height)).onChange { emit("volume", newValue) }
            """)
            var changes: [Int] = []
            screen.emitted = { _, args in
                if let value = args.first?.asInt { changes.append(value) }
                return true
            }
            screen.frame(CGSize(width: 30, height: height), scale: 1, time: 0)
            let point = CGPoint(x: 15, y: CGFloat(height) / 4)
            screen.down(point, button: 0, clicks: 1, modifiers: 0)
            screen.up(point, button: 0, clicks: 1, modifiers: 0)
            XCTAssertEqual(changes, [3])
        }
    }

    func testSliderDragStopsAtTheMaximumBetweenSteps() throws {
        let screen = try open("""
        state volume = 0
        Slider(value: $volume, min: 0, max: 10, step: 6).frame(width: 200, height: 100)
            .onChange { emit("changed", volume, newValue) }
        """)
        var edits: [[String]] = []
        screen.emitted = { _, args in
            edits.append(args.map(\.text))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        let middle = CGPoint(x: 100, y: 50), end = CGPoint(x: 192, y: 50)
        screen.down(middle, button: 0, clicks: 1, modifiers: 0)
        screen.move(end, held: true)
        screen.move(end, held: true)
        screen.up(end, button: 0, clicks: 1, modifiers: 0)
        XCTAssertEqual(edits, [["6", "6"], ["10", "10"]])
    }

    func testBoundSegmentChangeRunsOnceBeforeTap() throws {
        let screen = try open("""
        state tab = 1
        Segments(titles: ["A", "B"], binding: $tab).frame(width: 200, height: 100)
            .onChange { emit("changed", tab, newValue) }.onTap { emit("tap") }
        """)
        var events: [String] = []
        screen.emitted = { events.append(([$0] + $1.map(\.text)).joined(separator: " ")); return true }
        screen.frame(size, scale: 1, time: 0)
        click(screen)
        click(screen)
        XCTAssertEqual(events, ["changed 0 0", "tap", "tap"])
    }

    func testBoundToggleTakesBothClicksBeforeRedraw() throws {
        let screen = try open("""
        state enabled = false
        Toggle(isOn: $enabled).frame(width: 200, height: 100).onChange { emit("changed", enabled) }
        """)
        var events: [String] = []
        screen.emitted = { _, args in events.append(args.first?.text ?? ""); return true }
        screen.frame(size, scale: 1, time: 0)
        click(screen)
        click(screen)
        XCTAssertEqual(events, ["true", "false"])
    }

    func testAnEditMenuInAnEmbeddedScreenTakesItsOwnPresses() throws {
        let window = try open("VStack { Rect().frame(width: 200, height: 20); Media(\"screen:child\").fillWidth().fillHeight() }")
        let child = try open("state text = \"word\"\nVStack { TextField(\"Name\", binding: $text).frame(width: 180, height: 30) }")
        var selected = 0
        child.onFieldSync = { field, _ in selected = field?.edit.selection.count ?? 0 }
        window.embedded = { $0 == "screen:child" ? child : nil }
        window.frame(CGSize(width: 200, height: 400), scale: 1, time: 0)
        let field = CGPoint(x: 100, y: 210)
        window.down(field, button: 1, clicks: 1, modifiers: 0)
        window.up(field, button: 1, clicks: 1, modifiers: 0)
        let menu = try XCTUnwrap(child.openMenu), row = try XCTUnwrap(menu.rows.first { $0.command == .selectAll }).frame
        XCTAssertNil(window.openMenu)
        let all = CGPoint(x: row.midX, y: row.midY + 20)
        window.down(all, button: 0, clicks: 1, modifiers: 0)
        window.up(all, button: 0, clicks: 1, modifiers: 0)
        XCTAssertNil(child.openMenu)
        window.frame(CGSize(width: 200, height: 400), scale: 1, time: 0.1)
        XCTAssertEqual(selected, 4)
        window.down(field, button: 1, clicks: 1, modifiers: 0)
        window.up(field, button: 1, clicks: 1, modifiers: 0)
        XCTAssertNotNil(child.openMenu)
        window.down(CGPoint(x: 100, y: 5), button: 0, clicks: 1, modifiers: 0)
        XCTAssertNil(child.openMenu)
    }

    func testAnImageTakesItsNaturalSizeOnceDecoded() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = folder.appendingPathComponent("page.loom"), media = folder.appendingPathComponent("media.json")
        try """
        state box = ["width": 0]
        VStack {
          Image("photo:sample").geometry($box)
          if box.width > 40 { Text("wide").onAppear { emit("wide", box.width) } }
        }
        """.write(to: page, atomically: true, encoding: .utf8)
        try "{\"photo:sample\": \"sample.png\"}".write(to: media, atomically: true, encoding: .utf8)
        let screen = try Screen(Options([page.path, "--media", media.path]))
        var state: UInt32 = 0, widths: [String] = []
        screen.images.probe = { _ in (state, CGSize(width: 80, height: 60)) }
        screen.emitted = { widths += $1.map(\.text); return true }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertEqual(widths, [])
        state = 1
        screen.frame(size, scale: 1, time: 1)
        XCTAssertEqual(widths, ["80"])
    }

    func testASecretFieldGivesItsTextOnlyToTheHost() throws {
        let screen = try open("""
        VStack { TextField("Password").secretField("password").frame(width: 200, height: 100).onChange { emit("changed", newValue.length) } }
        """)
        var submitted = "", events: [String] = []
        screen.submitted = { submitted = $0 + ":" + $1 }
        screen.emitted = { events.append(([$0] + $1.map(\.text)).joined(separator: " ")); return true }
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(screen.focus(on: "password"))
        screen.setText("password", "secret")
        screen.key("enter", modifiers: 0)
        XCTAssertEqual(submitted, "password:secret")
        XCTAssertFalse(events.joined().contains("secret"))
    }

    func testScrollIndicatorStaysInsideItsTrackAndCanBeHidden() throws {
        let screen = try open("""
        state showKnob = true
        ScrollView {
            Rect().frame(height: 400).fillWidth()
        }.fillWidth().fillHeight().scrollerInsets(top: 20, bottom: 10).scrollIndicators(showKnob)
        """)
        screen.frame(size, scale: 1, time: 0)
        let scroll = try XCTUnwrap(screen.hit(point, { $0.kind == .scroll })?.element)
        let top = try XCTUnwrap(Painter.scrollIndicator(scroll))
        XCTAssertEqual(top.minY, 22)
        XCTAssertEqual(top.height, 24)
        screen.scroll(point, dx: 0, dy: -400, precise: true)
        let bottom = try XCTUnwrap(Painter.scrollIndicator(scroll))
        XCTAssertEqual(bottom.maxY, 88)
        screen.show(["showKnob": .bool(false)])
        screen.frame(size, scale: 1, time: 1)
        let hidden = try XCTUnwrap(screen.hit(point, { $0.kind == .scroll })?.element)
        XCTAssertNil(Painter.scrollIndicator(hidden))
        screen.scroll(point, dx: 0, dy: 400, precise: true)
        XCTAssertEqual(hidden.scrollOffset.y, 0)
    }

    func testRootFieldKeepsClickFocusAcrossFrames() throws {
        let screen = try open("""
        TextField("Name").id("name").frame(width: 200, height: 100)
        """)
        screen.frame(size, scale: 1, time: 0)
        click(screen)
        XCTAssertTrue(screen.editing)
        screen.frame(size, scale: 1, time: 1)
        screen.type("a")
        screen.frame(size, scale: 1, time: 2)
        screen.type("b")
        XCTAssertEqual(screen.text("name"), "ab")
    }

    func testRootFieldAcceptsTabAndNamedFocusUntilDisabled() throws {
        let screen = try open("""
        state locked = false
        TextField("Name").id("name").disabled(locked)
        """)
        screen.frame(size, scale: 1, time: 0)
        XCTAssertTrue(screen.holds("name"))
        screen.key("tab", modifiers: 0)
        XCTAssertTrue(screen.editing)
        screen.key("escape", modifiers: 0)
        XCTAssertFalse(screen.editing)
        XCTAssertTrue(screen.focus(on: "name"))
        screen.show(["locked": .bool(true)])
        screen.frame(size, scale: 1, time: 1)
        XCTAssertFalse(screen.editing)
        XCTAssertFalse(screen.focus(on: "name"))
        screen.key("tab", modifiers: 0)
        XCTAssertFalse(screen.editing)
    }

    func testAPictureInTextFollowsTheAlignmentOfItsLine() throws {
        let screen = try open("""
        VStack {
            for side in ["start", "center", "end"] {
                Text(spans: [["text": "A longer first line\\n"], ["image": side, "text": "*"]]).textAlign(side).fillWidth()
            }
        }
        """)
        var pictures: [String: CGRect] = [:]
        screen.draw { name, _, rect in pictures[name] = rect; return true }
        let shot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: shot) }
        XCTAssertTrue(try Desktop.run(screen, Options(["pictures.loom", "--shot", shot.path])))
        XCTAssertEqual(try XCTUnwrap(pictures["start"]).minX, 0)
        XCTAssertEqual(try XCTUnwrap(pictures["center"]).midX, size.width / 2, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(pictures["end"]).maxX, size.width, accuracy: 0.01)
    }
}
