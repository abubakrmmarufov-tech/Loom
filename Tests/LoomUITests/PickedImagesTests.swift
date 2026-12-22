import AppKit
import XCTest
import LoomCompiler
import LoomCore
@testable import LoomUI
@testable import LoomTools

private final class NamedSource: LoomImageSource {
    var loads: [String] = []
    func handles(_ name: String) -> Bool { name.hasPrefix("peer:") }
    func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest? {
        loads.append(name)
        update(PickedImagesTests.image(), false)
        return nil
    }
}

private final class ThumbSource: LoomImageSource {
    func handles(_ name: String) -> Bool { true }
    func loadImage(_ name: String, size: CGSize, scale: CGFloat, update: @escaping (CGImage?, Bool) -> Void) -> LoomImageRequest? { nil }
    func drawsRowThumbInWindowSpace(_ name: String) -> Bool { true }
    func contentIdentity(_ name: String) -> String { "same" }
    func thumbnailImage(_ name: String, size: CGSize, scale: CGFloat) -> CGImage? { PickedImagesTests.image() }
}

final class PickedImagesTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        LoomCompilation.useInProcessCompiler()
    }

    static func image(side: Int = 8) -> CGImage {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()!
    }

    func testNamesAreMintedTokensAndNeverRepeat() {
        let a = LoomPickedImages(), b = LoomPickedImages()
        let first = a.add(Self.image()), second = b.add(Self.image())
        XCTAssertTrue(first.hasPrefix(LoomPickedImages.prefix))
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(first.contains("/"))
        XCTAssertNil(a.image(second))
        XCTAssertNotNil(a.image(first))
    }

    func testTheStoreIsBoundedAndDropsTheOldest() {
        let store = LoomPickedImages(limit: 2)
        let one = store.add(Self.image()), two = store.add(Self.image()), three = store.add(Self.image())
        XCTAssertEqual(store.count, 2)
        XCTAssertNil(store.image(one))
        XCTAssertNotNil(store.image(two))
        XCTAssertNotNil(store.image(three))
        store.remove(two)
        XCTAssertEqual(store.count, 1)
        store.removeAll()
        XCTAssertEqual(store.count, 0)
    }

    func testPickedNamesLoadFromTheStoreAndTheRestFromTheFallback() {
        let fallback = NamedSource()
        let store = LoomPickedImages(fallback: fallback)
        let name = store.add(Self.image())
        XCTAssertTrue(store.handles(name))
        XCTAssertTrue(store.handles("peer:1"))
        XCTAssertFalse(store.handles("other:1"))
        XCTAssertFalse(store.appliesTransforms(name))
        var delivered: CGImage?
        _ = store.loadImage(name, size: CGSize(width: 10, height: 10), scale: 2) { image, _ in delivered = image }
        XCTAssertNotNil(delivered)
        delivered = nil
        _ = store.loadImage("picked:missing", size: CGSize(width: 10, height: 10), scale: 2) { image, _ in delivered = image }
        XCTAssertNil(delivered)
        _ = store.loadImage("peer:1", size: CGSize(width: 10, height: 10), scale: 2, options: LoomImageOptions()) { _, _ in }
        XCTAssertEqual(fallback.loads, ["peer:1"])
    }

    func testThumbnailsAndIdentityComeFromTheFallback() {
        let store = LoomPickedImages(fallback: ThumbSource())
        XCTAssertTrue(store.drawsRowThumbInWindowSpace("peer:1"))
        XCTAssertEqual(store.contentIdentity("peer:1"), "same")
        XCTAssertNotNil(store.thumbnailImage("peer:1", size: CGSize(width: 10, height: 10), scale: 2))
        let name = store.add(Self.image())
        XCTAssertFalse(store.drawsRowThumbInWindowSpace(name))
        XCTAssertEqual(store.contentIdentity(name), name)
        XCTAssertNil(store.thumbnailImage(name, size: CGSize(width: 10, height: 10), scale: 2))
    }

    func testPickedImagesAreFreedWithTheScreen() throws {
        weak var weakView: LoomView?
        weak var weakStore: LoomPickedImages?
        weak var weakImage: CGImage?
        try autoreleasepool {
            let store = LoomPickedImages()
            let image = Self.image(side: 64)
            let name = store.add(image)
            weakImage = image
            weakStore = store
            let doc = try Document(data: LoomCompiler.compile("state photo = \"\"\nZStack { Image(photo).frame(width: 52, height: 52).id(\"p\") }").encoded())
            let v = LoomView(document: doc, frame: NSRect(x: 0, y: 0, width: 100, height: 100), images: store, trust: .app)
            let window = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = v
            v.runtime.set("photo", .string(name))
            v.updateNow()
            XCTAssertNotNil((v.element(id: "p")?.renderObject as? CALayer)?.contents)
            weakView = v
            window.contentView = nil
            window.close()
        }
        let deadline = Date().addingTimeInterval(0.5)
        while (weakView != nil || weakStore != nil || weakImage != nil) && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertNil(weakView, "LoomView leaked")
        XCTAssertNil(weakStore, "picked image store leaked")
        XCTAssertNil(weakImage, "picked image leaked")
    }
}
