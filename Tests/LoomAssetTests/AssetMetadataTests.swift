import Foundation
import LoomAssetCore
import LoomAssetWire
import XCTest

final class AssetMetadataTests: XCTestCase {
    private struct Example: Codable, Equatable {
        let bytes: Data
        let date: Date
        let url: URL
        let extent: CGRect
        let index: [String: Set<Int>]
        let optional: [Int?]
    }

    func testMetadataMatchesJSONCodableTypes() throws {
        let expected = Example(bytes: Data((0...255).map(UInt8.init)), date: Date(timeIntervalSinceReferenceDate: -10.125),
                               url: URL(fileURLWithPath: "/some/path"), extent: CGRect(x: -8.25, y: 42, width: 320, height: 640),
                               index: ["one": [Int.min, Int.max], "two": [2]], optional: [nil, 1, nil])
        let json = try JSONEncoder().encode(expected)
        let limits = LoomAssetValuePayload.Limits.pluginMetadata
        let value = try LoomAssetJSONParser.parse(json, limits: limits, requiresRecord: false)
        let flat = try LoomAssetValuePayload.encode(value, limits: limits)
        let decoded = try LoomAssetValuePayload.decode(flat, limits: limits)
        XCTAssertEqual(try LoomAssetMetadataDecoder.decode(Example.self, from: decoded), expected)
    }

    func testRejectsInvalidScalarAndBase64Fields() {
        for text in ["AAA", "====", "AA=A", "AAAA====", "AA\nA", "AA_Z", "Z☃=", "AB==", "AAB="] {
            XCTAssertThrowsError(try LoomAssetMetadataDecoder.decode(Data.self, from: .string(text)), text)
        }
        for value: LoomAssetValue in [.int(256), .int(-1), .double(0.5), .double(.infinity), .bool(true), .string("1")] {
            XCTAssertThrowsError(try LoomAssetMetadataDecoder.decode(UInt8.self, from: value))
        }
    }

    func testCheckoutLocalizationProducesAFlatStringTable() throws {
        let strings = ["title": "Café", "action": "Open"]
        let text = "\u{feff}\"title\" = \"Café\";\n\"action\" = \"Open\";"
        let input = try XCTUnwrap(text.data(using: .utf16BigEndian))
        let reply = try LoomAssetProcessor.localization(input)
        let values = try LoomAssetValuePayload.decode(reply, limits: .storeRegistry)
        XCTAssertEqual(try LoomAssetMetadataDecoder.decode([String: String].self, from: values), strings)

        let nested = try PropertyListSerialization.data(fromPropertyList: ["title": ["Café"]], format: .binary, options: 0)
        XCTAssertThrowsError(try LoomAssetProcessor.localization(nested))
        for size in 0..<input.count {
            _ = try? LoomAssetProcessor.localization(input.prefix(size))
        }
    }

    func testMutatedInputAndReplyStayWithinMetadataLimits() throws {
        let limits = LoomAssetValuePayload.Limits.pluginMetadata
        let input = Data(#"{"format":1,"entries":[{"id":"test.entry","payload":"AAEC"}]}"#.utf8)
        let value = try LoomAssetJSONParser.parse(input, limits: limits, requiresRecord: false)
        let reply = try LoomAssetValuePayload.encode(value, limits: limits)
        for data in [input, reply] {
            for index in data.indices {
                for byte: UInt8 in [0, 0x22, 0x7f, 0xff] {
                    var mutation = data
                    mutation[index] = byte
                    if data == input {
                        _ = try? LoomAssetJSONParser.parse(mutation, limits: limits, requiresRecord: false)
                    } else {
                        _ = try? LoomAssetValuePayload.decode(mutation, limits: limits)
                    }
                }
            }
        }
    }
}
