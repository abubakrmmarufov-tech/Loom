import Foundation
import XCTest
@testable import LoomTools

final class EditorMinimapPortableTests: XCTestCase {
    func testEmptyDocumentAndDefaultWidth() {
        let raster = EditorMinimap.Raster(text: "", boundsWidth: 0)
        var rows = 0
        raster.forEachRow { _, _ in rows += 1 }
        XCTAssertEqual(EditorMinimap.defaultWidth, 68)
        XCTAssertEqual(raster.lineCount, 1)
        XCTAssertEqual(raster.logicalHeight, 15)
        XCTAssertEqual(raster.pixelWidth, 136)
        XCTAssertEqual(raster.pixelHeight, 30)
        XCTAssertEqual(rows, 0)
    }

    func testLineLimitAndBitmapDimensions() {
        let text = Array(repeating: "state x = 1", count: 2400).joined(separator: "\n")
        let base = EditorMinimap.Raster(text: text, boundsWidth: 68)
        let extra = EditorMinimap.Raster(text: text + "\nText(1)", boundsWidth: 68)
        XCTAssertEqual(base.lineCount, 2400)
        XCTAssertEqual(extra.lineCount, 2400)
        XCTAssertEqual(base.logicalHeight, 7212)
        XCTAssertEqual(base.pixelWidth, 136)
        XCTAssertEqual(base.pixelHeight, 4800)
        XCTAssertEqual(base.scaleX, 2, accuracy: 0.0001)
        XCTAssertEqual(base.scaleY, 4800.0 / 7212.0, accuracy: 0.0001)
        var first: [CGRect] = []
        var second: [CGRect] = []
        base.forEachRow { rect, _ in first.append(rect) }
        extra.forEachRow { rect, _ in second.append(rect) }
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 2400)
    }

    func testRowsPreserveBlankLinesGraphemesAndRolePrecedence() throws {
        let source = "\r\n\t Text(\"👩🏽‍💻e\u{301}画\")\r\n\n  state x = \"a\"\n// \"comment\"\r\nword \"x\"\nplain"
        let raster = EditorMinimap.Raster(text: source, boundsWidth: 68)
        var rects: [CGRect] = []
        var roles: [EditorMinimap.Role] = []
        raster.forEachRow { rect, role in
            rects.append(rect)
            roles.append(role)
        }
        XCTAssertEqual(raster.lineCount, 7)
        XCTAssertEqual(rects.map(\.minY), [9, 15, 18, 21, 24])
        XCTAssertEqual(roles, [.view, .keyword, .comment, .string, .normal])
        let first = try XCTUnwrap(rects.first)
        XCTAssertEqual(first.minX, 8.3, accuracy: 0.0001)
        XCTAssertEqual(first.width, 7.15, accuracy: 0.0001)
    }

    func testLongLineStillDetectsQuoteAndWidthClamp() {
        let raster = EditorMinimap.Raster(text: String(repeating: "a", count: 5000) + "\"x\"\r\n", boundsWidth: 20)
        var rects: [CGRect] = []
        var roles: [EditorMinimap.Role] = []
        raster.forEachRow { rect, role in
            rects.append(rect)
            roles.append(role)
        }
        XCTAssertEqual(raster.pixelWidth, 96)
        XCTAssertEqual(raster.lineCount, 2)
        XCTAssertEqual(roles, [.string])
        XCTAssertEqual(rects, [CGRect(x: 7, y: 6, width: 34, height: 1.5)])
    }

    func testDiagnosticSliderAndScrollGeometry() {
        let layout = EditorMinimap.Layout(renderedLines: 100, bounds: CGSize(width: 68, height: 156))
        XCTAssertEqual(layout.scaleY, 0.5, accuracy: 0.0001)
        XCTAssertEqual(layout.contentHeight, 156, accuracy: 0.0001)
        XCTAssertNil(layout.diagnosticRect(line: 0))
        XCTAssertEqual(layout.diagnosticRect(line: 1), CGRect(x: 2, y: 3, width: 64, height: 2))
        XCTAssertEqual(layout.diagnosticRect(line: 1000), CGRect(x: 2, y: 153, width: 64, height: 2))
        let slider = layout.sliderRect(documentHeight: 1000, visible: CGRect(x: 0, y: 250, width: 100, height: 200))
        XCTAssertEqual(slider.minX, 2, accuracy: 0.0001)
        XCTAssertEqual(slider.minY, 39, accuracy: 0.0001)
        XCTAssertEqual(slider.width, 64, accuracy: 0.0001)
        XCTAssertEqual(slider.height, 31.2, accuracy: 0.0001)
        XCTAssertEqual(layout.scrollOffset(pointY: 78, documentHeight: 1000, visibleHeight: 200), 400, accuracy: 0.0001)
        XCTAssertEqual(layout.scrollOffset(pointY: -10, documentHeight: 1000, visibleHeight: 200), 0, accuracy: 0.0001)
        XCTAssertEqual(layout.scrollOffset(pointY: 200, documentHeight: 1000, visibleHeight: 200), 800, accuracy: 0.0001)
    }
}
