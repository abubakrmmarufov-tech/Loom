@testable import LoomDesktop
import XCTest

final class OptionsParserTests: XCTestCase {
    private func parse(_ args: String...) throws -> Options {
        let screen = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathComponent("screen.loom")
        return try Options([screen.path] + args)
    }

    private func assertRejects(_ option: String, _ value: String, _ count: Int) {
        XCTAssertThrowsError(try parse(option, value), "\(option) \(value)") { error in
            XCTAssertEqual((error as? Failure)?.description, "\(option) needs \(count) numbers")
        }
    }

    func testInvalidComponentIsNotDropped() {
        assertRejects("--size", "420xbadx400", 2)
        assertRejects("--scroll", "200,500,oops,0,-200", 4)
        assertRejects("--pinch", "10,20,oops,1.25", 3)
    }

    func testEmptyComponentIsNotDropped() {
        assertRejects("--size", "420xx400", 2)
        assertRejects("--click", ",12,34", 2)
        assertRejects("--hover", "12,34,", 2)
        assertRejects("--scale", "2x", 1)
        assertRejects("--drag", ",12,34,file.txt", 2)
        assertRejects("--drop", "12,,34,file.txt", 2)
        assertRejects("--select", "1,2,,3,4,2", 5)
    }

    func testWrongCountAndNonFiniteNumbersStillFail() {
        assertRejects("--menu", "1", 2)
        assertRejects("--click", "1,2,3", 2)
        assertRejects("--scale", "NaN", 1)
        assertRejects("--wait", "-inf", 1)
    }

    func testExistingSeparatorsAndNumericFormats() throws {
        let options = try parse("--size", "420x400", "--scale", "1.5", "--scroll", "200,500x0,-2e2")
        XCTAssertEqual(options.size, CGSize(width: 420, height: 400))
        XCTAssertEqual(options.scale, 1.5)
        guard options.steps.count == 1, case let .scroll(x, y, dx, dy) = options.steps[0] else {
            return XCTFail("Expected one scroll step")
        }
        XCTAssertEqual([x, y, dx, dy], [200, 500, 0, -200])
    }

    func testSelectionAndPinchKeepTheirNumericArguments() throws {
        let options = try parse("--select", "-20,3x40,50,2", "--pinch", "15x20,1.25")
        guard options.steps.count == 2,
              case let .select(start, end, clicks) = options.steps[0],
              case let .pinch(x, y, scale) = options.steps[1] else {
            return XCTFail("Expected a selection and a pinch step")
        }
        XCTAssertEqual(start, CGPoint(x: -20, y: 3))
        XCTAssertEqual(end, CGPoint(x: 40, y: 50))
        XCTAssertEqual(clicks, 2)
        XCTAssertEqual([x, y, scale], [15, 20, 1.25])
    }

    func testDragAndDropKeepPathsAndReleaseState() throws {
        for option in ["--drag", "--drop"] {
            let options = try parse(option, "-12.5,+34,first x file.txt,second.txt")
            guard options.steps.count == 1, case let .files(x, y, paths, released) = options.steps[0] else {
                return XCTFail("Expected a file step for \(option)")
            }
            XCTAssertEqual([x, y], [-12.5, 34])
            XCTAssertEqual(paths, ["first x file.txt", "second.txt"])
            XCTAssertEqual(released, option == "--drop")
            XCTAssertThrowsError(try parse(option, "12,34,")) { error in
                XCTAssertEqual((error as? Failure)?.description, "\(option) needs x,y,path")
            }
        }
    }
}
