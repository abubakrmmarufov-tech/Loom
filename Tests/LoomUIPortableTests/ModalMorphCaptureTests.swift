import XCTest
@testable import LoomUI

final class ModalMorphCaptureTests: XCTestCase {
    private let size = CGSize(width: 40, height: 20)

    private func unused() -> String? {
        XCTFail("This picture is not needed")
        return nil
    }

    func testAPlainPictureIsUsedWithoutACapture() {
        XCTAssertEqual(ModalMorphCapture.controlImage(isAttached: true, size: size, hasChildren: false, contents: { "contents" }, capture: unused), "contents")
        XCTAssertEqual(ModalMorphCapture.controlImage(isAttached: true, size: size, hasChildren: false, contents: { nil }, capture: { "capture" }), "capture")
    }

    func testAControlWithChildrenIsCaptured() {
        XCTAssertEqual(ModalMorphCapture.controlImage(isAttached: true, size: size, hasChildren: true, contents: unused, capture: { "capture" }), "capture")
    }

    func testADetachedOrEmptyControlHasNoPicture() {
        XCTAssertNil(ModalMorphCapture.controlImage(isAttached: false, size: size, hasChildren: false, contents: unused, capture: unused))
        XCTAssertNil(ModalMorphCapture.controlImage(isAttached: true, size: CGSize(width: 0.5, height: 20), hasChildren: false, contents: unused, capture: unused))
        XCTAssertNil(ModalMorphCapture.controlImage(isAttached: true, size: CGSize(width: 40, height: 0), hasChildren: false, contents: unused, capture: unused))
    }

    func testACaptureNeedsAWindowAndAnArea() {
        let rect = CGRect(origin: .zero, size: size)
        func request(_ rect: CGRect, _ window: Int?) -> ModalMorphCapture.Request? {
            ModalMorphCapture.request(rect: rect, windowNumber: window) { $0.offsetBy(dx: 100, dy: 200) }
        }
        XCTAssertEqual(request(rect, 7), .init(window: 7, screenRect: CGRect(x: 100, y: 200, width: 40, height: 20)))
        XCTAssertNil(request(rect, nil))
        XCTAssertNil(request(rect, -1))
        XCTAssertNil(request(CGRect(x: 0, y: 0, width: 0.5, height: 20), 7))
        XCTAssertNil(request(CGRect(x: 0, y: 0, width: 40, height: 0.5), 7))
    }

    func testABlankSnapshotIsRenderedAgain() {
        XCTAssertEqual(ModalMorphCapture.snapshot(size: size, cached: { "cached" }, isBlank: { _ in false }, rendered: unused), "cached")
        XCTAssertEqual(ModalMorphCapture.snapshot(size: size, cached: { "cached" }, isBlank: { _ in true }, rendered: { "rendered" }), "rendered")
        XCTAssertEqual(ModalMorphCapture.snapshot(size: size, cached: { nil }, isBlank: { _ in false }, rendered: { "rendered" }), "rendered")
        XCTAssertNil(ModalMorphCapture.snapshot(size: .zero, cached: unused, isBlank: { _ in false }, rendered: unused))
    }
}
