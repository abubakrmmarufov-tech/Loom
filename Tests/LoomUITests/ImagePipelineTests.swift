import AppKit
import XCTest
@testable import LoomCore
@testable import LoomUI
import LoomCompiler

final class ImagePipelineTests: XCTestCase {
    private func photo(_ w: Int = 40, _ h: Int = 20, alpha: CGFloat = 1) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: alpha))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    func testUndoOrientationRestoresEveryPixel() throws {
        let context = try XCTUnwrap(LoomRasterSpace.context(width: 3, height: 2))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let image = try XCTUnwrap(context.makeImage())
        for raw in UInt32(1)...8 {
            let orientation = try XCTUnwrap(CGImagePropertyOrientation(rawValue: raw))
            let result = try XCTUnwrap(LoomImageTransform.undoOrientation(orientation, of: image))
            let restored = try XCTUnwrap(LoomRasterSpace.context(width: 3, height: 2))
            restored.concatenate(CIImage(cgImage: result).orientationTransform(for: orientation))
            restored.draw(result, in: CGRect(x: 0, y: 0, width: result.width, height: result.height))
            XCTAssertEqual(restored.makeImage()?.dataProvider?.data as Data?, image.dataProvider?.data as Data?)
        }
    }

    func testTemplateTintPreservesAlphaAndUsesTheTargetSpace() throws {
        let mask = try XCTUnwrap(LoomRasterSpace.context(width: 3, height: 2))
        mask.setFillColor(CGColor(gray: 1, alpha: 0.5))
        mask.fill(CGRect(x: 0, y: 0, width: 1, height: 2))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let image = LoomImageTransform.tinted(try XCTUnwrap(mask.makeImage()), color: .black, space: space)
        XCTAssertEqual(image.width, 3)
        XCTAssertEqual(image.height, 2)
        XCTAssertEqual(image.colorSpace, space)
        let bytes = try XCTUnwrap(image.dataProvider?.data) as Data
        XCTAssertEqual(Int(bytes[3]), 128, accuracy: 1)
        XCTAssertEqual(bytes[7], 0)
    }

    private func drainMainQueue() {
        let done = expectation(description: "main queue drained")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    private func drain(timeout: TimeInterval = 5, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            autoreleasepool { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        }
    }

    override func setUp() {
        super.setUp()
        LoomImagePipeline.purge()
    }

    func testImagePropsCompile() throws {
        let doc = try LoomCompiler.compile("Image(\"x\").frame(width: 20, height: 20).contentMode(\"fill\").crossfade()")
        let rt = LoomRuntime(document: try Document(data: doc.encoded()))
        var image: Element? = rt.root.kind == .image ? rt.root : nil
        rt.root.forEachDescendant { if $0.kind == .image { image = $0 } }
        XCTAssertEqual(image?.style.contentMode, "fill")
        XCTAssertEqual(image?.style.crossfade, 0.2)
        XCTAssertEqual(ImageLayer.gravity("center"), .center)
        XCTAssertEqual(ImageLayer.gravity("fill"), .resizeAspectFill)
        XCTAssertEqual(ImageLayer.gravity("stretch"), .resize)
        XCTAssertEqual(ImageLayer.gravity(""), .resizeAspect)
    }

    func testOneLoadIsSharedAndCancelledWithItsLastRequest() {
        let pipeline = LoomImagePipeline()
        var starts = 0, cancels = 0
        pipeline.register("photo:") { _, _, _, _ in
            starts += 1
            return { cancels += 1 }
        }
        let a = pipeline.loadImage("photo:1", size: CGSize(width: 20, height: 20), scale: 2, options: LoomImageOptions(), update: { _, _ in })
        let b = pipeline.loadImage("photo:1", size: CGSize(width: 20, height: 20), scale: 2, options: LoomImageOptions(), update: { _, _ in })
        drainMainQueue()
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(pipeline.activeLoads, 1)
        a?.cancel()
        XCTAssertEqual(cancels, 0)
        b?.cancel()
        XCTAssertEqual(cancels, 1)
        XCTAssertEqual(pipeline.activeLoads, 0)
    }

    func testBakingLoaderGetsOptionsAndItsImageIsShownAsIs() {
        let pipeline = LoomImagePipeline()
        let baked = photo(30, 10)
        var seen: LoomImageOptions?
        pipeline.register("photo:", baking: { _, _, _, options, deliver in
            seen = options
            LoomImagePipeline.background { deliver(baked, true) }
            return nil
        })
        var shown: [CGImage] = []
        let delivered = expectation(description: "baked image delivered")
        let options = LoomImageOptions(radius: 6)
        let r = pipeline.loadImage("photo:7", size: CGSize(width: 20, height: 20), scale: 2, options: options, update: { image, _ in
            if let image {
                shown.append(image)
                delivered.fulfill()
            }
        })
        wait(for: [delivered], timeout: 5)
        XCTAssertEqual(seen, options)
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown.first?.width, 30)
        XCTAssertEqual(shown.first?.height, 10)
        XCTAssertEqual(shown.first?.dataProvider?.data as Data?, baked.dataProvider?.data as Data?)
        r?.cancel()
    }

    func testDeliveriesQueuedTogetherRunInOneMainBlock() {
        var order: [Int] = []
        var turn = 0
        var turns: Set<Int> = []
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            for i in 0 ..< 10 { LoomImagePipeline.onMain { order.append(i); turns.insert(turn) } }
            group.leave()
        }
        group.wait()
        let done = expectation(description: "main batch drained")
        DispatchQueue.main.async {
            turn += 1
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(order, Array(0 ..< 10))
        XCTAssertEqual(turns, [0])
    }

    func testRequestCancelledBeforeStartNeverLoads() {
        let pipeline = LoomImagePipeline()
        var starts = 0
        pipeline.register("photo:") { _, _, _, _ in starts += 1; return nil }
        let r = pipeline.loadImage("photo:2", size: CGSize(width: 20, height: 20), scale: 2, options: LoomImageOptions(), update: { _, _ in })
        r?.cancel()
        drainMainQueue()
        XCTAssertEqual(starts, 0)
    }

    func testStagesThenCacheHitInFirstFrame() {
        let pipeline = LoomImagePipeline()
        let raw = photo()
        var deliverStage: LoomImagePipeline.Deliver?
        pipeline.register("photo:") { _, _, _, deliver in
            deliverStage = deliver
            deliver(raw, false)
            return nil
        }
        var updates: [(Bool, Bool)] = []
        let firstStage = expectation(description: "first stage delivered")
        let finalStage = expectation(description: "final stage delivered")
        let r = pipeline.loadImage("photo:3", size: CGSize(width: 20, height: 10), scale: 2, options: LoomImageOptions(radius: 4), update: { image, animated in
            updates.append((image != nil, animated))
            if updates.count == 1 {
                firstStage.fulfill()
            } else if updates.count == 2 {
                finalStage.fulfill()
            }
        })
        wait(for: [firstStage], timeout: 5)
        deliverStage?(raw, true)
        wait(for: [finalStage], timeout: 5)
        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(updates.first?.1, false)
        XCTAssertEqual(updates.last?.1, true)
        _ = r
        var hit: CGImage?
        let again = pipeline.loadImage("photo:3", size: CGSize(width: 20, height: 10), scale: 2, options: LoomImageOptions(radius: 4), update: { image, _ in hit = image })
        XCTAssertNil(again)
        XCTAssertNotNil(hit)
        XCTAssertGreaterThan(LoomImagePipeline.cachedBytes, 0)
        LoomCaches.purge()
        XCTAssertEqual(LoomImagePipeline.cachedBytes, 0)
    }

    func testAFailedLoadIsTriedAgainByTheNextRequest() {
        let pipeline = LoomImagePipeline()
        var starts = 0
        pipeline.register("photo:") { _, _, _, deliver in
            starts += 1
            deliver(nil, true)
            return nil
        }
        for _ in 0 ..< 2 {
            let failed = expectation(description: "failure delivered")
            let request = pipeline.loadImage("photo:8", size: CGSize(width: 20, height: 20), scale: 2) { image, _ in
                XCTAssertNil(image)
                failed.fulfill()
            }
            wait(for: [failed], timeout: 5)
            request?.cancel()
        }
        XCTAssertEqual(starts, 2)
    }

    func testQueuedBakedStagesCoalesceAndPromotedRequestStartsFirst() {
        let pipeline = LoomImagePipeline()
        let blocked = expectation(description: "both workers are occupied")
        blocked.expectedFulfillmentCount = 2
        let firstWorker = DispatchSemaphore(value: 0)
        let secondWorker = DispatchSemaphore(value: 0)
        for gate in [firstWorker, secondWorker] {
            LoomImagePipeline.background {
                blocked.fulfill()
                gate.wait()
            }
        }
        defer {
            firstWorker.signal()
            secondWorker.signal()
        }
        wait(for: [blocked], timeout: 2)

        let small = photo(10, 10)
        let final = photo(30, 10)
        var deliver: [String: LoomImagePipeline.Deliver] = [:]
        pipeline.register("baked:", baking: { name, _, _, _, callback in
            deliver[name] = callback
            return nil
        })
        var updates: [String] = []
        let updatesReady = expectation(description: "both final images are delivered")
        updatesReady.expectedFulfillmentCount = 2
        let size = CGSize(width: 20, height: 20)
        let first = pipeline.loadImage("baked:first", size: size, scale: 1) { image, animated in
            XCTAssertEqual(image?.width, 30)
            XCTAssertFalse(animated)
            updates.append("first")
            updatesReady.fulfill()
        }
        let second = pipeline.loadImage("baked:second", size: size, scale: 1) { image, animated in
            XCTAssertEqual(image?.width, 30)
            XCTAssertFalse(animated)
            updates.append("second")
            updatesReady.fulfill()
        }
        XCTAssertTrue(first?.setViewportPriority(false) == true)
        XCTAssertTrue(second?.setViewportPriority(false) == true)
        drainMainQueue()
        for key in ["baked:first", "baked:second"] {
            XCTAssertNotNil(deliver[key])
            deliver[key]?(small, false)
            deliver[key]?(small, false)
            deliver[key]?(final, true)
            deliver[key]?(small, false)
        }
        XCTAssertTrue(second?.setViewportPriority(true) == true)
        firstWorker.signal()
        wait(for: [updatesReady], timeout: 2)
        XCTAssertEqual(updates, ["second", "first"])
    }

    func testCornersAreTransparentAndCentreIsOpaque() throws {
        let out = try XCTUnwrap(LoomImageTransform.apply(photo(), size: CGSize(width: 20, height: 20), scale: 2, options: LoomImageOptions(radius: 8)))
        var data = [UInt8](repeating: 0, count: out.width * out.height * 4)
        let ctx = CGContext(data: &data, width: out.width, height: out.height, bitsPerComponent: 8, bytesPerRow: out.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(out, in: CGRect(x: 0, y: 0, width: out.width, height: out.height))
        func alpha(_ x: Int, _ y: Int) -> UInt8 { data[(y * out.width + x) * 4 + 3] }
        XCTAssertEqual(alpha(0, 0), 0)
        XCTAssertEqual(alpha(out.width - 1, 0), 0)
        XCTAssertEqual(alpha(0, out.height - 1), 0)
        XCTAssertEqual(alpha(out.width - 1, out.height - 1), 0)
        XCTAssertEqual(alpha(out.width / 2, out.height / 2), 255)
    }

    func testCornerRoundingKeepsTranslucentPixelsInsideTheArc() throws {
        let out = try XCTUnwrap(LoomImageTransform.apply(photo(alpha: 0.5), size: CGSize(width: 20, height: 20), scale: 2, options: LoomImageOptions(radius: 8)))
        let data = try XCTUnwrap(out.dataProvider?.data) as Data
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let i = y * out.bytesPerRow + 4 * x
            return Array(data[i..<(i + 4)])
        }
        let centre = pixel(out.width / 2, out.height / 2)
        XCTAssertEqual(Int(centre[3]), 128, accuracy: 1)
        for x in [12, out.width - 13] {
            for y in [12, out.height - 13] {
                XCTAssertEqual(pixel(x, y), centre, "at \(x), \(y)")
            }
        }
    }

    func testOddPointAvatarHasNoExposedEdgePixels() throws {
        for scale: CGFloat in [1, 1.5, 2, 3] {
            let size = CGSize(width: 51, height: 51)
            let image = try XCTUnwrap(LoomImageTransform.apply(photo(), size: size, scale: scale, options: LoomImageOptions(radius: 25.5)))
            let data = try XCTUnwrap(image.dataProvider?.data) as Data
            for x in [0, image.width - 1] {
                for y in [0, image.height - 1] {
                    XCTAssertEqual(data[y * image.bytesPerRow + 4 * x + 3], 0, "scale \(scale) at \(x), \(y)")
                }
            }
            XCTAssertEqual(data[(image.height / 2) * image.bytesPerRow + 4 * (image.width / 2) + 3], 255)
        }
    }

    func testClippedCornersUseTheBitmapStride() throws {
        let options = LoomImageOptions(topLeft: 3, topRight: 11, bottomLeft: 0, bottomRight: 3)
        let output = try XCTUnwrap(LoomImageTransform.apply(photo(), size: CGSize(width: 9, height: 13), scale: 1, options: options))
        let data = try XCTUnwrap(output.dataProvider?.data) as Data
        func alpha(_ x: Int, _ y: Int) -> UInt8 { data[y * output.bytesPerRow + 4 * x + 3] }
        XCTAssertLessThan(alpha(0, 0), 255)
        XCTAssertEqual(alpha(8, 0), 0)
        XCTAssertEqual(alpha(4, 6), 255)
        XCTAssertEqual(alpha(0, 12), 255)
        XCTAssertLessThan(alpha(8, 12), 255)
    }

    func testWallpaperMorphEndsOnTheTargetPhase() {
        let frames = LoomWallpaperGradient.frames(size: CGSize(width: 16, height: 8), colors: [[0.5, 0.6, 0.5], [1, 0.96, 0.77], [0.2, 0.43, 0.33], [0.98, 0.89, 0.49]], from: 0, to: 7, duration: 0.5)
        XCTAssertEqual(frames.count, 15)
        let target = LoomWallpaperGradient.image(size: CGSize(width: 16, height: 8), colors: [[0.5, 0.6, 0.5], [1, 0.96, 0.77], [0.2, 0.43, 0.33], [0.98, 0.89, 0.49]], positions: LoomWallpaperGradient.positions(7))
        XCTAssertEqual(frames.last?.dataProvider?.data as Data?, target?.dataProvider?.data as Data?)
        XCTAssertEqual(LoomWallpaperGradient.imageSize(CGSize(width: 240, height: 120)), CGSize(width: 16, height: 8))
        XCTAssertEqual(LoomWallpaperGradient.positions(-1), LoomWallpaperGradient.positions(7))
    }

    func testWallpaperImagesAreSharedPerColoursSizeAndPhase() {
        let colors: [[Float]] = [[0.5, 0.6, 0.5], [1, 0.96, 0.77], [0.2, 0.43, 0.33], [0.98, 0.89, 0.49]]
        let size = CGSize(width: 16, height: 8)
        let a = LoomWallpaperGradient.still(size: size, colors: colors, phase: 3)
        XCTAssertTrue(a === LoomWallpaperGradient.still(size: size, colors: colors, phase: 3))
        XCTAssertFalse(a === LoomWallpaperGradient.still(size: size, colors: colors, phase: 4))
        XCTAssertEqual(a?.dataProvider?.data as Data?, LoomWallpaperGradient.image(size: size, colors: colors, positions: LoomWallpaperGradient.positions(3))?.dataProvider?.data as Data?)
        let morph = LoomWallpaperGradient.morph(size: size, colors: colors, from: 0, to: 7, duration: 0.5)
        XCTAssertEqual(morph.count, 15)
        XCTAssertLessThan(Set(morph.map(ObjectIdentifier.init)).count, morph.count)
        XCTAssertTrue(morph.first === LoomWallpaperGradient.morph(size: size, colors: colors, from: 0, to: 7, duration: 0.5).first)
    }

    func testPipelineIsReleasedWithPendingLoads() {
        weak var weakPipeline: LoomImagePipeline?
        var request: LoomImageRequest?
        autoreleasepool {
            let pipeline = LoomImagePipeline()
            pipeline.register("photo:") { _, _, _, _ in nil }
            request = pipeline.loadImage("photo:9", size: CGSize(width: 10, height: 10), scale: 2, options: LoomImageOptions(), update: { _, _ in })
            weakPipeline = pipeline
        }
        drain { weakPipeline == nil }
        XCTAssertNil(weakPipeline)
        request?.cancel()
    }
}
