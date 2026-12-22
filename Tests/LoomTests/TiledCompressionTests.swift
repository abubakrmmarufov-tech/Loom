import XCTest
@testable import LoomCompiler
import LoomCore

final class TiledCompressionTests: XCTestCase {
    func testCompressedTiledMapsCompileOnPortableTargets() throws {
        #if os(Windows)
        throw XCTSkip("LoomZlib is only linked on Apple and Linux targets")
        #endif
        // Little-endian UInt32 cells [0, 1, 0xe0000002, 3] compressed with gzip and zlib.
        let gzipData = "H4sIAAAAAAAC/2NgYGBgBGImBoYHzEAaAHZoWg8QAAAA"
        let zlibData = "eJxjYGBgYGRgYGBiYHjAzMDAAAAEmADn"
        for (encoding, payload) in [("gzip", gzipData), ("zlib", zlibData)] {
            let map = """
            {"width":4,"height":1,"tilewidth":8,"tileheight":8,"layers":[{"type":"tilelayer","encoding":"base64","compression":"\(encoding)","data":"\(payload)"}]}
            """
            let escaped = map.replacingOccurrences(of: "\"", with: "\\\"")
            let source = """
            tilemap m(tiled: "\(escaped)")
            Text("ok")
            """
            let doc = try LoomCompiler.compile(source)
            XCTAssertFalse(doc.nodes.isEmpty, encoding)
        }
    }
}
