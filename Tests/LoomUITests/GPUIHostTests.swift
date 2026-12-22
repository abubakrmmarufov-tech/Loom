#if DEBUG && os(macOS)
import AppKit
import CoreImage
import Metal
import QuartzCore
import XCTest
@testable import LoomUI

private final class RecordingRenderer: ValueTransformer {
    var calls: [[Any]] = []
    var refuses = false
    var handle: UInt64 = 7

    override func transformedValue(_ value: Any?) -> Any? {
        guard let call = value as? [Any], let name = call.first as? String else { return nil }
        calls.append(call)
        return name == "create" ? NSNumber(value: handle) : NSNumber(value: !(refuses && name == "submit"))
    }

    func count(_ name: String) -> Int { calls.filter { $0.first as? String == name }.count }
}

private final class FrameWatcher: ValueTransformer {
    weak var frame: AnyObject?
    var sizes: [Int] = []
    var ready = true

    override func transformedValue(_ value: Any?) -> Any? {
        guard let call = value as? [Any], let name = call.first as? String else { return nil }
        if name == "submit" {
            let data = call[2] as AnyObject
            frame = data
            sizes.append((data as? Data)?.count ?? 0)
        }
        if name == "ready" { return NSNumber(value: ready) }
        return name == "create" ? NSNumber(value: UInt64(7)) : NSNumber(value: true)
    }
}

final class GPUIHostTests: XCTestCase {
    private func pixels(_ root: CALayer, side: Int) throws -> [UInt8] {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
        renderer.layer = root
        renderer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        let image = try XCTUnwrap(CIImage(mtlTexture: texture, options: [.colorSpace: NSNull()]))
        let context = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        commands.commit()
        commands.waitUntilCompleted()
        let drawn = try XCTUnwrap(context.createCGImage(image, from: image.extent))
        return Array(try XCTUnwrap(drawn.dataProvider?.data) as Data)
    }

    func testTheMaskLeavesOnlyNativeRectsInBothGeometries() throws {
        for flipped in [false, true] {
            let root = CALayer()
            root.frame = CGRect(x: 0, y: 0, width: 40, height: 40)
            root.isGeometryFlipped = flipped
            root.backgroundColor = NSColor.red.cgColor
            let native = CALayer()
            native.frame = CGRect(x: 4, y: 6, width: 10, height: 8)
            native.backgroundColor = NSColor.green.cgColor
            root.addSublayer(native)
            LoomGPUINativeMask().apply([native.frame], to: root)
            let bytes = try pixels(root, side: 40)
            var green = 0, red = 0
            for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i + 3] > 0 {
                if bytes[i + 1] > 200 { green += 1 } else { red += 1 }
            }
            XCTAssertEqual(green, 80)
            XCTAssertEqual(red, 0)
        }
    }

    func testAWindowGetsOneSurfaceBelowItsContentAndSkipsUnchangedFrames() throws {
        let renderer = RecordingRenderer()
        let before = (LoomGPUIRenderer.shared, LoomGPUIHost.enabled, LoomFrameClock.assumeVisible)
        LoomGPUIRenderer.shared = renderer
        LoomGPUIHost.enabled = true
        LoomFrameClock.assumeVisible = true
        defer { (LoomGPUIRenderer.shared, LoomGPUIHost.enabled, LoomFrameClock.assumeVisible) = before }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = try XCTUnwrap(window.contentView)
        content.wantsLayer = true
        let button = NSButton(frame: CGRect(x: 20, y: 20, width: 60, height: 30))
        content.addSubview(button)
        window.orderFrontRegardless()
        LoomGPUIHost.attach(window)
        let surface = try XCTUnwrap(LoomGPUIHost.surface(for: window))
        surface.pass()
        content.superview?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        surface.pass()
        surface.pass()
        let root = try XCTUnwrap(content.layer)
        let siblings = try XCTUnwrap(root.superlayer?.sublayers)
        let index = try XCTUnwrap(siblings.firstIndex { $0 === root })
        XCTAssertTrue(siblings[index - 1] is LoomGPUISurfaceLayer)
        XCTAssertEqual((siblings[index - 1] as? LoomGPUISurfaceLayer)?.colorspace, CGColorSpace(name: CGColorSpace.sRGB))
        XCTAssertNotNil(root.mask)
        XCTAssertTrue(content.superview?.hitTest(CGPoint(x: 30, y: 30)) === button)
        XCTAssertEqual(renderer.count("create"), 1)
        XCTAssertEqual(renderer.count("submit"), 1)
        XCTAssertEqual(surface.submissions, 1)
        window.close()
        XCTAssertEqual(renderer.count("destroy"), 1)
        XCTAssertNil(root.mask)
    }

    func testARefusedFrameReplacesTheSurfaceAndWhatItHolds() throws {
        let renderer = RecordingRenderer()
        let before = (LoomGPUIRenderer.shared, LoomGPUIHost.enabled, LoomFrameClock.assumeVisible)
        LoomGPUIRenderer.shared = renderer
        LoomGPUIHost.enabled = true
        LoomFrameClock.assumeVisible = true
        defer { (LoomGPUIRenderer.shared, LoomGPUIHost.enabled, LoomFrameClock.assumeVisible) = before }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        content.wantsLayer = true
        window.orderFrontRegardless()
        LoomGPUIHost.attach(window)
        let surface = try XCTUnwrap(LoomGPUIHost.surface(for: window))
        surface.pass(at: 1)
        content.superview?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        surface.pass(at: 2)
        let box = CALayer()
        box.frame = CGRect(x: 10, y: 10, width: 32, height: 32)
        box.backgroundColor = NSColor.red.cgColor
        content.layer?.addSublayer(box)
        renderer.refuses = true
        surface.pass(at: 3)
        XCTAssertEqual(renderer.count("destroy"), 1)
        renderer.refuses = false
        surface.pass(at: 4)
        XCTAssertEqual(renderer.count("create"), 2)
        XCTAssertTrue(surface.showsFrames)
        XCTAssertNotNil(content.layer?.mask)
        let other = CALayer()
        other.frame = CGRect(x: 60, y: 10, width: 32, height: 32)
        other.backgroundColor = NSColor.blue.cgColor
        content.layer?.addSublayer(other)
        renderer.refuses = true
        surface.pass(at: 5)
        renderer.handle = 0
        surface.pass(at: 6)
        XCTAssertFalse(surface.showsFrames)
        XCTAssertNil(content.layer?.mask)
    }

    func testAStillWindowSubmitsNothingAndStopsItsClock() throws {
        let before = (LoomGPUIRenderer.shared, LoomGPUIHost.enabled, LoomFrameClock.assumeVisible)
        LoomGPUIRenderer.shared = RecordingRenderer()
        LoomGPUIHost.enabled = true
        LoomFrameClock.assumeVisible = true
        defer { (LoomGPUIRenderer.shared, LoomGPUIHost.enabled, LoomFrameClock.assumeVisible) = before }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        content.wantsLayer = true
        let box = CALayer()
        box.delegate = LoomActionlessDelegate.shared
        box.frame = CGRect(x: 20, y: 10, width: 60, height: 40)
        box.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        content.layer?.addSublayer(box)
        window.orderFrontRegardless()
        LoomGPUIHost.attach(window)
        let surface = try XCTUnwrap(LoomGPUIHost.surface(for: window))
        func settle() {
            let deadline = Date().addingTimeInterval(5)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } while surface.keepsClock && Date() < deadline
        }
        settle()
        XCTAssertFalse(surface.keepsClock)
        let still = surface.submissions
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(surface.submissions, still)
        XCTAssertFalse(surface.keepsClock)
        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = 90
        slide.duration = 0.3
        box.add(slide, forKey: "slide")
        CATransaction.flush()
        surface.pass()
        XCTAssertTrue(surface.keepsClock)
        settle()
        XCTAssertFalse(surface.keepsClock)
        XCTAssertGreaterThan(surface.submissions, still + 2)
    }

    func testAFrameWithPixelsIsReleasedOnceItIsSubmitted() throws {
        let renderer = FrameWatcher()
        let before = (LoomGPUIRenderer.shared, LoomGPUIHost.enabled, LoomFrameClock.assumeVisible)
        LoomGPUIRenderer.shared = renderer
        LoomGPUIHost.enabled = true
        LoomFrameClock.assumeVisible = true
        defer { (LoomGPUIRenderer.shared, LoomGPUIHost.enabled, LoomFrameClock.assumeVisible) = before }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        content.wantsLayer = true
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let layer = CALayer()
        layer.frame = CGRect(x: 10, y: 10, width: 32, height: 32)
        layer.contents = context.makeImage()
        content.layer?.addSublayer(layer)
        window.orderFrontRegardless()
        LoomGPUIHost.attach(window)
        let surface = try XCTUnwrap(LoomGPUIHost.surface(for: window))
        surface.pass(at: 1)
        content.superview?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        autoreleasepool {
            surface.pass(at: 2)
            XCTAssertEqual(renderer.sizes.count, 1)
            XCTAssertNil(renderer.frame)
            surface.pass(at: 3)
            surface.pass(at: 4)
            XCTAssertEqual(renderer.sizes.count, 1)
            layer.frame.origin.x += 5
            surface.pass(at: 5)
        }
        XCTAssertEqual(renderer.sizes.count, 2)
        XCTAssertGreaterThan(try XCTUnwrap(renderer.sizes.first), 64 * 64 * 4)
        XCTAssertLessThan(try XCTUnwrap(renderer.sizes.last), 64 * 64 * 4)
    }

    func testFramesWaitWhileTheRendererIsBehind() throws {
        let renderer = FrameWatcher()
        let before = (LoomGPUIRenderer.shared, LoomGPUIHost.enabled, LoomFrameClock.assumeVisible)
        LoomGPUIRenderer.shared = renderer
        LoomGPUIHost.enabled = true
        LoomFrameClock.assumeVisible = true
        defer { (LoomGPUIRenderer.shared, LoomGPUIHost.enabled, LoomFrameClock.assumeVisible) = before }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        content.wantsLayer = true
        let layer = CALayer()
        layer.backgroundColor = NSColor.red.cgColor
        layer.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        content.layer?.addSublayer(layer)
        window.orderFrontRegardless()
        LoomGPUIHost.attach(window)
        let surface = try XCTUnwrap(LoomGPUIHost.surface(for: window))
        surface.pass(at: 1)
        content.superview?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        surface.pass(at: 2)
        XCTAssertEqual(surface.submissions, 1)
        renderer.ready = false
        for step in 0 ..< 5 {
            layer.frame.origin.x = CGFloat(10 + step)
            surface.pass(at: Double(3 + step))
        }
        XCTAssertEqual(surface.submissions, 1)
        renderer.ready = true
        surface.pass(at: 8)
        surface.pass(at: 9)
        XCTAssertEqual(surface.submissions, 2)
        XCTAssertEqual(renderer.sizes.count, 2)
    }

    func testDestroyedSurfacesReleaseTheirMetalLayersBeforeTheNextCreateReturns() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["LOOM_GPUI_BUNDLE"] == nil, "needs LOOM_GPUI_BUNDLE")
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "needs Metal")
        let renderer = try XCTUnwrap(LoomGPUIRenderer.shared)
        let retired = NSHashTable<CAMetalLayer>.weakObjects()
        for _ in 0..<5 {
            try autoreleasepool {
                let layer = CAMetalLayer()
                let handle = try XCTUnwrap(renderer.transformedValue(["create", layer, 64, 64, 1]) as? NSNumber)
                XCTAssertNotEqual(handle.uint64Value, 0)
                XCTAssertTrue(retired.allObjects.isEmpty)
                retired.add(layer)
                XCTAssertEqual(renderer.transformedValue(["destroy", handle]) as? Bool, true)
                CATransaction.flush()
            }
        }
    }

    func testEmptyLayersShowTheWindowBackgroundOffscreen() throws {
        try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "needs Metal")
        let before = LoomGPUIHost.enabled
        LoomGPUIHost.enabled = false
        defer { LoomGPUIHost.enabled = before }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
        window.contentView?.wantsLayer = true
        let image = try XCTUnwrap(LoomHeadless.image(of: window))
        let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        XCTAssertEqual(Array(bytes.prefix(4)), [0, 255, 0, 255])
    }

    func testAClosedWindowReleasesItsSurfaceLayer() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["LOOM_GPUI_BUNDLE"] == nil, "needs LOOM_GPUI_BUNDLE")
        let before = (LoomGPUIHost.enabled, LoomFrameClock.assumeVisible)
        LoomGPUIHost.enabled = true
        LoomFrameClock.assumeVisible = true
        defer { (LoomGPUIHost.enabled, LoomFrameClock.assumeVisible) = before }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        weak var layer: CALayer?
        try autoreleasepool {
            window.contentView?.wantsLayer = true
            window.orderFrontRegardless()
            window.displayIfNeeded()
            LoomGPUIHost.attach(window)
            let surface = try XCTUnwrap(LoomGPUIHost.surface(for: window))
            surface.pass(at: 0)
            layer = window.contentView?.layer?.superlayer?.sublayers?.first { $0 is LoomGPUISurfaceLayer }
            XCTAssertNotNil(layer)
            window.setContentSize(CGSize(width: 260, height: 160))
            surface.pass(at: 1)
            XCTAssertEqual(surface.submissions, 2)
            window.close()
        }
        let barrier = try XCTUnwrap(LoomGPUIRenderer.call(["create", LoomGPUISurfaceLayer(), 1, 1, 1.0]) as? NSNumber)
        CATransaction.flush()
        XCTAssertNil(layer)
        XCTAssertTrue(LoomGPUIRenderer.succeeds(["destroy", barrier]))
    }

    func testARealFrameMatchesCoreAnimationOffscreen() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["LOOM_GPUI_BUNDLE"] == nil, "needs LOOM_GPUI_BUNDLE")
        let before = (LoomGPUIHost.enabled, LoomFrameClock.assumeVisible)
        LoomFrameClock.assumeVisible = true
        defer { (LoomGPUIHost.enabled, LoomFrameClock.assumeVisible) = before }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .white
        let content = try XCTUnwrap(window.contentView)
        content.wantsLayer = true
        let box = CALayer()
        box.frame = CGRect(x: 20, y: 10, width: 60, height: 40)
        box.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        content.layer?.addSublayer(box)
        window.orderFrontRegardless()
        content.superview?.wantsLayer = true
        window.displayIfNeeded()
        CATransaction.flush()
        LoomGPUIHost.enabled = false
        let reference = try XCTUnwrap(LoomHeadless.image(of: window))
        LoomGPUIHost.enabled = true
        LoomGPUIHost.attach(window)
        let surface = try XCTUnwrap(LoomGPUIHost.surface(for: window))
        surface.pass()
        XCTAssertTrue(surface.showsFrames)
        XCTAssertEqual(surface.submissions, 1)
        let mask = try XCTUnwrap(content.layer?.mask)
        XCTAssertTrue(mask.sublayers?.isEmpty ?? true)
        let drawn = try XCTUnwrap(LoomHeadless.image(of: window))
        let a = Array(try XCTUnwrap(reference.dataProvider?.data) as Data), b = Array(try XCTUnwrap(drawn.dataProvider?.data) as Data)
        XCTAssertEqual(a.count, b.count)
        XCTAssertEqual(Array(a.prefix(4)), [255, 255, 255, 255])
        XCTAssertEqual(Array(b.prefix(4)), [255, 255, 255, 255])
        XCTAssertLessThan(zip(a, b).filter { abs(Int($0) - Int($1)) > 8 }.count, 200)
        XCTAssertGreaterThan(b.indices.filter { $0 % 4 == 2 && b[$0] > 200 && b[$0 - 1] < 60 && b[$0 - 2] < 60 }.count, 9000)
        window.close()
    }
}
#endif
