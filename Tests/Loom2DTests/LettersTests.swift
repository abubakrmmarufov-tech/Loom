import XCTest
import AppKit
@testable import Loom2D
import LoomCompiler
import LoomCore
@testable import LoomUI

final class LettersTests: XCTestCase {
    override func setUp() {
        Loom2D.install()
    }

    func view(_ source: String, trust: LoomTrust = .app, size: CGSize = CGSize(width: 360, height: 300)) throws -> LoomView {
        let doc = try LoomCompiler.compile(source)
        let v = LoomView(document: doc, frame: NSRect(origin: .zero, size: size), trust: trust)
        v.updateNow()
        return v
    }

    func bubble(_ text: String, extra: String = "", modifiers: String = "") -> String {
        """
        import p2d
        state settled = 0
        on settle() { settled += 1 }
        Physics(gravity: [0, 1500]) {
            VStack(alignment: .leading) {
                Text("\(text)").font(size: 15).color("#000000").padding(h: 12, v: 8)\(modifiers).letters(\(extra)).id("msg")
                    .background("#e8f0fe").cornerRadius(16)
            }.padding(20)
        }.frame(width: 360, height: 300).background("#ffffff")
        """
    }

    func pixels(_ view: LoomView) -> [UInt8] {
        CATransaction.flush()
        let size = view.bounds.size
        let ctx = CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2, bitsPerComponent: 8, bytesPerRow: Int(size.width) * 8, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.scaleBy(x: 2, y: 2)
        view.layer!.render(in: ctx)
        return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: ctx.bytesPerRow * ctx.height))
    }

    func differing(_ a: [UInt8], _ b: [UInt8], over: Int = 2) -> Int {
        XCTAssertEqual(a.count, b.count)
        var n = 0
        var i = 0
        while i + 3 < min(a.count, b.count) {
            if (0..<4).contains(where: { abs(Int(a[i + $0]) - Int(b[i + $0])) > over }) { n += 1 }
            i += 4
        }
        return n
    }

    func text(_ v: LoomView) throws -> Element {
        try XCTUnwrap(v.element(withId: "msg"))
    }

    func testNothingExistsAtRest() throws {
        let v = try view(bubble("Hello there"))
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        XCTAssertEqual(p.stats.bodies, 0)
        XCTAssertFalse(p.stats.running)
        XCTAssertEqual(p.activeLetterSets, 0)
        XCTAssertNil(v.activeLetters(try text(v)))
        XCTAssertEqual(p.world.bodyCount, 1, "only the walls")
        #if DEBUG
        XCTAssertEqual(LoomLetters.live, 0)
        #endif
    }

    func testLetterRotationAndOffsetReachOnlyTheChosenLayer() throws {
        let v = try view(bubble("AB"))
        let letters = try XCTUnwrap(v.beginLetters(try text(v)))
        defer { letters.end() }
        let first = try XCTUnwrap(letters.layers.first)
        let second = try XCTUnwrap(letters.layers.dropFirst().first)
        let initial = first.transform
        let transform = LoomPhysicsPlugin.letterTransform(-4.5, 7, .pi / 2)
        letters.setTransform(1, transform)
        XCTAssertTrue(CATransform3DEqualToTransform(first.transform, initial))
        let moved = second.transform
        XCTAssertEqual(moved.m11, 0, accuracy: 0.000001)
        XCTAssertEqual(moved.m12, 1, accuracy: 0.000001)
        XCTAssertEqual(moved.m21, -1, accuracy: 0.000001)
        XCTAssertEqual(moved.m22, 0, accuracy: 0.000001)
        XCTAssertEqual(moved.m41, -4.5)
        XCTAssertEqual(moved.m42, 7)
        letters.setTransform(1, LoomTransform3D.identity)
        XCTAssertTrue(CATransform3DIsIdentity(second.transform))
    }

    func testLettersAtIdentityMatchTheStaticText() throws {
        let v = try view(bubble("Kerning AV To fi, café 👍🏽 שלום"))
        let before = pixels(v)
        let letters = try XCTUnwrap(v.beginLetters(try text(v)))
        XCTAssertGreaterThan(letters.count, 20)
        let lettered = pixels(v)
        XCTAssertEqual(differing(before, lettered), 0, "letters at rest cover the static text's pixels (only overlapping antialiased edges may differ)")
        letters.setTransform(0, CATransform3DMakeTranslation(0, -40, 0))
        XCTAssertGreaterThan(differing(before, pixels(v)), 20, "a moved letter shows")
        letters.end()
        XCTAssertFalse(letters.isActive)
        XCTAssertEqual(differing(before, pixels(v), over: 0), 0, "the static text is back, byte for byte")
    }

    func testClustersStayWhole() throws {
        let v = try view(bubble("e\u{301}👍🏽👨‍👩‍👧"))
        let letters = try XCTUnwrap(v.beginLetters(try text(v)))
        XCTAssertEqual(letters.count, 3, "a combining mark, a skin-tone emoji and a ZWJ family are one letter each")
        letters.end()
    }

    func testSpacesMakeNoLetters() throws {
        let v = try view(bubble("a b  c"))
        let letters = try XCTUnwrap(v.beginLetters(try text(v)))
        XCTAssertEqual(letters.count, 3)
        letters.end()
    }

    func testJumpSettlesBackPixelExactAndStops() throws {
        let v = try view(bubble("Hover me and watch the letters jump"))
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        let before = pixels(v)
        let restBodies = p.world.bodyCount
        p.perform("p2d.jump", [.string("msg")])
        XCTAssertEqual(p.activeLetterSets, 1)
        XCTAssertGreaterThan(p.letterBodies, 20)
        XCTAssertTrue(p.stats.running)
        for _ in 0..<12 { p.tick(1 / 120) }
        XCTAssertGreaterThan(differing(before, pixels(v)), 50, "letters are in the air")
        var frames = 0
        while p.stats.running && frames < 120 * 10 {
            p.tick(1 / 120)
            frames += 1
        }
        XCTAssertFalse(p.stats.running, "frames stop once the letters are back")
        XCTAssertLessThan(frames, 120 * 7)
        XCTAssertEqual(p.activeLetterSets, 0)
        XCTAssertEqual(p.letterBodies, 0)
        XCTAssertEqual(p.world.bodyCount, restBodies + 1, "only the static ground body the springs used stays")
        XCTAssertNil(v.activeLetters(try text(v)))
        XCTAssertEqual(v.runtime.value(of: "settled")?.asDouble, 1)
        v.updateNow()
        XCTAssertEqual(differing(before, pixels(v), over: 0), 0, "0 px against the static text at rest")
    }

    func testJumpOnAPlainBodyAndOtherActionsOnLetters() throws {
        let v = try view(bubble("Push"))
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        p.perform("p2d.push", [.string("msg"), .double(0), .double(-300)])
        XCTAssertEqual(p.activeLetterSets, 1)
        for _ in 0..<6 { p.tick(1 / 120) }
        p.perform("p2d.spin", [.string("msg"), .double(200)])
        p.perform("p2d.toss", [.string("msg")])
        for _ in 0..<(120 * 8) where p.stats.running { p.tick(1 / 120) }
        XCTAssertEqual(p.activeLetterSets, 0)
    }

    func testTextChangeEndsTheLetters() throws {
        let v = try view("""
        import p2d
        state t = "One"
        Physics { Text(t).letters().id("msg") }.frame(width: 300, height: 200)
        """)
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        let restBodies = p.world.bodyCount
        p.perform("p2d.jump", [.string("msg")])
        XCTAssertEqual(p.activeLetterSets, 1)
        p.tick(1 / 120)
        v.runtime.set("t", .string("Two words"))
        v.updateNow()
        p.tick(1 / 120)
        XCTAssertEqual(p.activeLetterSets, 0, "a new text ends the letters at once")
        XCTAssertEqual(p.letterBodies, 0)
        XCTAssertLessThanOrEqual(p.world.bodyCount, restBodies + 1, "the letters' bodies are gone (a static ground body may stay)")
    }

    func testUnsupportedTextsDoNothing() throws {
        for modifiers in [".markdown(.rich)", ".underline()", ".strikethrough()"] {
            let v = try view(bubble(modifiers == ".markdown(.rich)" ? "secret ||spoiler|| here" : "plain", modifiers: modifiers))
            let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
            p.perform("p2d.jump", [.string("msg")])
            XCTAssertEqual(p.activeLetterSets, 0, modifiers)
        }
    }

    func testUntrustedLimitRefusesTooManyLetters() throws {
        let long = String(repeating: "abcdefghij", count: 25)
        let v = try view(bubble(long), trust: .untrusted, size: CGSize(width: 360, height: 300))
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        p.perform("p2d.jump", [.string("msg")])
        XCTAssertEqual(p.activeLetterSets, 0, "250 letters exceed the 200 bodies an untrusted world may hold")
    }

    func testLettersAndViewAreFreed() throws {
        weak var weakView: LoomView?
        weak var weakLetters: LoomLetters?
        try autoreleasepool {
            let v = try view(bubble("Free me"))
            let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
            p.perform("p2d.jump", [.string("msg")])
            weakLetters = v.activeLetters(try text(v))
            XCTAssertNotNil(weakLetters)
            p.tick(1 / 120)
            weakView = v
            CATransaction.flush()
        }
        XCTAssertNil(weakView)
        XCTAssertNil(weakLetters)
    }

    func testLettersFlyInAWindow() throws {
        let source = try String(contentsOfFile: #filePath.replacingOccurrences(of: "Loom2DTests/LettersTests.swift", with: "Fixtures/bubble-letters.loom"), encoding: .utf8)
        let doc = try LoomCompiler.compile(source)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let v = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 380, height: 420), trust: .app)
        window.contentView = v
        v.updateNow()
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        p.perform("p2d.jump", [.string("m2")])
        XCTAssertEqual(p.activeLetterSets, 1)
        v.updateNow()
        XCTAssertEqual(p.activeLetterSets, 1, "a render pass keeps them")
        for _ in 0..<20 { p.tick(1 / 120) }
        XCTAssertEqual(p.activeLetterSets, 1, "still flying after 20 frames")
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(p.activeLetterSets, 1, "still flying after a run loop turn")
    }

    func testCompilerRejectsUnknownLetterArguments() {
        XCTAssertThrowsError(try LoomCompiler.compile("Physics { Text(\"x\").letters(bounce: 1) }"))
        XCTAssertNoThrow(try LoomCompiler.compile("Physics { Text(\"x\").letters(hertz: 4, damping: 0.3, gravityScale: 0.5, collide: true) }"))
    }
}
