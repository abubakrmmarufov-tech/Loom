#if os(Windows) && LOOM_PLATFORM_SERVICES
import Foundation
import PlatformServices
import PlatformWindows
import WinSDK
import XCTest
@testable import WindowsClipboard

final class ScreensTests: XCTestCase {
    func testScreensMatchTheSession() throws {
        let screens = WindowsClipboard.WindowsScreens()
        for screen in screens.all { print("display smoke: \(screen.displayID ?? 0) \(screen.frame) \(screen.visibleFrame) \(screen.backingScaleFactor) \(screen.maximumFramesPerSecond) Hz") }
        let primary = try XCTUnwrap(screens.primary)
        XCTAssertEqual(screens.all.count, Int(GetSystemMetrics(SM_CMONITORS)))
        XCTAssertEqual(primary.frame.origin, .zero)
        XCTAssertEqual(primary.frame.width * primary.backingScaleFactor, CGFloat(GetSystemMetrics(SM_CXSCREEN)), accuracy: 1)
        XCTAssertEqual(primary.frame.height * primary.backingScaleFactor, CGFloat(GetSystemMetrics(SM_CYSCREEN)), accuracy: 1)
        XCTAssertTrue(screens.all.allSatisfy { $0.frame.contains($0.visibleFrame) && $0.maximumFramesPerSecond > 0 })
        XCTAssertEqual(Set(screens.all.map(\.displayID)).count, screens.all.count)
        XCTAssertTrue(screens.all.contains(try XCTUnwrap(screens.main)))
        XCTAssertEqual(screens.all, screens.all)
    }

    func testUnplugAndReplugAreReportedOnceEach() {
        let main = monitor("main", x: 0, primary: true)
        let side = monitor("side", x: 1920)
        var connected = [main, side]
        let screens = WindowsClipboard.WindowsScreens { connected.map { ($0, false) } }
        let before = screens.all
        var trace: [[UInt32?]] = []
        let observation = screens.observeParameters { trace.append(screens.all.map(\.displayID)) }
        screens.changed()
        connected = [main]
        screens.changed()
        screens.changed()
        connected = [side, main]
        screens.changed()
        XCTAssertEqual(trace, [[before[0].displayID], before.map(\.displayID)])
        XCTAssertEqual(screens.all, before)
        observation.cancel()
        observation.cancel()
        connected = [main]
        screens.changed()
        XCTAssertEqual(trace.count, 2)
    }

    func testAHandlerCancelledDuringDeliveryIsNotCalled() {
        var connected = [monitor("main", x: 0, primary: true)]
        let screens = WindowsClipboard.WindowsScreens { connected.map { ($0, true) } }
        var calls: [String] = []
        var second: PlatformObservation?
        let first = screens.observeParameters {
            calls.append("first")
            second?.cancel()
        }
        second = screens.observeParameters { calls.append("second") }
        connected.append(monitor("side", x: -1920))
        screens.changed()
        XCTAssertEqual(calls, ["first"])
        first.cancel()
        connected.removeLast()
        screens.changed()
        XCTAssertEqual(calls, ["first"])
        let late = screens.observeParameters { calls.append("late") }
        screens.changed()
        XCTAssertEqual(calls, ["first"])
        late.cancel()
    }

    func testThePlatformInstallsTheScreens() {
        let previous = Platform.current
        defer { Platform.install(previous) }
        WindowsPlatform.install()
        XCTAssertTrue(Platform.current.screens is WindowsClipboard.WindowsScreens)
        XCTAssertFalse(Platform.current.screens.all.isEmpty)
    }

    private func monitor(_ path: String, x: Int, primary: Bool = false) -> WindowsMonitor {
        let bounds = WindowsRect(left: x, top: 0, right: x + 1920, bottom: 1080)
        return WindowsMonitor(devicePath: path, bounds: bounds, workArea: bounds, dpi: 96, refreshRate: 60, isPrimary: primary)
    }
}
#endif
