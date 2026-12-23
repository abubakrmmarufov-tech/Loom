import LoomCore
import LoomCoreAnimation
import LoomGeometry
@testable import LoomNavigation
import XCTest

final class ModalMorphFramesTests: XCTestCase {
    private let control = CGRect(x: 10, y: 20, width: 40, height: 30)
    private let modal = CGRect(x: 100, y: 50, width: 300, height: 400)
    private let spring = ModalMotion.Spring(omega: 20, damping: 1)

    private func motion(opening: Bool = true) -> ModalMotion {
        ModalMotion(control: control, modal: modal, opening: opening, springs: (spring, spring, spring))
    }

    private func style(corners: ModalMorphCorners<Bool> = .all, background: CGFloat? = 1) -> ModalMorphStyle {
        ModalMorphStyle(cornerRadius: 18, controlCornerRadius: 8, controlCorners: corners, borderWidth: 2, backgroundAlpha: background, hasControl: true)
    }

    private func frames(opening: Bool = true, count: Int = 9, style: ModalMorphStyle? = nil, landing: ModalMorphLanding? = nil) -> [ModalMorphFrame] {
        motion(opening: opening).morph(from: control, count: count, style: style ?? self.style(), contentSize: modal.size, contentAnchor: CGPoint(x: 0.25, y: 0.5), landing: landing)
    }

    func testAnOpeningMorphRunsFromTheControlToTheModal() throws {
        let frames = frames()
        XCTAssertEqual(frames.count, 9)
        let first = try XCTUnwrap(frames.first), last = try XCTUnwrap(frames.last)
        XCTAssertEqual(first.fraction, 0)
        XCTAssertEqual(last.fraction, 1)
        XCTAssertEqual(first.rect, control)
        XCTAssertEqual(last.rect, modal)
        XCTAssertEqual(first.radius, 8)
        XCTAssertEqual(last.radius, 18)
        XCTAssertEqual(first.controlOpacity, 1)
        XCTAssertEqual(last.controlOpacity, 0)
        XCTAssertEqual(last.contentOpacity, 1)
        XCTAssertEqual(last.contentScale, 1)
        XCTAssertEqual(last.contentPosition, CGPoint(x: 75, y: 200))
        XCTAssertEqual(last.backgroundOpacity, 1)
        XCTAssertTrue(zip(frames, frames.dropFirst()).allSatisfy { $0.fraction < $1.fraction && $0.rect.width <= $1.rect.width })
        XCTAssertTrue(frames.allSatisfy { $0.landingOffset == nil })
    }

    func testAClosingMorphRunsBackToTheControl() throws {
        let frames = frames(opening: false)
        XCTAssertEqual(frames.first?.rect, modal)
        XCTAssertEqual(frames.last?.rect, control)
        XCTAssertEqual(frames.last?.radius, 8)
        XCTAssertEqual(frames.last?.controlOpacity, 1)
    }

    func testLayersAreCentredInTheMovingFrame() throws {
        let last = try XCTUnwrap(frames().last)
        XCTAssertEqual(last.position(anchor: CGPoint(x: 0.5, y: 0.5)), CGPoint(x: 250, y: 250))
        XCTAssertEqual(last.position(anchor: .zero), modal.origin)
        XCTAssertEqual(last.position(anchor: CGPoint(x: 1, y: 0.25)), CGPoint(x: 400, y: 150))
        XCTAssertEqual(last.bounds, CGRect(x: 0, y: 0, width: 300, height: 400))
        XCTAssertEqual(last.controlPosition, CGPoint(x: 150, y: 200))
    }

    func testTheControlNeverGrowsPastItsOwnSizeOrTheFrame() throws {
        XCTAssertEqual(frames().last?.controlBounds, CGRect(x: 0, y: 0, width: 40, height: 30))
        let narrow = CGRect(x: 0, y: 0, width: 12, height: 400)
        let motion = ModalMotion(control: control, modal: narrow, opening: true, springs: (spring, spring, spring))
        let last = try XCTUnwrap(motion.morph(from: control, count: 2, style: style(), contentSize: narrow.size, contentAnchor: .zero).last)
        XCTAssertEqual(last.controlSize, CGSize(width: 12, height: 30))
    }

    func testOnlyTheRoundCornersOfTheControlFollowItsRadius() throws {
        let corners = ModalMorphCorners(bottomLeft: true, bottomRight: false, topRight: false, topLeft: true)
        let frames = frames(style: style(corners: corners))
        let first = try XCTUnwrap(frames.first), last = try XCTUnwrap(frames.last)
        XCTAssertEqual(first.radii, ModalMorphCorners(bottomLeft: 8, bottomRight: 0, topRight: 0, topLeft: 8))
        XCTAssertEqual(last.radii, ModalMorphCorners(bottomLeft: 18, bottomRight: 18, topRight: 18, topLeft: 18))
        let round = try XCTUnwrap(self.frames().first)
        XCTAssertEqual(round.radii, ModalMorphCorners(bottomLeft: 8, bottomRight: 8, topRight: 8, topLeft: 8))
        XCTAssertNotEqual(corners, .all)
    }

    func testTheShadowFadesWithATransparentBackground() throws {
        let solid = try XCTUnwrap(frames(style: style(background: 1)).last)
        let half = try XCTUnwrap(frames(style: style(background: 0.5)).last)
        let missing = try XCTUnwrap(frames(style: style(background: nil)).last)
        XCTAssertGreaterThan(solid.shadowOpacity, 0)
        XCTAssertEqual(half.shadowOpacity, solid.shadowOpacity / 2, accuracy: 0.00001)
        XCTAssertEqual(missing.shadowOpacity, solid.shadowOpacity)
        XCTAssertEqual(frames(style: style(background: 0)).last?.shadowOpacity, 0)
    }

    func testALiveControlTravelsWithTheFrameAndComesToRest() throws {
        let landing = ModalMorphLanding(frame: control, viewport: CGRect(x: 0, y: 0, width: 500, height: 500))
        let frames = frames(opening: false, landing: landing)
        XCTAssertEqual(frames.first?.landingOffset, CGPoint(x: 220, y: 215))
        XCTAssertEqual(frames.last?.landingOffset, .zero)
        XCTAssertEqual(try XCTUnwrap(frames.last).dimOpacity, 0, accuracy: 0.00001)
    }

    func testTheOffsetIsMeasuredWhereTheLiveControlIs() {
        let landing = ModalMorphLanding(frame: control.offsetBy(dx: 7, dy: -3), viewport: CGRect(x: 0, y: 0, width: 500, height: 500))
        let frames = motion(opening: false).morph(from: control, count: 3, style: style(), contentSize: modal.size, contentAnchor: .zero, landing: landing) {
            CGPoint(x: $0.x + 7, y: $0.y - 3)
        }
        XCTAssertEqual(frames.first?.landingOffset, CGPoint(x: 220, y: 215))
        XCTAssertEqual(frames.last?.landingOffset, .zero)
    }

    func testCoverageIsTheVisiblePartOfTheLandingPlace() {
        let landing = ModalMorphLanding(frame: CGRect(x: 0, y: 0, width: 40, height: 20), viewport: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(landing.coverage(at: .zero), 1)
        XCTAssertEqual(landing.coverage(at: CGPoint(x: 80, y: 0)), 0.5)
        XCTAssertEqual(landing.coverage(at: CGPoint(x: 80, y: 90)), 0.25)
        XCTAssertEqual(landing.coverage(at: CGPoint(x: 400, y: 0)), 0)
        let clipped = ModalMorphLanding(frame: CGRect(x: -20, y: 0, width: 40, height: 20), viewport: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(clipped.area, 400)
        XCTAssertEqual(clipped.coverage(at: .zero), 1)
        let hidden = ModalMorphLanding(frame: CGRect(x: 500, y: 0, width: 40, height: 20), viewport: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(hidden.coverage(at: CGPoint(x: 900, y: 0)), 1)
    }

    func testContentIsAtLeastOnePointLarge() {
        XCTAssertEqual(ModalMotion.contentSize(CGSize(width: 0.5, height: -3)), CGSize(width: 1, height: 1))
        XCTAssertEqual(ModalMotion.contentSize(CGSize(width: 30, height: 20)), CGSize(width: 30, height: 20))
    }

    func testDisplayedBoundsFollowACentredScaleOnly() {
        let bounds = CGRect(x: 0, y: 0, width: 80, height: 40)
        func displayed(_ transform: CGAffineTransform, anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> CGRect {
            ModalMotion.displayedBounds(bounds, layerSize: bounds.size, anchor: anchor, transform: transform)
        }
        XCTAssertEqual(displayed(CGAffineTransform(scaleX: 0.5, y: 0.75)), CGRect(x: 20, y: 5, width: 40, height: 30))
        XCTAssertEqual(displayed(CGAffineTransform(scaleX: 1.5, y: 1)), CGRect(x: -20, y: 0, width: 120, height: 40))
        XCTAssertEqual(displayed(CGAffineTransform(scaleX: 0.5, y: 0.5), anchor: .zero), bounds)
        XCTAssertEqual(displayed(CGAffineTransform(a: 0.5, b: 0, c: 0, d: 0.5, tx: 20, ty: 10), anchor: .zero), CGRect(x: 20, y: 10, width: 40, height: 20))
        XCTAssertEqual(displayed(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 0, ty: 0)), bounds)
        XCTAssertEqual(displayed(CGAffineTransform(a: 0.9, b: 0.2, c: -0.2, d: 0.9, tx: 0, ty: 0)), bounds)
        XCTAssertEqual(displayed(CGAffineTransform(translationX: 5, y: 0)), bounds)
    }
}
