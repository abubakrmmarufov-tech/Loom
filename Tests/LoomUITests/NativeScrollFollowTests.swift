import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
import LoomCoreAnimation
@testable import LoomUI

final class NativeScrollFollowTests: XCTestCase {
    private final class SwitchControl: LoomNativeControl {
        let view: NSView = {
            let v = NSView()
            v.wantsLayer = true
            return v
        }()
        func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
    }

    private struct Scene {
        let view: LoomView
        let window: NSWindow
        let scroll: Element
        let layer: ScrollLayer
    }

    private struct Measure {
        var frames = 0
        var natives = 0
        var drift: CGFloat = 0
        var clip: CGFloat = 0
        var restDrift: CGFloat = 0

        mutating func add(_ sample: (drift: CGFloat, clip: CGFloat, natives: Int)) {
            frames += 1
            natives = max(natives, sample.natives)
            drift = max(drift, sample.drift)
            clip = max(clip, sample.clip)
        }
    }

    private var ignoredOcclusion = false
    private let frame = 1.0 / 120
    private var clock = 1000.0

    override func setUp() {
        super.setUp()
        ignoredOcclusion = LoomView.framesIgnoreOcclusion
        LoomView.framesIgnoreOcclusion = true
        clock = 1000
    }

    override func tearDown() {
        LoomView.framesIgnoreOcclusion = ignoredOcclusion
        super.tearDown()
    }

    private func make(header: Bool = false, inset: CGFloat = 60) throws -> Scene {
        let list = """
        ScrollView {
            VStack(spacing: 0) {
                for j in range(extra) { Text("Extra \\(j)").frame(height: 40).fillWidth() }
                for i in range(80) {
                    HStack(spacing: 0) { Text("Row \\(i)"); Spacer(); Toggle(value: i % 3 == 0) }.padding(h: 14).frame(height: 40).fillWidth().id("row\\(i)")
                }
            }
        }.fillHeight().id("list")
        """
        let body = header ? "VStack(spacing: 0) {\nRect().frame(height: 50).fillWidth()\n\(list)\n}.fillWidth().fillHeight()" : list
        let source = "state extra = 0\n" + body
        let doc = try Document(data: LoomCompiler.compile(source, trust: .app).encoded())
        var context = LoomUIContext(theme: .light, localize: { $0 })
        context.nativeControls = [.toggle]
        context.makeNativeControl = { e, _ in e.kind == .toggle ? SwitchControl() : nil }
        let rect = NSRect(x: 0, y: 0, width: 300, height: 400)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LoomView(document: doc, context: context, frame: rect)
        window.contentView = view
        view.setScrollInsets(top: inset, bottom: 0)
        view.updateNow()
        view.layerScrollMotion.glide.now = { [unowned self] in self.clock }
        let scroll = try XCTUnwrap(view.element(id: "list"))
        let layer = try XCTUnwrap(scroll.renderObject as? ScrollLayer)
        return Scene(view: view, window: window, scroll: scroll, layer: layer)
    }

    private static func point(_ value: Any?, keyPath: String) -> CGPoint? {
        if keyPath == "position", let v = value as? NSValue { return v.pointValue }
        guard let n = value as? NSNumber else { return nil }
        if keyPath == "position.y" { return CGPoint(x: 0, y: n.doubleValue) }
        if keyPath == "position.x" { return CGPoint(x: n.doubleValue, y: 0) }
        return nil
    }

    private static func value(_ a: CAPropertyAnimation, at local: CFTimeInterval) -> CGPoint? {
        let path = a.keyPath ?? ""
        let speed = a.speed == 0 ? 1.0 : Double(a.speed)
        var elapsed = local - a.beginTime
        let length = a.duration / speed
        if elapsed < 0 {
            guard a.fillMode == .backwards || a.fillMode == .both else { return nil }
            elapsed = 0
        }
        if a.duration > 0, elapsed >= length {
            guard !a.isRemovedOnCompletion, a.fillMode == .forwards || a.fillMode == .both else { return nil }
            elapsed = length
        }
        if let k = a as? CAKeyframeAnimation {
            guard let values = k.values, !values.isEmpty else { return nil }
            let progress = a.duration > 0 ? min(1, elapsed * speed / a.duration) : 1
            let times = k.keyTimes?.map(\.doubleValue) ?? (0..<values.count).map { Double($0) / Double(max(1, values.count - 1)) }
            var index = 0
            for (i, t) in times.enumerated() where t <= progress + 1e-12 { index = i }
            index = min(index, values.count - 1)
            if k.calculationMode == .discrete || index + 1 >= values.count || index + 1 >= times.count {
                return point(values[index], keyPath: path)
            }
            guard let p0 = point(values[index], keyPath: path), let p1 = point(values[index + 1], keyPath: path) else { return nil }
            let f = (progress - times[index]) / max(1e-12, times[index + 1] - times[index])
            return CGPoint(x: p0.x + (p1.x - p0.x) * f, y: p0.y + (p1.y - p0.y) * f)
        }
        if let b = a as? CABasicAnimation {
            let progress = LoomResidualCurve.progress(b, elapsed: elapsed)
            guard let from = point(b.fromValue, keyPath: path) else { return nil }
            let to = point(b.toValue, keyPath: path) ?? (b.isAdditive ? .zero : from)
            return CGPoint(x: from.x + (to.x - from.x) * progress, y: from.y + (to.y - from.y) * progress)
        }
        return nil
    }

    private static func presentedShift(_ layer: CALayer, at t: CFTimeInterval) -> CGPoint {
        var shift = CGPoint.zero
        var replaced: CGPoint?
        let local = layer.convertTime(t, from: nil)
        for key in layer.animationKeys() ?? [] {
            guard let a = layer.animation(forKey: key) as? CAPropertyAnimation, let path = a.keyPath, path.hasPrefix("position"),
                  let v = value(a, at: local) else { continue }
            if a.isAdditive {
                shift.x += v.x
                shift.y += v.y
            } else if path == "position" {
                replaced = v
            }
        }
        if let replaced {
            shift.x += replaced.x - layer.position.x
            shift.y += replaced.y - layer.position.y
        }
        return shift
    }

    private static func presented(_ r: CGRect, in layer: CALayer, root: CALayer, at t: CFTimeInterval) -> (rect: CGRect, clip: CGRect)? {
        var rect = r
        var clip = CGRect.infinite
        var l = layer
        while l !== root {
            guard let s = l.superlayer else { return nil }
            let d = presentedShift(l, at: t)
            rect = l.convert(rect, to: s).offsetBy(dx: d.x, dy: d.y)
            if !clip.isInfinite, !clip.isNull { clip = l.convert(clip, to: s).offsetBy(dx: d.x, dy: d.y) }
            if s.masksToBounds { clip = clip.isInfinite ? s.bounds : clip.intersection(s.bounds) }
            l = s
        }
        return (rect, clip.isInfinite ? root.bounds : clip.intersection(root.bounds))
    }

    private static func visible(_ rect: CGRect, _ clip: CGRect) -> CGRect {
        let r = clip.isInfinite ? rect : rect.intersection(clip)
        return r.isNull || r.isEmpty ? .zero : r
    }

    private static func difference(_ a: CGRect, _ b: CGRect) -> CGFloat {
        if a == .zero, b == .zero { return 0 }
        if a == .zero || b == .zero { return max(a.height, b.height, a.width, b.width) }
        return max(abs(a.minX - b.minX), abs(a.minY - b.minY), abs(a.maxX - b.maxX), abs(a.maxY - b.maxY))
    }

    private func sample(_ s: Scene, at t: CFTimeInterval) -> (drift: CGFloat, clip: CGFloat, natives: Int) {
        s.window.displayIfNeeded()
        guard let root = s.view.layer else { return (.infinity, .infinity, 0) }
        var drift: CGFloat = 0
        var clip: CGFloat = 0
        var count = 0
        for (id, control) in s.view.natives {
            guard let e = s.view.renderer.controls[id], let placeholder = e.renderObject as? CALayer, placeholder.superlayer != nil,
                  let nativeLayer = control.view.layer, !control.view.isHiddenOrHasHiddenAncestor else { continue }
            guard let native = NativeScrollFollowTests.presented(nativeLayer.bounds, in: nativeLayer, root: root, at: t),
                  let row = NativeScrollFollowTests.presented(placeholder.bounds, in: placeholder, root: root, at: t) else {
                drift = .infinity
                continue
            }
            count += 1
            let shown = NativeScrollFollowTests.visible(native.rect, native.clip)
            let expected = NativeScrollFollowTests.visible(native.rect, row.clip)
            if NativeScrollFollowTests.visible(row.rect, row.clip) != .zero || shown != .zero {
                drift = max(drift, abs(native.rect.minY - row.rect.minY), abs(native.rect.minX - row.rect.minX))
            }
            clip = max(clip, NativeScrollFollowTests.difference(shown, expected))
        }
        return (drift, clip, count)
    }

    private func event(_ dy: CGFloat, phase: Int64, momentum: Int64 = 0, continuous: Bool = true, at time: Double) throws -> NSEvent {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: continuous ? .pixel : .line, wheelCount: 1, wheel1: Int32(dy.rounded()), wheel2: 0, wheel3: 0))
        cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous ? 1 : 0)
        cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        cg.timestamp = CGEventTimestamp(time * 1e9)
        var e = try XCTUnwrap(NSEvent(cgEvent: cg))
        if abs(e.timestamp - time) > 0.001 {
            var info = mach_timebase_info()
            mach_timebase_info(&info)
            cg.timestamp = CGEventTimestamp(time * 1e9 * Double(info.denom) / Double(info.numer))
            e = try XCTUnwrap(NSEvent(cgEvent: cg))
        }
        return e
    }

    private func send(_ s: Scene, _ dy: CGFloat, phase: Int64 = 0, momentum: Int64 = 0, continuous: Bool = true) throws {
        s.view.scrollWheel(with: try event(dy, phase: phase, momentum: momentum, continuous: continuous, at: clock), at: CGPoint(x: 150, y: 300))
    }

    private func tick(_ s: Scene, _ m: inout Measure) {
        clock += frame
        s.view.layerScrollMotion.tick(frame)
        m.add(sample(s, at: clock))
    }

    private func flick(_ s: Scene, speed: CGFloat, _ m: inout Measure) throws {
        try send(s, 0, phase: 128)
        let step = -speed * CGFloat(frame)
        for i in 0..<10 {
            clock += frame
            try send(s, step, phase: i == 0 ? 1 : 2)
            s.view.layerScrollMotion.tick(frame)
            m.add(sample(s, at: clock))
        }
        clock += frame
        try send(s, 0, phase: 4)
        m.add(sample(s, at: clock))
    }

    private func settle(_ s: Scene, _ m: inout Measure, frames: Int = 400) {
        for _ in 0..<frames {
            tick(s, &m)
            if !s.view.layerScrollMotion.glide.owned { break }
        }
        for _ in 0..<30 { tick(s, &m) }
        m.restDrift = sample(s, at: clock).drift
    }

    private func check(_ name: String, _ m: Measure, file: StaticString = #filePath, line: UInt = #line) {
        print("NATIVE-FOLLOW \(name): frames=\(m.frames) natives=\(m.natives) maxDrift=\(String(format: "%.2f", Double(m.drift))) restDrift=\(String(format: "%.2f", Double(m.restDrift))) clipError=\(String(format: "%.2f", Double(m.clip)))")
        XCTAssertGreaterThan(m.natives, 0, "\(name): natives on screen", file: file, line: line)
        XCTAssertLessThanOrEqual(m.drift, 0.5, "\(name): every frame shows each native on its row", file: file, line: line)
        XCTAssertLessThanOrEqual(m.restDrift, 0.5, "\(name): at rest each native is on its row", file: file, line: line)
        XCTAssertLessThanOrEqual(m.clip, 0.5, "\(name): natives are clipped like their rows", file: file, line: line)
    }

    func testNativesInsideAScrollLiveInItsContainerByDefault() throws {
        let s = try make()
        XCTAssertTrue(s.view.hostedViewsFollowScroll)
        let container = try XCTUnwrap(s.view.mediaContainers[ObjectIdentifier(s.scroll)])
        XCTAssertFalse(s.view.natives.isEmpty)
        XCTAssertTrue(s.view.natives.values.allSatisfy { $0.view.superview === container.document })
        XCTAssertTrue(s.layer.mirror === container.document.layer)
        var m = Measure()
        m.add(sample(s, at: clock))
        check("rest", m)
        s.window.close()
    }

    func testTurningContainersOffMovesTheNativesBackToTheView() throws {
        let s = try make()
        s.view.hostedViewsFollowScroll = false
        s.view.updateNow()
        XCTAssertFalse(s.view.natives.isEmpty)
        XCTAssertTrue(s.view.natives.values.allSatisfy { $0.view.superview === s.view })
        var m = Measure()
        m.add(sample(s, at: clock))
        XCTAssertLessThanOrEqual(m.drift, 0.5)
        s.window.close()
    }

    func testNativesMoveWithTheirRowsWhileDragging() throws {
        let s = try make()
        s.view.scroll(s.scroll, toOffset: 800, animated: false)
        var m = Measure()
        try send(s, 0, phase: 128)
        for i in 0..<40 {
            clock += frame
            try send(s, i < 20 ? -7 : 5, phase: i == 0 ? 1 : 2)
            s.view.layerScrollMotion.tick(frame)
            m.add(sample(s, at: clock))
        }
        for _ in 0..<40 {
            clock += frame
            try send(s, 0, phase: 2)
            s.view.layerScrollMotion.tick(frame)
            m.add(sample(s, at: clock))
        }
        clock += frame
        try send(s, 0, phase: 4)
        settle(s, &m)
        check("drag", m)
        s.window.close()
    }

    func testNativesMoveWithTheirRowsUnderAMouseWheel() throws {
        let s = try make()
        var m = Measure()
        for i in 0..<60 {
            if i % 2 == 0 { try send(s, i < 40 ? -1 : 1, continuous: false) }
            tick(s, &m)
        }
        settle(s, &m)
        XCTAssertGreaterThan(s.scroll.scrollOffset.y, 0)
        check("wheel", m)
        s.window.close()
    }

    func testNativesMoveWithTheirRowsThroughAFlingAndRestOnThem() throws {
        for speed: CGFloat in [1200, -1800, 3600] {
            let s = try make()
            s.view.scroll(s.scroll, toOffset: 1500, animated: false)
            var m = Measure()
            try flick(s, speed: speed, &m)
            XCTAssertTrue(s.view.layerScrollMotion.glide.owned)
            XCTAssertNotNil(s.layer.mirror?.animation(forKey: LoomLayerScrolling.glideKey), "the container carries the glide")
            settle(s, &m)
            XCTAssertFalse(s.view.layerScrollMotion.glide.owned)
            check("fling \(Int(speed))", m)
            s.window.close()
        }
    }

    func testNativesStayOnTheirRowsWhenTheSystemMomentumEndFreezesTheGlide() throws {
        let s = try make()
        s.view.scroll(s.scroll, toOffset: 1500, animated: false)
        var m = Measure()
        try flick(s, speed: 2400, &m)
        try send(s, 0, momentum: 1)
        for _ in 0..<20 { tick(s, &m) }
        clock += 0.002
        try send(s, 0, momentum: 3)
        XCTAssertFalse(s.view.layerScrollMotion.glide.owned)
        settle(s, &m)
        check("momentum end", m)
        s.window.close()
    }

    func testNativesStayOnTheirRowsWhenATouchCatchesTheGlide() throws {
        let s = try make()
        s.view.scroll(s.scroll, toOffset: 1500, animated: false)
        var m = Measure()
        try flick(s, speed: -3000, &m)
        for _ in 0..<25 { tick(s, &m) }
        clock += 0.002
        try send(s, 0, phase: 128)
        XCTAssertFalse(s.view.layerScrollMotion.glide.owned)
        for _ in 0..<5 { tick(s, &m) }
        try send(s, 0, phase: 8)
        settle(s, &m)
        check("touch catch", m)
        s.window.close()
    }

    func testNativesFollowAPullPastTheTopAndItsSpringBack() throws {
        let s = try make()
        var m = Measure()
        try send(s, 0, phase: 128)
        for i in 0..<20 {
            clock += frame
            try send(s, 9, phase: i == 0 ? 1 : 2)
            s.view.layerScrollMotion.tick(frame)
            m.add(sample(s, at: clock))
        }
        XCTAssertLessThan(s.scroll.scrollOffset.y, 0)
        clock += frame
        try send(s, 0, phase: 4)
        settle(s, &m)
        XCTAssertEqual(s.scroll.scrollOffset.y, 0)
        check("rubber band", m)
        s.window.close()
    }

    func testNativesFollowAnAnimatedProgrammaticScroll() throws {
        let s = try make()
        let display = ListTestRenderer.offscreen(s.view.layer)
        defer { withExtendedLifetime(display) {} }
        s.view.scroll(s.scroll, toOffset: 1200, animated: true)
        CATransaction.flush()
        let begin = (s.layer.content.animationKeys() ?? []).compactMap { s.layer.content.animation(forKey: $0)?.beginTime }.max() ?? 0
        XCTAssertGreaterThan(begin, 0)
        XCTAssertGreaterThan(abs(NativeScrollFollowTests.presentedShift(s.layer.content, at: begin).y), 100, "the content animates toward the target")
        var m = Measure()
        for i in 0...120 { m.add(sample(s, at: begin + Double(i) * frame)) }
        m.restDrift = sample(s, at: begin + 5).drift
        check("programmatic", m)
        s.window.close()
    }

    func testNativesFollowContentInsertedAboveDuringAGlide() throws {
        let s = try make()
        s.view.scroll(s.scroll, toOffset: 1500, animated: false)
        var m = Measure()
        try flick(s, speed: 2400, &m)
        for _ in 0..<10 { tick(s, &m) }
        s.view.runtime.set("extra", .int(3))
        s.view.updateNow()
        m.add(sample(s, at: clock))
        settle(s, &m)
        check("insert above", m)
        s.window.close()
    }

    func testNativesAboveTheScrollAreClippedByItsViewport() throws {
        let s = try make(header: true, inset: 30)
        var m = Measure()
        s.view.scroll(s.scroll, toOffset: 30, animated: false)
        m.add(sample(s, at: clock))
        try flick(s, speed: 1500, &m)
        settle(s, &m)
        check("clip under header", m)
        s.window.close()
    }
}
