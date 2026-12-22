import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@_spi(LoomTools) @testable import LoomUI

final class BusyModifierTests: XCTestCase {
    var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
        LoomView.busyAnnouncementDelay = 0.25
    }

    private func makeView(_ body: String) throws -> LoomView {
        let doc = try Document(data: LoomCompiler.compile("""
        state taps = 0
        state rowTaps = 0
        state on = false
        state pending = false
        \(body)
        """).encoded())
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        return view
    }

    private func event(_ view: LoomView, _ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func click(_ view: LoomView, _ p: CGPoint) {
        view.mouseDown(with: event(view, .leftMouseDown, p))
        view.mouseUp(with: event(view, .leftMouseUp, p))
    }

    private func key(_ view: LoomView, _ characters: String, _ code: UInt16) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        view.keyDown(with: e)
    }

    private func set(_ view: LoomView, _ name: String, _ value: Value) {
        view.runtime.set(name, value)
        view.updateNow()
    }

    private let row = """
    ZStack(alignment: .topLeading) {
        HStack {
            Text("Revoke").id("title")
            Spacer()
            Toggle(value: on).onTap { taps += 10 }.id("switch")
        }.frame(width: 300, height: 44).margin(leading: 20, top: 20).onTap { rowTaps += 1 }.busy(pending).id("row")
        Rect().frame(width: 32, height: 32).margin(leading: 20, top: 100).onTap { taps += 1 }.id("other")
    }
    """

    func testABusyViewIgnoresClicksOnItselfAndItsChildren() throws {
        let view = try makeView(row)
        click(view, CGPoint(x: 60, y: 42))
        XCTAssertEqual(view.runtime.value(of: "rowTaps")?.asInt, 1)
        set(view, "pending", .bool(true))
        click(view, CGPoint(x: 60, y: 42))
        click(view, CGPoint(x: 300, y: 42))
        XCTAssertEqual(view.runtime.value(of: "rowTaps")?.asInt, 1)
        XCTAssertEqual(view.runtime.value(of: "taps")?.asInt, 0)
        click(view, CGPoint(x: 36, y: 116))
        XCTAssertEqual(view.runtime.value(of: "taps")?.asInt, 1)
        set(view, "pending", .bool(false))
        click(view, CGPoint(x: 60, y: 42))
        XCTAssertEqual(view.runtime.value(of: "rowTaps")?.asInt, 2)
    }

    func testABusyViewIgnoresKeysVoiceOverAndScriptedTaps() throws {
        let view = try makeView(row)
        set(view, "pending", .bool(true))
        let rowElement = try XCTUnwrap(view.element(id: "row"))
        view.tap(rowElement)
        view.focus(rowElement)
        key(view, " ", 49)
        key(view, "\r", 36)
        view.activate(rowElement)
        XCTAssertEqual(view.runtime.value(of: "rowTaps")?.asInt, 0)
        let toggle = try XCTUnwrap(view.element(id: "switch"))
        view.activate(toggle, flipping: toggle)
        XCTAssertEqual(view.runtime.value(of: "taps")?.asInt, 0)
    }

    func testArrowKeysDoNotMoveSlidersInABusyView() throws {
        let view = try makeView("""
        state level = 0.5
        state step = 1
        VStack {
            Slider(value: $level).frame(width: 200, height: 30).id("slider")
            StepSlider(value: step, steps: ["A", "B", "C"]).padding(h: 14, v: 12).frame(width: 200).onChange { step = newValue }.id("steps")
        }.busy(pending)
        """)
        let slider = try XCTUnwrap(view.element(id: "slider"))
        let steps = try XCTUnwrap(view.element(id: "steps"))
        set(view, "pending", .bool(true))
        for element in [slider, steps] {
            view.focus(element)
            key(view, "\u{F703}", 124)
        }
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "level"), .double(0.5))
        XCTAssertEqual(view.runtime.value(of: "step"), .int(1))
    }

    func testVoiceOverActionsRecheckTheBusyParentWhenInvoked() throws {
        let view = try makeView("""
        VStack {
            Text("Size").id("size")
                .onTap { taps += 1 }
                .onMenu { taps += 1 }
                .accessibilityAdjustable(increment: { taps += 1 }, decrement: { taps += 1 })
                .accessibilityAction("Reset") { taps += 1 }
        }.busy(pending)
        """)
        let ax = LoomAccessibilityElement()
        ax.view = view
        ax.element = try XCTUnwrap(view.element(id: "size"))
        let reset = try XCTUnwrap(ax.accessibilityCustomActions()?.first)
        set(view, "pending", .bool(true))
        XCTAssertFalse(ax.accessibilityPerformPress())
        XCTAssertFalse(ax.accessibilityPerformShowMenu())
        XCTAssertFalse(ax.accessibilityPerformIncrement())
        XCTAssertFalse(ax.accessibilityPerformDecrement())
        XCTAssertEqual(reset.handler?(), false)
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(0))
        set(view, "pending", .bool(false))
        XCTAssertTrue(ax.accessibilityPerformShowMenu())
        XCTAssertTrue(ax.accessibilityPerformIncrement())
        XCTAssertEqual(reset.handler?(), true)
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(3))
    }

    func testVoiceOverLinksWaitForTheBusyParent() throws {
        let view = try makeView("""
        VStack {
            Text("[Terms](terms)").markdown().onLink { taps += 1 }.id("terms")
        }.busy(pending)
        """)
        let ax = LoomAccessibilityElement()
        ax.view = view
        ax.element = try XCTUnwrap(view.element(id: "terms"))
        set(view, "pending", .bool(true))
        XCTAssertFalse(ax.accessibilityPerformPress())
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(0))
        set(view, "pending", .bool(false))
        XCTAssertTrue(ax.accessibilityPerformPress())
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
    }

    func testVoiceOverSegmentsWaitForTheBusyParent() throws {
        let view = try makeView("""
        VStack {
            Segments(titles: [["id": "a", "title": "One"], ["id": "b", "title": "Two"]], selected: 0)
                .onTap { taps += 1 }.onMenu { taps += 1 }.id("tabs")
        }.busy(pending)
        """)
        let tabs = try XCTUnwrap(view.element(id: "tabs"))
        let layer = try XCTUnwrap(tabs.renderObject as? SegmentsLayer)
        let item = try XCTUnwrap(layer.accessibilityItems(view: view, element: tabs, parent: view).last)
        set(view, "pending", .bool(true))
        XCTAssertFalse(item.accessibilityPerformPress())
        XCTAssertFalse(item.accessibilityPerformShowMenu())
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(0))
        set(view, "pending", .bool(false))
        XCTAssertTrue(item.accessibilityPerformPress())
        XCTAssertTrue(item.accessibilityPerformShowMenu())
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(2))
    }

    func testVoiceOverOpensTheMenuOfAParentThatIsNotBusy() throws {
        let view = try makeView("""
        VStack {
            Text("Size").busy(true).id("size")
        }.onMenu { taps += 1 }
        """)
        let ax = LoomAccessibilityElement()
        ax.view = view
        ax.element = try XCTUnwrap(view.element(id: "size"))
        XCTAssertTrue(ax.accessibilityPerformShowMenu())
        XCTAssertEqual(view.runtime.value(of: "taps"), .int(1))
    }

    func testABusyViewKeepsItsLookAndIsNotDisabled() throws {
        let view = try makeView(row)
        set(view, "pending", .bool(true))
        let rowElement = try XCTUnwrap(view.element(id: "row"))
        XCTAssertFalse(rowElement.style.disabled)
        XCTAssertEqual(rowElement.style.opacity, 1)
        let toggle = try XCTUnwrap(view.element(id: "switch"))
        XCTAssertFalse(toggle.style.disabled)
        XCTAssertTrue(toggle.isInBusySubtree)
    }

    func testVoiceOverReadsLoadingInTheValue() throws {
        let view = try makeView("""
        HStack {
            Text("Log Out All Websites")
            Spacer()
            Text("3").accessibility(role: "none")
        }.frame(width: 300, height: 44).onTap { rowTaps += 1 }.accessibility("Log Out All Websites", value: "3").busy(pending).id("row")
        """)
        let ax = LoomAccessibilityElement()
        ax.view = view
        ax.element = try XCTUnwrap(view.element(id: "row"))
        XCTAssertEqual(ax.accessibilityValue() as? String, "3")
        set(view, "pending", .bool(true))
        XCTAssertEqual(ax.accessibilityValue() as? String, "3, " + LoomView.busyLoadingText)
        XCTAssertEqual(ax.isAccessibilityEnabled(), true)
        set(view, "pending", .bool(false))
        XCTAssertEqual(ax.accessibilityValue() as? String, "3")
    }

    func testASwitchInsideABusyRowKeepsItsOnOffValue() throws {
        let view = try makeView(row)
        set(view, "pending", .bool(true))
        let ax = LoomAccessibilityElement()
        ax.view = view
        ax.element = try XCTUnwrap(view.element(id: "switch"))
        XCTAssertTrue(ax.accessibilityValue() is NSNumber)
    }

    func testAnnouncesLoadingAfterTheDelayAndDoneAtTheEnd() throws {
        LoomView.busyAnnouncementDelay = 0.05
        let view = try makeView(row)
        var spoken: [String] = []
        view.busyAnnouncer = { spoken.append($0) }
        set(view, "pending", .bool(true))
        XCTAssertEqual(spoken, [])
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertEqual(spoken, [LoomView.busyLoadingText])
        set(view, "pending", .bool(false))
        XCTAssertEqual(spoken, [LoomView.busyLoadingText, LoomView.busyDoneText])
    }

    func testAShortWaitAnnouncesNothing() throws {
        LoomView.busyAnnouncementDelay = 0.2
        let view = try makeView(row)
        var spoken: [String] = []
        view.busyAnnouncer = { spoken.append($0) }
        set(view, "pending", .bool(true))
        set(view, "pending", .bool(false))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(spoken, [])
    }

    func testAHeldSpinnerStaysAliveUntilItsTokenIsReleased() {
        var states: [Bool] = []
        weak var binding: LoomSpinnerBinding?
        var release: (() -> Void)?
        autoreleasepool {
            let spinner = LoomSpinnerBinding { states.append($0) }
            binding = spinner
            release = spinner.holdToken()
        }
        XCTAssertNotNil(binding)
        XCTAssertEqual(states, [true])
        release?()
        release?()
        XCTAssertEqual(states, [true, false])
        XCTAssertNil(binding)
    }

    func testAModifierThatWasNeverTrueSkipsTheBusyScanUntilItTurnsTrue() throws {
        let view = try makeView(row)
        XCTAssertTrue(view.runtime.hasBusy)
        XCTAssertFalse(view.runtime.hasBeenBusy)
        XCTAssertFalse(view.hasBusyElement)
        set(view, "pending", .bool(true))
        XCTAssertTrue(view.runtime.hasBeenBusy)
        XCTAssertTrue(view.hasBusyElement)
        set(view, "pending", .bool(false))
        XCTAssertFalse(view.hasBusyElement)
    }

    func testAConstantBusyModifierIsBusyFromTheFirstUpdate() throws {
        let view = try makeView(row.replacingOccurrences(of: ".busy(pending)", with: ".busy(true)"))
        XCTAssertTrue(view.runtime.hasBeenBusy)
        XCTAssertTrue(view.hasBusyElement)
        let rowElement = try XCTUnwrap(view.element(id: "row"))
        XCTAssertTrue(rowElement.style.busy)
    }

    func testDocumentsWithoutTheModifierDoNoBusyWork() throws {
        let view = try makeView(row.replacingOccurrences(of: ".busy(pending)", with: ""))
        XCTAssertFalse(view.runtime.hasBusy)
        XCTAssertFalse(view.hasBusyElement)
    }

    func testKeyboardInputIsIgnoredByCodeFieldsAndTimePickersInABusyView() throws {
        let view = try makeView("""
        state code = "12"
        state time = 600
        VStack {
            CodeField(count: 4, code: $code).frame(width: 204, height: 40).id("code")
            TimePicker(time: time).frame(width: 120, height: 30).id("time").onChange { time = newValue }
        }.busy(pending)
        """)
        let code = try XCTUnwrap(view.element(id: "code")?.renderObject as? CodeFieldLayer)
        let picker = try XCTUnwrap(view.element(id: "time")?.renderObject as? TimePickerLayer)
        set(view, "pending", .bool(true))
        let press = { (layer: LoomKeyFieldLayer, characters: String, keyCode: UInt16) in
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
            _ = layer.keyDown(event)
        }
        code.focus(2)
        press(code, "5", 23)
        picker.focus(0)
        press(picker, "2", 19)
        press(picker, "3", 20)
        view.updateNow()
        XCTAssertEqual(view.runtime.value(of: "code"), .string("12"))
        XCTAssertEqual(view.runtime.value(of: "time"), .int(600))
        XCTAssertFalse(picker.adjust(0, up: true))
    }

    func testAPressStartedBeforeBusyDoesNotApplyOnRelease() throws {
        let view = try makeView("""
        state step = 0
        state tab = 0
        VStack {
            StepSlider(value: step, steps: ["A", "B", "C"]).padding(h: 14, v: 12).frame(width: 200).onChange { step = newValue }.id("steps")
            Segments(titles: ["A", "B", "C"], binding: $tab).frame(width: 200, height: 40).id("tabs")
        }.busy(pending)
        """)
        let steps = try XCTUnwrap(view.element(id: "steps"))
        let layer = try XCTUnwrap(steps.renderObject as? StepSliderLayer)
        var commits: [DispatchWorkItem] = []
        layer.schedule = { commits.append($1) }
        let geometry = try XCTUnwrap(layer.geometry)
        let third = CGPoint(x: view.rect(of: steps).minX + geometry.center(2), y: view.rect(of: steps).minY + geometry.pressArea.midY)
        let tabs = view.renderedFrame(try XCTUnwrap(view.element(id: "tabs")))
        for point in [third, CGPoint(x: tabs.maxX - tabs.width / 6, y: tabs.midY)] {
            view.mouseDown(with: event(view, .leftMouseDown, point))
            XCTAssertTrue(layer.tracking || point != third)
            set(view, "pending", .bool(true))
            view.mouseUp(with: event(view, .leftMouseUp, point))
            for work in commits where !work.isCancelled { work.perform() }
            set(view, "pending", .bool(false))
        }
        XCTAssertEqual(view.runtime.value(of: "step"), .int(0))
        XCTAssertEqual(view.runtime.value(of: "tab"), .int(0))
    }
}
