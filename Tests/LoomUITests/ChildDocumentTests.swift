import AppKit
import XCTest
@testable import LoomCompiler
@testable import LoomCore
@testable import LoomUI

final class ChildDocumentTests: XCTestCase {
    var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.contentView = nil; $0.close() }
        windows = []
    }

    private func card() throws -> Document {
        try LoomCompiler.compile("""
        state title = ""
        state taps = 0
        on bump(by) { taps += by }
        Text(title).onTap { taps += 1 }.fillWidth().fillHeight().id("title")
        """)
    }

    private func makeParent(trust: LoomTrust = .app, childTrust: LoomTrust = .user) throws -> LoomView {
        let doc = try LoomCompiler.compile("""
        state name = "Alpha"
        state shown = true
        VStack {
            Text("Wallet")
            if shown { Media("wallet.card", state: ["title": name]).frame(width: 200, height: 80).id("card") }
        }
        """)
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 200), trust: trust)
        view.childDocuments["wallet.card"] = LoomChildDocument(document: try card(), trust: childTrust)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        return view
    }

    func testTheChildDocumentIsPlacedAsAnElementWithItsOwnRuntimeAndState() throws {
        let view = try makeParent()
        let child = try XCTUnwrap(view.childView(id: "card"))
        XCTAssertTrue(child.isDescendant(of: view))
        XCTAssertFalse(child.runtime === view.runtime)
        XCTAssertEqual(child.runtime.value(of: "title"), .string("Alpha"))
        XCTAssertEqual(child.frame.size, CGSize(width: 200, height: 80))
        view.runtime.set("name", .string("Beta"))
        view.updateNow()
        XCTAssertTrue(view.childView(id: "card") === child)
        XCTAssertEqual(child.runtime.value(of: "title"), .string("Beta"))
        XCTAssertTrue(child.runtime.handle("bump", [.int(5)]))
        XCTAssertEqual(child.runtime.value(of: "taps"), .int(5))
    }

    func testTheChildNeverRunsAboveTheTrustItWasGivenOrTheParents() throws {
        XCTAssertEqual(try makeParent(trust: .app, childTrust: .user).childView(id: "card")?.trust, .user)
        XCTAssertEqual(try makeParent(trust: .user, childTrust: .app).childView(id: "card")?.trust, .user)
    }

    func testReplacingAChildDocumentShowsTheNewOne() throws {
        let view = try makeParent()
        let old = try XCTUnwrap(view.childView(id: "card"))
        view.childDocuments["wallet.card"] = LoomChildDocument(document: try LoomCompiler.compile("""
        state title = ""
        state version = 2
        Text(title)
        """))
        view.updateNow()
        let child = try XCTUnwrap(view.childView(id: "card"))
        XCTAssertFalse(child === old)
        XCTAssertFalse(old.isDescendant(of: view))
        XCTAssertEqual(child.runtime.value(of: "version"), .int(2))
    }

    func testTheChildIsRemovedWithItsElement() throws {
        let view = try makeParent()
        let child = try XCTUnwrap(view.childView(id: "card"))
        view.runtime.set("shown", .bool(false))
        view.updateNow()
        XCTAssertNil(view.childView(id: "card"))
        XCTAssertFalse(child.isDescendant(of: view))
    }

    func testThemeChangesKeepTheChildAndItsStateAndReachIt() throws {
        let view = try makeParent()
        let child = try XCTUnwrap(view.childView(id: "card"))
        XCTAssertTrue(child.runtime.handle("bump", [.int(2)]))
        view.theme = .dark
        view.updateNow()
        XCTAssertTrue(view.childView(id: "card") === child)
        XCTAssertEqual(child.runtime.value(of: "taps"), .int(2))
        XCTAssertEqual(child.theme.isDark, true)
    }

    func testAContextUpdateKeepsTheChildAndItsStateAndReachesIt() throws {
        let view = try makeParent()
        let child = try XCTUnwrap(view.childView(id: "card"))
        XCTAssertTrue(child.runtime.handle("bump", [.int(2)]))
        view.update(context: LoomUIContext(theme: .dark, localize: { $0 }))
        view.updateNow()
        XCTAssertTrue(view.childView(id: "card") === child)
        XCTAssertTrue(child.isDescendant(of: view))
        XCTAssertEqual(child.runtime.value(of: "taps"), .int(2))
        XCTAssertEqual(child.theme.isDark, true)
    }

    func testAChildWithoutAHeightTakesItsDocumentsHeight() throws {
        let doc = try LoomCompiler.compile("""
        VStack(spacing: 0) { Media("wallet.card", state: ["title": "A"]).fillWidth().id("card"); Text("below").id("below") }
        """)
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 400), trust: .app)
        view.childDocuments["wallet.card"] = LoomChildDocument(document: try LoomCompiler.compile("""
        state title = ""
        VStack(spacing: 0) { Text(title); Rect().frame(height: 120) }.fillWidth()
        """))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        let child = try XCTUnwrap(view.childView(id: "card"))
        XCTAssertEqual(child.frame.width, 300)
        XCTAssertGreaterThan(child.frame.height, 120)
        XCTAssertTrue(view.pendingChildViews.isEmpty)
    }

    func testAChildWithoutAHeightIsMeasuredAgainWhenItsStateChanges() throws {
        let doc = try LoomCompiler.compile("""
        state name = "A"
        VStack(spacing: 0) { Media("wallet.card", state: ["title": name]).fillWidth().id("card"); Text("below").id("below") }
        """)
        let view = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 300, height: 400), trust: .app)
        view.childDocuments["wallet.card"] = LoomChildDocument(document: try LoomCompiler.compile("""
        state title = ""
        VStack(spacing: 0) { Text(title).lineLimit(10) }.fillWidth()
        """))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        let child = try XCTUnwrap(view.childView(id: "card"))
        let below = try XCTUnwrap(view.element(id: "below"))
        let height = child.frame.height
        view.runtime.set("name", .string(String(repeating: "wrapping title ", count: 12)))
        view.updateNow()
        XCTAssertGreaterThan(child.frame.height, height)
        XCTAssertEqual(view.unposedFrameInRoot(below).minY, child.convert(child.bounds, to: view).maxY, accuracy: 0.5)
        view.runtime.set("name", .string("A"))
        view.updateNow()
        XCTAssertEqual(child.frame.height, height, accuracy: 0.5)
        XCTAssertEqual(view.unposedFrameInRoot(below).minY, child.convert(child.bounds, to: view).maxY, accuracy: 0.5)
    }

    private func makeHost(_ source: String, configure: (LoomChildDocument) -> Void) throws -> LoomView {
        let view = LoomView(document: try LoomCompiler.compile(source), frame: NSRect(x: 0, y: 0, width: 300, height: 200), trust: .app)
        let spec = LoomChildDocument(document: try LoomCompiler.compile("""
        state taps = 0
        ZStack {
            Rect().fill(.accent).frame(width: 20, height: 20).offset(y: -40).onTap { taps += 1 }.id("handle")
        }.frame(width: 100, height: 60)
        """))
        configure(spec)
        view.childDocuments["wallet.card"] = spec
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        windows.append(window)
        view.updateNow()
        CATransaction.flush()
        return view
    }

    func testAChildThatFollowsAncestorOpacityTakesStaticAndAnimatedOpacity() throws {
        let source = """
        state faded = false
        VStack { Media("wallet.card").frame(width: 100, height: 60).id("card") }.opacity(faded ? 0.4 : 1).animation(0.3)
        """
        let followed = try makeHost(source) { $0.followsAncestorOpacity = true }
        followed.runtime.set("faded", .bool(true))
        followed.updateNow()
        let child = try XCTUnwrap(followed.childView(id: "card"))
        XCTAssertEqual(try XCTUnwrap(child.superview?.layer).opacity, 0.4, accuracy: 0.001)
        let plain = try makeHost(source) { _ in }
        plain.runtime.set("faded", .bool(true))
        plain.updateNow()
        XCTAssertEqual(plain.childView(id: "card")?.superview?.layer?.opacity ?? 1, 1, accuracy: 0.001)
    }

    func testAChildThatFollowsAncestorTransformsKeepsTheAncestorsMatrixThroughAppKitLayout() throws {
        let source = """
        state x = 0
        VStack { Media("wallet.card").frame(width: 100, height: 60).id("card") }.transform(matrix: [1, 0, 0, 1, 30 + x, 0])
        """
        let followed = try makeHost(source) { $0.followsAncestorTransforms = true }
        XCTAssertEqual(try XCTUnwrap(followed.childView(id: "card")?.superview?.layer).transform.m41, 30, accuracy: 0.01)
        followed.runtime.set("x", .int(10))
        followed.updateNow()
        CATransaction.flush()
        XCTAssertEqual(try XCTUnwrap(followed.childView(id: "card")?.superview?.layer).transform.m41, 40, accuracy: 0.01)
        let plain = try makeHost(source) { _ in }
        XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(plain.childView(id: "card")?.superview?.layer?.transform ?? CATransform3DIdentity)))
    }

    func testAChildThatDrawsOutsideItsFrameTakesClicksOnItsOverflow() throws {
        let source = """
        VStack { Media("wallet.card").frame(width: 100, height: 60).id("card") }.frame(width: 300, height: 200)
        """
        let overflowing = try makeHost(source) { $0.drawsOutsideFrame = true }
        let child = try XCTUnwrap(overflowing.childView(id: "card"))
        let handle = try XCTUnwrap(child.element(id: "handle"))
        let frame = try XCTUnwrap(child.renderer.layerFrameInRoot(handle))
        let local = CGPoint(x: frame.midX, y: frame.midY)
        XCTAssertTrue(child.takesClick(at: local))
        let point = child.convert(local, to: overflowing.superview)
        XCTAssertFalse(child.frame.contains(overflowing.convert(point, from: overflowing.superview)))
        XCTAssertTrue(overflowing.hitTest(point) === child)
        let beside = child.convert(CGPoint(x: local.x + 60, y: local.y), to: overflowing.superview)
        XCTAssertFalse(overflowing.hitTest(beside) === child)
        let clipped = try makeHost(source) { _ in }
        let clippedChild = try XCTUnwrap(clipped.childView(id: "card"))
        XCTAssertFalse(clipped.hitTest(clippedChild.convert(local, to: clipped.superview)) === clippedChild)
    }

    func testAChildFollowingTransformsUnderAPerspectiveAncestorProjectsLikeTheAncestorAndKeepsItsRoundedClip() throws {
        let source = """
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                Media("wallet.card").frame(width: 200, height: 120).id("card")
            }.frame(width: 200, height: 120).cornerRadius(20).clip()
                .transform(matrix: [0.75, 0, 0, 0, 0, 0.75, 0, 0, 0, 0, 1, -0.0005, 25, 15, 0, 1]).id("face")
        }.frame(width: 300, height: 200)
        """
        let view = try makeHost(source) { $0.followsAncestorTransforms = true }
        let host = try XCTUnwrap(view.childView(id: "card")?.superview)
        let layer = try XCTUnwrap(host.layer)
        XCTAssertFalse(CATransform3DIsIdentity(layer.transform))
        let total = view.ancestorTransform(of: try XCTUnwrap(view.element(id: "card")))
        let frame = view.unposedFrameInRoot(try XCTUnwrap(view.element(id: "card")))
        let root = try XCTUnwrap(view.layer)
        for corner in [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 0), CGPoint(x: 0, y: 120), CGPoint(x: 200, y: 120)] {
            let shown = root.convert(host.isFlipped == view.isFlipped ? corner : CGPoint(x: corner.x, y: 120 - corner.y), from: layer)
            let p = CGPoint(x: frame.minX + corner.x, y: frame.minY + corner.y)
            let w = p.x * total.m14 + p.y * total.m24 + total.m44
            XCTAssertEqual(shown.x, (p.x * total.m11 + p.y * total.m21 + total.m41) / w, accuracy: 1e-6)
            XCTAssertEqual(shown.y, (p.x * total.m12 + p.y * total.m22 + total.m42) / w, accuracy: 1e-6)
        }
        let mask = try XCTUnwrap(layer.mask as? CAShapeLayer)
        XCTAssertEqual(try XCTUnwrap(mask.path).boundingBoxOfPath.width, 200, accuracy: 1e-6)
    }

    func testAChildFollowingMotionTakesItsMatrixAndMaskKeyframesInsideARoundedClip() throws {
        let source = """
        state go = false
        ZStack {
            Media("wallet.card").frame(width: 100, height: 60)
                .keyframes(matrix: go ? [[1, 0, 0, 0, 0, 0.8, 0.6, -0.002, 0, -0.6, 0.8, 0, 10, 20, 0, 1], [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]] : [],
                           maskRect: go ? [[-1000, 20, 2000, 1000], [-1000, -1000, 2000, 2000]] : [], duration: 0.5).id("card")
        }.frame(width: 100, height: 60).cornerRadius(12).clip()
        """
        let view = try makeHost(source) { $0.followsAncestorMotion = true; $0.drawsOutsideFrame = true }
        view.runtime.set("go", .bool(true))
        view.updateNow()
        let layer = try XCTUnwrap(view.childView(id: "card")?.superview?.layer)
        let keys = layer.animationKeys() ?? []
        XCTAssertTrue(keys.contains { ($0.hasPrefix(LoomNativeFollow.keyPrefix)) && (layer.animation(forKey: $0) as? CAKeyframeAnimation)?.keyPath == "transform" })
        XCTAssertEqual(layer.mask?.name, LoomNativeFollow.clipMaskName)
        XCTAssertNotNil(LoomKeyframeGeometry.mask(of: layer)?.animation(forKey: LoomKeyframeGeometry.maskKey))
        view.updateNow()
        XCTAssertEqual(layer.mask?.name, LoomNativeFollow.clipMaskName)
        XCTAssertNotNil(LoomKeyframeGeometry.mask(of: layer))
        view.runtime.set("go", .bool(false))
        view.updateNow()
        XCTAssertNil(LoomKeyframeGeometry.mask(of: layer))
        XCTAssertEqual(layer.mask?.name, LoomNativeFollow.clipMaskName)
    }
}
