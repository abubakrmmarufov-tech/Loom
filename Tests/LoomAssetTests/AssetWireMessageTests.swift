import Foundation
import LoomAssetClient
import LoomAssetCore
import LoomAssetWire
import LoomWireBytes
import XCTest

final class AssetWireMessageTests: XCTestCase {
    private typealias Operation = LoomAssetServiceInterface.Operation
    private typealias Status = LoomAssetServiceInterface.Status

    private let manifest = WireZipEntry("plugin.json", Data(#"{"format":1}"#.utf8))
    private let escapingPaths = [
        "../plugin.json", "documents/../../plugin.json", "/plugin.json", "./plugin.json",
        "documents/" + "/main.loom", "documents/", "..\\plugin.json", "documents\\main.loom",
        "C:/plugin.json", "documents/.hidden", "caf\u{e9}.json", "plugin.json\0"
    ]

    private func sliced(_ data: Data) -> Data {
        (Data([0xde, 0xad, 0xbe]) + data).dropFirst(3)
    }

    private func onWorker(_ body: @escaping () throws -> Void) {
        let finished = expectation(description: "Worker completed")
        DispatchQueue.global(qos: .userInitiated).async {
            defer { finished.fulfill() }
            do {
                try body()
            } catch {
                XCTFail("Unexpected worker error: \(error)")
            }
        }
        wait(for: [finished], timeout: 10)
    }

    func testEnvelopeGoldenHeaderAndAllOperationsRoundTripFromSlices() throws {
        let body = Data([0x7b, 0x7d])
        let request = try XCTUnwrap(LoomAssetWireMessage.encodeRequest(body, operation: .widgetState,
                                                                       requestId: 0x0102_0304_0506_0708,
                                                                       generation: 0x1112_1314_1516_1718))
        XCTAssertEqual(request.count, LoomAssetEnvelope.headerBytes + body.count)
        XCTAssertEqual(Array(request.prefix(LoomAssetEnvelope.headerBytes)), [
            0x00, 0x00, 0x00, 0x02,
            0x4c, 0x41, 0x53, 0x31,
            0x00, 0x01,
            0x01, 0x00,
            0x00, 0x00, 0x00, 0x04,
            0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
            0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18,
            0x00, 0x00, 0x00, 0x00
        ])

        for (index, operation) in Operation.allCases.enumerated() {
            let reqId = UInt64(10 + index)
            let gen = UInt64(20 + index)
            let reqBytes = try XCTUnwrap(LoomAssetWireMessage.encodeRequest(Data([1, 2, 3]), operation: operation,
                                                                            requestId: reqId, generation: gen))
            let decodedReq = try XCTUnwrap(LoomAssetWireMessage.decodeRequest(sliced(reqBytes)))
            XCTAssertEqual(decodedReq.requestId, reqId)
            XCTAssertEqual(decodedReq.generation, gen)
            XCTAssertEqual(decodedReq.operation, operation)
            XCTAssertEqual(decodedReq.input, Data([1, 2, 3]))

            for status in [Status.malformed, .unavailable, .busy] {
                let errBytes = try XCTUnwrap(LoomAssetWireMessage.encodeFailureReply(status, operation: operation,
                                                                                     requestId: reqId, generation: gen))
                XCTAssertEqual(errBytes.count, LoomAssetEnvelope.headerBytes)
                XCTAssertEqual(LoomAssetWireMessage.decodeReply(sliced(errBytes), expectedOperation: operation,
                                                                requestId: reqId, generation: gen), .status(status))
            }
        }
    }

    func testRejectsTruncatedFramesUnknownVersionsExcessLengthsAndNonEmptyErrors() throws {
        let files = ["plugin.json": manifest.body]
        let archiveReply = try XCTUnwrap(LoomAssetWireMessage.encodeFilesReply(files, operation: .archive, requestId: 3, generation: 2))
        let valueReply = try XCTUnwrap(LoomAssetWireMessage.encodeValueReply(.record(["k": .string("v")]),
                                                                             operation: .localization, requestId: 4, generation: 2))
        for frame in [archiveReply, valueReply] {
            for prefix in 0 ..< frame.count {
                XCTAssertNil(LoomAssetEnvelope.decode(frame.prefix(prefix)))
            }
            XCTAssertNil(LoomAssetEnvelope.decode(frame + Data([0])))
        }

        let base = try XCTUnwrap(LoomAssetWireMessage.encodeRequest(Data([0x7b, 0x7d]), operation: .widgetState, requestId: 5, generation: 1))

        var badMagic = base
        badMagic[4] ^= 1
        XCTAssertNil(LoomAssetEnvelope.decode(badMagic))

        for version: [UInt8] in [[0, 0], [0, 2], [255, 255]] {
            var mutated = base
            mutated[8] = version[0]
            mutated[9] = version[1]
            XCTAssertNil(LoomAssetEnvelope.decode(mutated))
        }

        for kind: UInt8 in [0, 3, 255] {
            var mutated = base
            mutated[10] = kind
            XCTAssertNil(LoomAssetEnvelope.decode(mutated))
        }

        for status: UInt8 in [1, 2, 3, 4, 255] {
            var mutated = base
            mutated[11] = status
            XCTAssertNil(LoomAssetEnvelope.decode(mutated))
        }

        for op: [UInt8] in [[0, 0, 0, 0], [0, 0, 0, 10], [255, 255, 255, 255]] {
            var mutated = base
            for i in 0 ..< 4 { mutated[12 + i] = op[i] }
            XCTAssertNil(LoomAssetEnvelope.decode(mutated))
        }

        var zeroReqId = base
        for i in 16 ..< 24 { zeroReqId[i] = 0 }
        XCTAssertNil(LoomAssetEnvelope.decode(zeroReqId))

        var zeroGen = base
        for i in 24 ..< 32 { zeroGen[i] = 0 }
        XCTAssertNil(LoomAssetEnvelope.decode(zeroGen))

        var nonZeroReserved = base
        nonZeroReserved[35] = 1
        XCTAssertNil(LoomAssetEnvelope.decode(nonZeroReserved))

        var zeroLengthRequest = Data(base.prefix(LoomAssetEnvelope.headerBytes))
        for i in 0 ..< 4 { zeroLengthRequest[i] = 0 }
        XCTAssertNil(LoomAssetEnvelope.decode(zeroLengthRequest))

        let cap = UInt32(Operation.widgetState.maxInputBytes + 1)
        var excessHeader = Data(base.prefix(LoomAssetEnvelope.headerBytes))
        excessHeader[0] = UInt8(truncatingIfNeeded: cap >> 24)
        excessHeader[1] = UInt8(truncatingIfNeeded: cap >> 16)
        excessHeader[2] = UInt8(truncatingIfNeeded: cap >> 8)
        excessHeader[3] = UInt8(truncatingIfNeeded: cap)
        XCTAssertNil(LoomAssetEnvelope.decode(excessHeader))

        var nonEmptyError = try XCTUnwrap(LoomAssetWireMessage.encodeFailureReply(.malformed, operation: .archive, requestId: 1, generation: 1))
        nonEmptyError[3] = 1
        nonEmptyError.append(0)
        XCTAssertNil(LoomAssetEnvelope.decode(nonEmptyError))
    }

    func testMinimalPluginAndWidgetStateRoundTripThroughClientAndProcessorOverWire() throws {
        let processor = LoomAssetProcessor { XCTFail("Watchdog fired") }
        let client = LoomAssetClient { frame, completion in
            processor.prepareMessage(frame, reply: completion)
        }
        let document = Data(#"Text("Hello")"#.utf8)
        let expectedFiles = ["plugin.json": manifest.body, "documents/main.loom": document]
        let archive = zip([manifest, WireZipEntry("documents/main.loom", document)])
        let installed = try PropertyListSerialization.data(fromPropertyList: ["files": expectedFiles], format: .binary, options: 0)
        let widgetJSON = Data(#"{"count":2,"open":true,"rows":["a",null]}"#.utf8)
        let localizationPlist = try PropertyListSerialization.data(fromPropertyList: ["greeting": "Hello"], format: .xml, options: 0)
        let legacyBlob = Data("LST1".utf8) + Data([1, 1, 97, 2])
        let legacyRegistry = Data([6, 1, 5, 2, 105, 100])

        onWorker {
            XCTAssertEqual(try client.files(archive, operation: .archive), expectedFiles)
            XCTAssertEqual(try client.files(installed, operation: .installedPackage), expectedFiles)
            let metadata = try client.value(self.manifest.body, operation: .pluginMetadata)
            XCTAssertEqual(metadata, .record(["format": .int(1)]))
            XCTAssertEqual(LoomAssetValue(metadata.loomValue, limits: .pluginMetadata), metadata)
            XCTAssertEqual(try client.value(widgetJSON, operation: .widgetState),
                           .record(["count": .int(2), "open": .bool(true), "rows": .list([.string("a"), .null])]))
            XCTAssertEqual(try client.value(Data("[1,2]".utf8), operation: .json), .list([.int(1), .int(2)]))
            XCTAssertEqual(try client.value(Data(#"{"event":"tap"}"#.utf8), operation: .widgetCallback), .record(["event": .string("tap")]))
            XCTAssertEqual(try client.value(localizationPlist, operation: .localization), .record(["greeting": .string("Hello")]))
            XCTAssertEqual(try client.value(legacyBlob, operation: .storeBlob), .record(["a": .bool(true)]))
            XCTAssertEqual(try client.value(legacyRegistry, operation: .storeRegistry), .list([.string("id")]))
        }
    }

    func testClientAndProcessorRejectMalformedInputsPathsExpansionAndForgedPayloadsWithNoPartialPackage() throws {
        let processor = LoomAssetProcessor { XCTFail("Watchdog fired") }
        let client = LoomAssetClient { frame, completion in
            processor.prepareMessage(frame, reply: completion)
        }

        onWorker {
            let malformedJSONInputs = [
                Data(#"{"a":"#.utf8), Data(#"{"a":1}x"#.utf8), Data(#"{"a" 1}"#.utf8), Data([0x7b, 0xff, 0x7d])
            ]
            for operation in [Operation.json, .widgetState, .pluginMetadata, .widgetCallback] {
                for bad in malformedJSONInputs {
                    XCTAssertThrowsError(try client.value(bad, operation: operation)) {
                        XCTAssertEqual($0 as? LoomAssetClient.Failure, .malformed)
                    }
                }
            }
            XCTAssertThrowsError(try client.value(Data("[1]".utf8), operation: .widgetState)) {
                XCTAssertEqual($0 as? LoomAssetClient.Failure, .malformed)
            }
            XCTAssertThrowsError(try client.value(Data(#"{"a":1,"a":2}"#.utf8), operation: .pluginMetadata)) {
                XCTAssertEqual($0 as? LoomAssetClient.Failure, .malformed)
            }

            for path in self.escapingPaths {
                let badZip = self.zip([self.manifest, WireZipEntry(path, Data([1]))])
                XCTAssertThrowsError(try client.files(badZip, operation: .archive), path) {
                    XCTAssertEqual($0 as? LoomAssetClient.Failure, .malformed)
                }
                let badInstalled = try PropertyListSerialization.data(fromPropertyList: ["files": ["plugin.json": self.manifest.body, path: Data([1])]], format: .binary, options: 0)
                XCTAssertThrowsError(try client.files(badInstalled, operation: .installedPackage), path) {
                    XCTAssertEqual($0 as? LoomAssetClient.Failure, .malformed)
                }
            }

            for duplicateZip in [
                self.zip([self.manifest, self.manifest]),
                self.zip([self.manifest, WireZipEntry("Plugin.json", Data([1]))])
            ] {
                XCTAssertThrowsError(try client.files(duplicateZip, operation: .archive)) {
                    XCTAssertEqual($0 as? LoomAssetClient.Failure, .malformed)
                }
            }

            var symlink = WireZipEntry("assets/link", Data("../../outside".utf8))
            symlink.mode = 0xa1ff
            XCTAssertThrowsError(try client.files(self.zip([self.manifest, symlink]), operation: .archive)) {
                XCTAssertEqual($0 as? LoomAssetClient.Failure, .malformed)
            }

            let nineMiB = WireZipEntry.zeros("assets/a.bin", repeats: 36_577)
            var secondNineMiB = nineMiB
            secondNineMiB.name = "assets/b.bin"
            var understated = nineMiB
            understated.size = 1024
            for excessive in [
                self.zip([self.manifest, nineMiB, secondNineMiB]),
                self.zip([self.manifest, understated]),
                self.zip([self.manifest, WireZipEntry("documents/main.loom", Data(count: (128 << 10) + 1))]),
                self.zip([self.manifest, WireZipEntry("signature.json", Data(count: (32 << 10) + 1))]),
                self.zip((0 ..< 129).map { WireZipEntry("assets/\($0)", Data()) })
            ] {
                XCTAssertThrowsError(try client.files(excessive, operation: .archive)) {
                    XCTAssertEqual($0 as? LoomAssetClient.Failure, .malformed)
                }
            }

            XCTAssertEqual(try client.files(self.zip([self.manifest]), operation: .archive),
                           ["plugin.json": self.manifest.body])
        }

        var forgedEscaping = Data()
        LoomWireBytes.append(UInt32(0x3141_4d4c), to: &forgedEscaping)
        LoomWireBytes.append(UInt32(1), to: &forgedEscaping)
        let badName = Data("../outside".utf8)
        LoomWireBytes.append(UInt16(badName.count), to: &forgedEscaping)
        LoomWireBytes.append(UInt32(1), to: &forgedEscaping)
        forgedEscaping.append(badName)
        forgedEscaping.append(0x41)
        let forgedEnvelope = try XCTUnwrap(LoomAssetEnvelope(kind: .reply, status: .success, operation: .archive,
                                                             requestId: 1, generation: 1, body: forgedEscaping))
        XCTAssertNil(LoomAssetWireMessage.decodeReply(forgedEnvelope.encode(), expectedOperation: .archive, requestId: 1, generation: 1))

        let listValueBytes = try LoomAssetValuePayload.encode(.list([.int(1)]), limits: .widgetState)
        let forgedWidgetReply = try XCTUnwrap(LoomAssetEnvelope(kind: .reply, status: .success, operation: .widgetState,
                                                                requestId: 1, generation: 1, body: listValueBytes))
        XCTAssertNil(LoomAssetWireMessage.decodeReply(forgedWidgetReply.encode(), expectedOperation: .widgetState, requestId: 1, generation: 1))

        let nonStringL10n = try LoomAssetValuePayload.encode(.record(["k": .int(1)]), limits: .storeRegistry)
        let forgedL10nReply = try XCTUnwrap(LoomAssetEnvelope(kind: .reply, status: .success, operation: .localization,
                                                              requestId: 1, generation: 1, body: nonStringL10n))
        XCTAssertNil(LoomAssetWireMessage.decodeReply(forgedL10nReply.encode(), expectedOperation: .localization, requestId: 1, generation: 1))
    }

    func testTheSynchronousAnswerMatchesTheQueuedOne() throws {
        let processor = LoomAssetProcessor { XCTFail("Watchdog fired") }
        let archive = zip([manifest, WireZipEntry("documents/main.loom", Data("Text(\"Hello\")".utf8))])
        let requests: [(Data, Operation)] = [(archive, .archive), (archive.dropLast(), .archive), (Data("{}".utf8), .widgetState),
                                             (Data("[1]".utf8), .widgetState), (Data("{".utf8), .json), (Data("LST1".utf8), .storeBlob)]
        for (index, request) in requests.enumerated() {
            let frame = try XCTUnwrap(LoomAssetWireMessage.encodeRequest(request.0, operation: request.1, requestId: UInt64(index + 1), generation: 3))
            let queued = expectation(description: "The queued answer")
            var answer: Data?
            processor.prepareMessage(frame) {
                answer = $0
                queued.fulfill()
            }
            wait(for: [queued], timeout: 10)
            XCTAssertEqual(LoomAssetProcessor.answer(frame), try XCTUnwrap(answer))
            XCTAssertNil(LoomAssetProcessor.answer(frame.dropLast()))
        }
        XCTAssertNil(LoomAssetProcessor.answer(Data()))
    }

    func testATransportThatRecoversItselfServesTheNextRequestAtOnce() {
        for recovers in [true, false] {
            var requests = 0
            let transport = ScriptedWireTransport(recoversItself: recovers) { frame in
                requests += 1
                return requests == 1 ? nil : LoomAssetProcessor.answer(frame)
            }
            let client = LoomAssetClient.wire { transport }
            onWorker {
                XCTAssertThrowsError(try client.value(Data("[1]".utf8), operation: .json)) {
                    XCTAssertEqual($0 as? LoomAssetClient.Failure, .unavailable)
                }
                XCTAssertEqual(try? client.value(Data("[1]".utf8), operation: .json), recovers ? .list([.int(1)]) : nil)
            }
            XCTAssertEqual(transport.invalidations, recovers ? 0 : 1)
        }
    }

    func testAnInstalledClientBecomesTheSharedOne() {
        let original = LoomAssetClient.shared, client = LoomAssetClient.wire { nil }
        defer { LoomAssetClient.install(original) }
        LoomAssetClient.install(client)
        XCTAssertTrue(LoomAssetClient.shared === client)
    }

    func testClientRejectsRepliesTaggedForTheWrongOperationAndFailsClosed() throws {
        let validArchive = zip([manifest])
        let validFiles = ["plugin.json": manifest.body]

        let wrongTagPairs: [(requested: Operation, replied: Operation, input: Data, body: Data)] = [
            (.archive, .installedPackage, validArchive, try LoomAssetArchivePayload.encode(validFiles)),
            (.installedPackage, .archive, validArchive, try LoomAssetArchivePayload.encode(validFiles)),
            (.widgetState, .json, Data("{}".utf8), try LoomAssetValuePayload.encode(.record([:]), limits: .json)),
            (.json, .pluginMetadata, Data("{}".utf8), try LoomAssetValuePayload.encode(.record([:]), limits: .pluginMetadata)),
            (.archive, .json, validArchive, try LoomAssetValuePayload.encode(.record([:]), limits: .json)),
            (.json, .archive, Data("{}".utf8), try LoomAssetArchivePayload.encode(validFiles))
        ]

        for pair in wrongTagPairs {
            let transport = ScriptedWireTransport { frame in
                guard let req = LoomAssetWireMessage.decodeRequest(frame) else { return nil }
                return LoomAssetEnvelope(kind: .reply, status: .success, operation: pair.replied,
                                         requestId: req.requestId, generation: req.generation, body: pair.body)?.encode()
            }
            let client = LoomAssetClient.wire { transport }
            onWorker {
                if pair.requested.valueLimits == nil {
                    XCTAssertThrowsError(try client.files(pair.input, operation: pair.requested)) {
                        XCTAssertEqual($0 as? LoomAssetClient.Failure, .invalidReply)
                    }
                } else {
                    XCTAssertThrowsError(try client.value(pair.input, operation: pair.requested)) {
                        XCTAssertEqual($0 as? LoomAssetClient.Failure, .invalidReply)
                    }
                }
            }
            XCTAssertEqual(transport.invalidations, 1)
        }

        let wrongErrorTag = ScriptedWireTransport { frame in
            guard let req = LoomAssetWireMessage.decodeRequest(frame) else { return nil }
            return LoomAssetWireMessage.encodeFailureReply(.malformed, operation: .json,
                                                           requestId: req.requestId, generation: req.generation)
        }
        let errorClient = LoomAssetClient.wire { wrongErrorTag }
        onWorker {
            XCTAssertThrowsError(try errorClient.value(Data("{}".utf8), operation: .widgetState)) {
                XCTAssertEqual($0 as? LoomAssetClient.Failure, .invalidReply)
            }
        }
        XCTAssertEqual(wrongErrorTag.invalidations, 1)

        for mismatch in ["id", "generation"] {
            let transport = ScriptedWireTransport { frame in
                guard let req = LoomAssetWireMessage.decodeRequest(frame) else { return nil }
                let reqId = mismatch == "id" ? req.requestId + 1 : req.requestId
                let gen = mismatch == "generation" ? req.generation + 1 : req.generation
                return LoomAssetWireMessage.encodeValueReply(.record([:]), operation: req.operation,
                                                             requestId: reqId, generation: gen)
            }
            let client = LoomAssetClient.wire { transport }
            onWorker {
                XCTAssertThrowsError(try client.value(Data("{}".utf8), operation: .widgetState)) {
                    XCTAssertEqual($0 as? LoomAssetClient.Failure, .invalidReply)
                }
            }
            XCTAssertEqual(transport.invalidations, 1)
        }

        let missingClient = LoomAssetClient.wire { nil }
        XCTAssertThrowsError(try missingClient.value(Data("{}".utf8), operation: .json)) {
            XCTAssertEqual($0 as? LoomAssetClient.Failure, .unavailable)
        }
        onWorker {
            XCTAssertThrowsError(try missingClient.value(Data("{}".utf8), operation: .json)) {
                XCTAssertEqual($0 as? LoomAssetClient.Failure, .unavailable)
            }
            XCTAssertThrowsError(try missingClient.value(Data(), operation: .json)) {
                XCTAssertEqual($0 as? LoomAssetClient.Failure, .malformed)
            }
            XCTAssertThrowsError(try missingClient.value(Data(count: Operation.json.maxInputBytes + 1), operation: .json)) {
                XCTAssertEqual($0 as? LoomAssetClient.Failure, .malformed)
            }
        }
    }

    private func zip(_ entries: [WireZipEntry]) -> Data {
        var bodies = Data()
        var directory = Data()
        for entry in entries {
            let name = Data(entry.name.utf8)
            let shared = fields([(entry.method, 2), (0, 4), (entry.checksum, 4), (entry.body.count, 4), (entry.size, 4), (name.count, 2)])
            directory.append(fields([(0x02014b50, 4), (20, 2), (20, 2), (0, 2)]))
            directory.append(shared)
            directory.append(fields([(0, 8), (entry.mode << 16, 4), (bodies.count, 4)]))
            directory.append(name)
            bodies.append(fields([(0x04034b50, 4), (20, 2), (0, 2)]))
            bodies.append(shared)
            bodies.append(fields([(0, 2)]))
            bodies.append(name)
            bodies.append(entry.body)
        }
        let end = fields([(0x06054b50, 4), (0, 4), (entries.count, 2), (entries.count, 2), (directory.count, 4), (bodies.count, 4), (0, 2)])
        return bodies + directory + end
    }

    private func fields(_ values: [(value: Int, bytes: Int)]) -> Data {
        var data = Data()
        for field in values {
            for index in 0 ..< field.bytes { data.append(UInt8(truncatingIfNeeded: field.value >> (index * 8))) }
        }
        return data
    }
}

private final class ScriptedWireTransport: LoomAssetWireTransport {
    let recoversItself: Bool
    private let lock = NSLock()
    private(set) var invalidations = 0
    private let responder: (Data) -> Data?

    init(recoversItself: Bool = false, responder: @escaping (Data) -> Data?) {
        self.recoversItself = recoversItself
        self.responder = responder
    }

    func start(onDisconnect: @escaping () -> Void) {}

    func send(_ request: Data, completion: @escaping (Data?) -> Void) {
        completion(responder(request))
    }

    func invalidate() {
        lock.lock()
        invalidations += 1
        lock.unlock()
    }
}

private struct WireZipEntry {
    var name: String
    var body: Data
    var method = 0
    var size: Int
    var checksum: Int
    var mode = 0x81a4

    init(_ name: String, _ body: Data) {
        self.name = name
        self.body = body
        size = body.count
        checksum = Self.checksum([UInt8](body))
    }

    static func zeros(_ name: String, repeats: Int) -> WireZipEntry {
        var packed: [UInt8] = []
        var pending = 0
        var width = 0
        func write(_ bits: String) {
            for bit in bits.utf8 {
                pending |= Int(bit - 48) << width
                width += 1
                if width == 8 {
                    packed.append(UInt8(pending))
                    pending = 0
                    width = 0
                }
            }
        }
        let finalFixedBlock = "110", zeroLiteral = "00110000", repeat258 = "1100010100000", endOfBlock = "0000000"
        write(finalFixedBlock + zeroLiteral)
        for _ in 0 ..< repeats { write(repeat258) }
        write(endOfBlock + "0000000")
        var entry = WireZipEntry(name, Data(packed))
        entry.method = 8
        entry.size = 1 + repeats * 258
        entry.checksum = checksum([UInt8](repeating: 0, count: entry.size))
        return entry
    }

    private static func checksum(_ bytes: [UInt8]) -> Int {
        var crc: UInt32 = 0xffff_ffff
        for byte in bytes { crc = table[Int(UInt8(truncatingIfNeeded: crc) ^ byte)] ^ (crc >> 8) }
        return Int(~crc)
    }

    private static let table = (0 ..< 256).map { index -> UInt32 in
        (0 ..< 8).reduce(UInt32(index)) { crc, _ in crc & 1 == 1 ? 0xedb8_8320 ^ (crc >> 1) : crc >> 1 }
    }
}
