import XCTest
@testable import LoomCompiler
@testable import LoomCore

final class VectorTableTests: XCTestCase {
    private func vector(_ body: String, size: Int = 20) throws -> LoomVector {
        try LoomSVG.compile("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(size)\" height=\"\(size)\" viewBox=\"0 0 \(size) \(size)\">\(body)</svg>").vector
    }

    func testTableRoundTripsNamedVectors() throws {
        let check = try vector("<path d=\"M2 10l5 5 11-11\" fill=\"none\" stroke=\"#000\" stroke-width=\"2\"/>")
        let dot = try vector("<circle cx=\"6\" cy=\"6\" r=\"4\" fill=\"#ff0000\"/>", size: 12)
        let bytes = try LoomVectorTable.encode([("Icon_Check", check), ("dot.small-1", dot)])
        let table = try LoomVectorTable(bytes: bytes)
        XCTAssertEqual(table.names, ["Icon_Check", "dot.small-1"])
        XCTAssertTrue(table.contains("Icon_Check"))
        XCTAssertFalse(table.contains("Icon_Missing"))
        XCTAssertEqual(table.vector(named: "Icon_Check"), check)
        XCTAssertEqual(table.vector(named: "dot.small-1")?.size, CGSize(width: 12, height: 12))
        XCTAssertNil(table.vector(named: "Icon_Missing"))
    }

    func testTableKeepsEachEntrysScaling() throws {
        let v = try vector("<rect width=\"4\" height=\"4\"/>")
        let bytes = try LoomVectorTable.encode([LoomVectorTable.Entry(name: "drawn", vector: v), LoomVectorTable.Entry(name: "bitmap", vector: v, scaling: .raster)])
        let table = try LoomVectorTable(bytes: bytes)
        XCTAssertEqual(table.scaling(named: "drawn"), .vector)
        XCTAssertEqual(table.scaling(named: "bitmap"), .raster)
        XCTAssertNil(table.scaling(named: "missing"))
        var damaged = bytes
        let flag = 4 + 4 + 1 + "bitmap".utf8.count
        XCTAssertEqual(damaged[flag], LoomVectorTable.Scaling.raster.rawValue)
        damaged[flag] = 7
        XCTAssertThrowsError(try LoomVectorTable(bytes: damaged))
    }

    func testScalingIgnoresSvgTextInTheProlog() {
        let prefixed = #"<?xml version="1.0"?> <!-- <svg data-loom-scaling="raster"> --> <svg data-loom-scaling="vector"></svg>"#
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: prefixed), .vector)
        let raster = #"<?xml version="1.0"?> <!-- <svg data-loom-scaling="vector"> --> <svg data-loom-scaling="raster"></svg>"#
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: raster), .raster)
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: #"<!DOCTYPE svg><!-- <svg data-loom-scaling="raster"> --><svg></svg>"#), .vector)
    }

    func testScalingComesFromTheRootElement() {
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: "<svg width=\"4\" height=\"4\"></svg>"), .vector)
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: "<svg data-loom-scaling=\"raster\" width=\"4\"></svg>"), .raster)
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: "<svg data-loom-scaling='raster' width=\"4\"></svg>"), .raster)
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: "<svg data-loom-scaling = \"raster\" width=\"4\"></svg>"), .raster)
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: "<svg width='a \" b' data-loom-scaling='raster'></svg>"), .raster)
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: "<svg data-loom-scaling-extra=\"raster\"></svg>"), .vector)
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: "<svg data-loom-scaling=\"vector\"><g data-loom-scaling=\"raster\"/></svg>"), .vector)
        XCTAssertEqual(LoomVectorTable.scaling(ofSVG: "<svg width=\"4\"><g data-loom-scaling=\"raster\"/></svg>"), .vector)
        XCTAssertNil(LoomVectorTable.scaling(ofSVG: "<svg data-loom-scaling=\"bitmap\"></svg>"))
        XCTAssertNil(LoomVectorTable.scaling(ofSVG: "<svg data-loom-scaling=\"raster></svg>"))
        XCTAssertNil(LoomVectorTable.scaling(ofSVG: "<svg data-loom-scaling = 'bitmap'></svg>"))
    }

    func testTableDecodesEachVectorOnce() throws {
        let table = try LoomVectorTable(bytes: LoomVectorTable.encode([("a", vector("<rect width=\"4\" height=\"4\"/>"))]))
        let first = try XCTUnwrap(table.vector(named: "a"))
        XCTAssertTrue(first === table.vector(named: "a"))
    }

    func testEncodeRejectsBadAndDuplicateNames() throws {
        let v = try vector("<rect width=\"4\" height=\"4\"/>")
        XCTAssertThrowsError(try LoomVectorTable.encode([("a", v), ("a", v)]))
        XCTAssertThrowsError(try LoomVectorTable.encode([("../a", v)]))
        XCTAssertThrowsError(try LoomVectorTable.encode([("", v)]))
        XCTAssertThrowsError(try LoomVectorTable.encode([(String(repeating: "x", count: 129), v)]))
    }

    func testDecodeRejectsDamagedTables() throws {
        let v = try vector("<rect width=\"4\" height=\"4\"/>")
        let good = try LoomVectorTable.encode([("a", v), ("b", v)])
        XCTAssertThrowsError(try LoomVectorTable(bytes: Array("LVT0".utf8) + Array(good.dropFirst(4))))
        XCTAssertThrowsError(try LoomVectorTable(bytes: Array(good.dropLast())))
        XCTAssertThrowsError(try LoomVectorTable(bytes: good + [0]))
        XCTAssertThrowsError(try LoomVectorTable(bytes: Array(good.prefix(6))))
        var oversized = good
        oversized[4] = 0xff
        oversized[5] = 0xff
        XCTAssertThrowsError(try LoomVectorTable(bytes: oversized))
    }

    func testCorruptVectorBodyDecodesToNil() throws {
        let v = try vector("<rect width=\"4\" height=\"4\"/>")
        var bytes = try LoomVectorTable.encode([("a", v)])
        let body = bytes.count - v.encoded().count
        for i in body..<min(bytes.count, body + 12) { bytes[i] = 0xff }
        let table = try LoomVectorTable(bytes: bytes)
        XCTAssertTrue(table.contains("a"))
        XCTAssertNil(table.vector(named: "a"))
        XCTAssertNil(table.vector(named: "a"))
    }
}
