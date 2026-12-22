import Foundation
import LoomAssetCore
import LoomAssetWire
import XCTest

final class AssetValueTests: XCTestCase {
    func testUTF16InputCannotHideDuplicateKeys() throws {
        let text = "{\"x\":\"\u{0122}\",\"a\":1,\"a\":2,\"y\":\"\u{0122}\"}"
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
            let data = try XCTUnwrap(text.data(using: encoding))
            XCTAssertThrowsError(try LoomAssetJSONParser.parse(data, limits: .json, requiresRecord: false, uniqueKeys: true))
        }
    }

    func testMetadataParserRejectsDuplicateKeysLikeTheAppReader() throws {
        let limits = LoomAssetValuePayload.Limits.pluginMetadata
        for text in [#"{"a":1,"a":2}"#, #"{"a":1,"\u0061":2}"#, #"{"x":{"b":[],"b":null}}"#, #"[{"k":1,"k":1}]"#, #"{"a":[}"#] {
            XCTAssertThrowsError(try LoomAssetJSONParser.parse(Data(text.utf8), limits: limits, requiresRecord: false, uniqueKeys: true), text)
        }
        XCTAssertNoThrow(try LoomAssetJSONParser.parse(Data(#"{"a":1,"a":2}"#.utf8), limits: limits, requiresRecord: false))
        let nested = try LoomAssetJSONParser.parse(Data(#"{"a":{"a":"\"}"},"b":[{"a":1},{"a":2}]}"#.utf8), limits: limits, requiresRecord: false, uniqueKeys: true)
        XCTAssertEqual(nested, .record(["a": .record(["a": .string("\"}")]), "b": .list([.record(["a": .int(1)]), .record(["a": .int(2)])])]))
    }

    func testWidgetJSONGoldenAndNonzeroStartReply() throws {
        let input = Data(#"{"title":"Hi 🐈","n":3,"options":[true,null,2.5,{"":false}]}"#.utf8)
        let expected: LoomAssetValue = .record([
            "title": .string("Hi 🐈"),
            "n": .int(3),
            "options": .list([.bool(true), .null, .double(2.5), .record(["": .bool(false)])])
        ])
        let value = try LoomAssetJSONParser.parse(input, limits: .widgetState, requiresRecord: true)
        XCTAssertEqual(value, expected)
        let reply = try LoomAssetValuePayload.encode(value, limits: .widgetState)
        let sliced = (Data([4, 5, 6]) + reply + Data([7])).dropFirst(3).dropLast()
        XCTAssertEqual(try LoomAssetValuePayload.decode(sliced, limits: .widgetState), expected)
        XCTAssertEqual(try LoomAssetValuePayload.encode(expected, limits: .widgetState), reply)
    }

    func testWholeNumbersBecomeIntegersOnEveryPlatform() throws {
        let input = Data("[1.0,-0.0,1e2,1e15,1e16,2.5,9223372036854775807,-9223372036854775808,18446744073709551615]".utf8)
        XCTAssertEqual(try LoomAssetJSONParser.parse(input, limits: .json, requiresRecord: false), .list([
            .int(1), .int(0), .int(100), .int(1_000_000_000_000_000), .double(1e16), .double(2.5), .int(.max), .int(.min), .double(18_446_744_073_709_551_616)
        ]))
    }

    func testReaderRejectsAliasExpansionAndTrailingBytes() throws {
        let reply = try LoomAssetValuePayload.encode(.list([.int(1), .int(2)]), limits: .json)
        var alias = reply
        let secondEdge = 16 + 3 * 20 + 12
        alias[secondEdge] = 0
        XCTAssertThrowsError(try LoomAssetValuePayload.decode(alias, limits: .json))
        XCTAssertThrowsError(try LoomAssetValuePayload.decode(reply + Data([0]), limits: .json))
        XCTAssertThrowsError(try LoomAssetValuePayload.encode(.double(.nan), limits: .json))
        for length in 0..<reply.count {
            XCTAssertThrowsError(try LoomAssetValuePayload.decode(reply.prefix(length), limits: .json))
        }
    }

    func testParserEnforcesRoleAndDepthLimits() throws {
        let list = Data("[1]".utf8)
        XCTAssertThrowsError(try LoomAssetJSONParser.parse(list, limits: .widgetState, requiresRecord: true))
        XCTAssertEqual(try LoomAssetJSONParser.parse(list, limits: .json, requiresRecord: false), .list([.int(1)]))
        let deep = Data(("{\"x\":" + String(repeating: "[", count: 32) + "0" + String(repeating: "]", count: 32) + "}").utf8)
        XCTAssertThrowsError(try LoomAssetJSONParser.parse(deep, limits: .widgetState, requiresRecord: true))
        XCTAssertThrowsError(try LoomAssetJSONParser.parse(Data([0xff]), limits: .json, requiresRecord: false))
    }

    func testIndependentJSONAndFlatReplyMutationFuzz() throws {
        let json = Data(#"{"a":["🌦️",0,0.5,true,null],"nested":{"one":[2,3],"two":[]}}"#.utf8)
        let value = try LoomAssetJSONParser.parse(json, limits: .json, requiresRecord: false)
        let reply = try LoomAssetValuePayload.encode(value, limits: .json)
        var seed: UInt64 = 0x251f_e9dc_b722_783a
        for index in 0..<8192 {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            if let parsed = try? LoomAssetJSONParser.parse(mutate(json, seed: seed, mode: index % 3), limits: .json, requiresRecord: false) {
                let payload = try LoomAssetValuePayload.encode(parsed, limits: .json)
                XCTAssertEqual(try LoomAssetValuePayload.decode(payload, limits: .json), parsed)
            }
            if let parsed = try? LoomAssetValuePayload.decode(mutate(reply, seed: seed, mode: index % 3), limits: .json) {
                let payload = try LoomAssetValuePayload.encode(parsed, limits: .json)
                XCTAssertEqual(try LoomAssetValuePayload.decode(payload, limits: .json), parsed)
            }
        }
    }

    func testLegacyStoreReadersNormalizeToFlatValues() throws {
        let legacy = Data("LST1".utf8) + Data([2, 1, 97, 3, 1, 1, 98, 6, 1, 2])
        let sliced = (Data([1, 2, 3]) + legacy).dropFirst(3)
        let value = try LoomAssetLegacyStoreParser.parse(sliced, blob: true, limits: .storeBlob)
        XCTAssertEqual(value, .record(["a": .int(-1), "b": .list([.bool(true)])]))
        XCTAssertEqual(try LoomAssetValuePayload.decode(LoomAssetValuePayload.encode(value, limits: .storeBlob), limits: .storeBlob), value)
        let registry = Data([6, 1, 6, 2, 5, 2, 105, 100, 3, 0])
        XCTAssertEqual(try LoomAssetLegacyStoreParser.parse(registry, blob: false, limits: .storeRegistry), .list([.list([.string("id"), .int(0)])]))
        for length in 0..<sliced.count {
            XCTAssertThrowsError(try LoomAssetLegacyStoreParser.parse(sliced.prefix(length), blob: true, limits: .storeBlob))
        }
        var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
        for iteration in 0..<8192 {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            let input = mutate(legacy, seed: seed, mode: iteration % 3)
            if let value = try? LoomAssetLegacyStoreParser.parse(input, blob: true, limits: .storeBlob) {
                let reply = try LoomAssetValuePayload.encode(value, limits: .storeBlob)
                XCTAssertEqual(try LoomAssetValuePayload.decode(reply, limits: .storeBlob), value)
            }
        }
    }

    private func mutate(_ source: Data, seed: UInt64, mode: Int) -> Data {
        var bytes = Data([7, 8, 9]) + source
        let position = 3 + Int(seed % UInt64(source.count))
        switch mode {
        case 0: bytes[position] ^= UInt8(truncatingIfNeeded: seed >> 32)
        case 1: bytes.removeSubrange(position..<bytes.count)
        default: bytes.insert(UInt8(truncatingIfNeeded: seed >> 32), at: position)
        }
        return bytes.dropFirst(3)
    }
}
