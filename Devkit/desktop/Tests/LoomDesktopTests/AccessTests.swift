@testable import LoomDesktop
import LoomCompiler
import XCTest

final class AccessTests: XCTestCase {
    private let size = CGSize(width: 300, height: 200)
    private var events: [String] = []

    private func open(_ source: String) throws -> Screen {
        let screen = try Screen(document: LoomCompiler.compile(source), title: "", size: size, state: [:])
        screen.emitted = { name, args in
            self.events.append(([name] + args.map(\.text)).joined(separator: " "))
            return true
        }
        screen.frame(size, scale: 1, time: 0)
        return screen
    }

    private func perform(_ screen: Screen, _ label: String, _ action: Access.Action, value: Double = .nan, text: String = "") throws {
        let node = try XCTUnwrap(screen.accessNodes().first { $0.label == label })
        screen.perform(node, action, value: value, text: text)
        screen.frame(size, scale: 1, time: 0)
    }

    func testRowReadsItsTextsAndHidesDecoration() throws {
        let screen = try open("""
        state on = true
        VStack {
            HStack { Text("Wi-Fi"); Text("Home"); Text("›") }.onTap { emit("open") }
            HStack { Text("Sound"); Toggle(isOn: $on) }.onTap { on = !on }
            Text("hidden").accessibility(role: "none")
            Image("trash").onTap { emit("delete") }.accessibilityLabel("Delete")
        }
        """)
        let nodes = screen.accessNodes()
        XCTAssertEqual(nodes.map(\.label), ["Wi-Fi", "Sound", "Delete"])
        XCTAssertEqual(nodes.map(\.role), [.button, .toggle, .button])
        XCTAssertEqual(nodes[0].value, "Home")
        XCTAssertEqual(nodes[1].on, true)
        try perform(screen, "Wi-Fi", .press)
        try perform(screen, "Sound", .press)
        XCTAssertEqual(events, ["open"])
        XCTAssertEqual(screen.accessNodes()[1].on, false)
    }

    func testPlainLabelsAndFormattedLinks() throws {
        let screen = try open("""
        VStack {
            Text("  [Hello](url) 👋  ")
            Text("   ")
            Text("[Rules](https://example.com/rules)").markdown()
            Text(spans: [["text": "Help", "link": "https://example.com/help"]])
        }
        """)
        let nodes = screen.accessNodes()
        XCTAssertEqual(nodes.map(\.label), ["[Hello](url) 👋", "Rules", "Help"])
        XCTAssertEqual(nodes.map(\.role), [.text, .link, .link])
        XCTAssertEqual(nodes.map(\.link), [nil, "https://example.com/rules", "https://example.com/help"])
    }

    func testTextsAreReadWithoutTheSpaceAroundThem() throws {
        let screen = try open("""
        VStack {
            Text("  Zürich\u{a0}")
            Text("\u{3000}Привет 👋 ")
            Text("[Terms](https://telegram.org/tos) ", markdown: true)
            HStack { Text(" Chat \u{2003}"); Text(" 12 › ") }.onTap { emit("open") }
            Text(" \u{2003} ")
        }
        """)
        let nodes = screen.accessNodes()
        XCTAssertEqual(nodes.map(\.label), ["Zürich", "Привет 👋", "Terms", "Chat"])
        XCTAssertEqual(nodes.map(\.role), [.text, .text, .link, .button])
        XCTAssertEqual(nodes.map(\.link), [nil, nil, "https://telegram.org/tos", nil])
        XCTAssertEqual(nodes[3].value, "12")
    }

    func testControlsReportAndTakeValues() throws {
        let screen = try open("""
        state volume = 40
        state name = "Ann"
        state secret = "pass"
        VStack {
            Slider(value: $volume, min: 0, max: 100, step: 10).accessibilityLabel("Volume")
            TextField("Name", text: $name)
            TextField("Password", text: $secret).secure()
        }
        """)
        try perform(screen, "Volume", .increment)
        XCTAssertEqual(screen.accessNodes()[0].range?.value, 50)
        try perform(screen, "Volume", .edit, value: 500)
        XCTAssertEqual(screen.accessNodes()[0].range?.value, 100)
        try perform(screen, "Name", .edit, text: "Bob")
        let nodes = screen.accessNodes()
        XCTAssertEqual(nodes[1].value, "Bob")
        XCTAssertTrue(nodes[1].focused)
        XCTAssertEqual(nodes[2].role, .secret)
        XCTAssertEqual(nodes[2].value, "")
        XCTAssertFalse(nodes[2].allowed.contains(.edit))
    }

    func testSliderAdjustmentsAccumulateBeforeRedraw() throws {
        let screen = try open("""
        state volume = 0
        Slider(value: $volume, min: 0, max: 2, step: 1).accessibilityLabel("Volume")
            .onChange { emit("changed", volume) }
        """)
        let node = try XCTUnwrap(screen.accessNodes().first { $0.label == "Volume" })
        for _ in 0..<3 { screen.perform(node, .increment, value: .nan, text: "") }
        screen.perform(node, .decrement, value: .nan, text: "")
        XCTAssertEqual(events, ["changed 1", "changed 2", "changed 1"])
    }

    func testDisabledTextLinkRejectsAccessibilityPresses() throws {
        let screen = try open("""
        state off = false
        VStack {
            Text("[Rules](https://example.com/rules)").markdown().disabled(off)
        }.onLink { emit("open", url) }
        """)
        let link = try XCTUnwrap(screen.accessNodes().first { $0.role == .link })
        XCTAssertTrue(link.allowed.contains(.press))
        screen.change(0) { $0.set("off", .bool(true)) }
        screen.frame(size, scale: 1, time: 1)
        let disabled = try XCTUnwrap(screen.accessNodes().first { $0.role == .link })
        XCTAssertFalse(disabled.enabled)
        XCTAssertFalse(disabled.allowed.contains(.press))
        screen.perform(link, .press, value: .nan, text: "")
        screen.perform(disabled, .press, value: .nan, text: "")
        XCTAssertEqual(events, [])

        screen.change(0) { $0.set("off", .bool(false)) }
        screen.frame(size, scale: 1, time: 2)
        screen.perform(disabled, .press, value: .nan, text: "")
        try perform(screen, "Rules", .press)
        XCTAssertEqual(events, ["open https://example.com/rules"])
    }

    func testDisabledAndRemovedViewsRefuseActions() throws {
        let screen = try open("""
        state shown = true
        VStack {
            Button { Text("Off") }.onTap { emit("off") }.disabled(true)
            if shown { Button { Text("Gone") }.onTap { emit("gone") } }
            Button { Text("Hide") }.onTap { shown = false }
        }
        """)
        let gone = try XCTUnwrap(screen.accessNodes().first { $0.label == "Gone" })
        try perform(screen, "Hide", .press)
        screen.perform(gone, .press, value: .nan, text: "")
        XCTAssertFalse(screen.accessNodes()[0].enabled)
        XCTAssertEqual(events, [])
    }

    func testNamedActionsAndAdjustableViews() throws {
        let screen = try open("""
        state size = 5
        VStack {
            Rect().frame(width: 30, height: 30).accessibility("Brush", value: "\\(size)")
                .accessibilityAdjustable(increment: { size = size + 1 }, decrement: { size = size - 1 })
            Text("Song").accessibilityAction(["Previous", "Next"]) { emit("step", action) }
        }
        """)
        try perform(screen, "Brush", .increment)
        XCTAssertEqual(screen.accessNodes()[0].value, "6")
        XCTAssertEqual(screen.accessNodes()[1].names, ["Previous", "Next"])
        try perform(screen, "Song", .named, value: 1)
        try perform(screen, "Song", .named, value: 9)
        XCTAssertEqual(events, ["step 1"])
    }

    func testRevealScrollsToTheView() throws {
        let screen = try open("""
        ScrollView { VStack { Rect().frame(width: 10, height: 500); Text("Row").frame(width: 80, height: 40); Rect().frame(width: 10, height: 500) } }
        """)
        try perform(screen, "Row", .reveal)
        let node = try XCTUnwrap(screen.accessNodes().first { $0.label == "Row" })
        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(node.frame))
    }

    func testAnEmbeddedScreenIsReadInPlace() throws {
        let window = try open("VStack(spacing: 0) { Button(\"Back\").frame(width: 200, height: 40); Media(\"screen:child\").frame(width: 200, height: 60); TextField(\"Outer\").frame(width: 200, height: 40) }")
        let child = try open("state taps = 0\nVStack { Button(\"Send \\(taps)\").frame(width: 200, height: 30).onTap { taps += 1 }; TextField(\"Inner\").frame(width: 200, height: 30) }")
        let size = CGSize(width: 200, height: 140)
        window.embedded = { $0 == "screen:child" ? child : nil }
        window.frame(size, scale: 1, time: 0)
        let nodes = window.accessNodes()
        XCTAssertEqual(nodes.map(\.label), ["Back", "Send 0", "Inner", "Outer"])
        XCTAssertEqual(nodes[1].frame, CGRect(x: 0, y: 40, width: 200, height: 30))
        window.perform(nodes[3], .focus, value: 0, text: "")
        window.release(except: child)
        nodes[2].screen?.perform(nodes[2], .focus, value: 0, text: "")
        nodes[1].screen?.perform(nodes[1], .press, value: 0, text: "")
        window.frame(size, scale: 1, time: 0.1)
        let after = window.accessNodes()
        XCTAssertEqual(after.map(\.label), ["Back", "Send 1", "Inner", "Outer"])
        XCTAssertEqual(after.map(\.focused), [false, false, true, false])
    }

    func testASecretFieldKeepsItsText() throws {
        let screen = try open("VStack { TextField(\"Password\").secretField(\"password\").frame(width: 200, height: 40) }")
        screen.frame(CGSize(width: 200, height: 100), scale: 1, time: 0)
        screen.setText("password", "hunter")
        XCTAssertTrue(screen.focus(on: "password"))
        screen.frame(CGSize(width: 200, height: 100), scale: 1, time: 0.1)
        let node = try XCTUnwrap(screen.accessNodes().first)
        XCTAssertEqual(node.role, .secret)
        XCTAssertEqual(node.value, "")
    }

    func testBusyControlsReportOnlyAvailableActions() throws {
        let screen = try open("""
        state waiting = true
        state tab = 0
        VStack {
            VStack {
                Button("Send").onTap { emit("sent") }.accessibilityAction("Later") { emit("later") }
                Segments(titles: ["Day", "Night"], binding: $tab)
            }.busy(waiting)
            Button("Stop").onTap { waiting = false }
        }
        """)
        let nodes = screen.accessNodes()
        XCTAssertEqual(nodes.map(\.label), ["Send", "Day", "Night", "Stop"])
        for node in nodes.prefix(3) {
            XCTAssertFalse(node.enabled, node.label)
            XCTAssertTrue(node.allowed.isEmpty, node.label)
            XCTAssertTrue(node.names.isEmpty, node.label)
        }
        try perform(screen, "Send", .press)
        XCTAssertTrue(events.isEmpty)
        try perform(screen, "Stop", .press)
        let ready = screen.accessNodes()
        XCTAssertEqual(ready.first?.names, ["Later"])
        XCTAssertTrue(ready.prefix(3).allSatisfy { $0.enabled && $0.allowed.contains(.press) })
        try perform(screen, "Send", .press)
        XCTAssertEqual(events, ["sent"])
    }

    func testABusyViewBlocksTheScreenEmbeddedInIt() throws {
        let window = try open("state waiting = true\nVStack { VStack { Media(\"screen:child\").frame(width: 200, height: 100) }.busy(waiting); Button(\"Stop\").onTap { waiting = false } }")
        let child = try open("VStack { Button(\"Send\").frame(width: 200, height: 40).onTap { emit(\"send\") }.accessibilityAction(\"Later\") { emit(\"later\") } }")
        window.embedded = { $0 == "screen:child" ? child : nil }
        window.frame(size, scale: 1, time: 0)
        let waiting = try XCTUnwrap(window.accessNodes().first { $0.label == "Send" })
        XCTAssertFalse(waiting.enabled)
        XCTAssertEqual(waiting.allowed, [])
        XCTAssertEqual(waiting.names, [])
        try perform(window, "Stop", .press)
        let ready = try XCTUnwrap(window.accessNodes().first { $0.label == "Send" })
        XCTAssertTrue(ready.enabled)
        XCTAssertTrue(ready.allowed.contains(.press))
        XCTAssertEqual(ready.names, ["Later"])
    }

    func testStaticTextReadsItsValueAfterItsLabel() throws {
        let screen = try open("""
        VStack {
            HStack { Text("Total"); Text("$5") }.accessibility(role: "staticText")
            Text("$7").accessibility("Balance", role: "staticTextValue")
            Text("$9").accessibility(role: "staticTextValue")
            Text("Plain")
        }
        """)
        let nodes = screen.accessNodes()
        XCTAssertEqual(nodes.map(\.label), ["Total, $5", "Balance, $7", "$9", "Plain"])
        XCTAssertEqual(nodes.map(\.role), [.text, .text, .text, .text])
    }

    func testSensitiveTextStaysOutOfTheRowAroundIt() throws {
        let screen = try open("""
        VStack {
            HStack { Text("Code"); Text("1234").accessibility(role: "sensitive") }.onTap { emit("copy") }
            HStack { Text("Phone"); VStack { Text("5678") }.accessibility(role: "sensitive") }.onTap { emit("call") }
        }
        """)
        XCTAssertEqual(screen.accessNodes().map(\.label), ["Code", "Phone"])
        XCTAssertEqual(screen.accessNodes().map(\.value), ["", ""])
    }
}
