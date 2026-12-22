import Foundation

private struct AssetFrameWriter {
    var data: Data

    init(capacity: Int) {
        data = Data(capacity: capacity)
    }

    mutating func putByte(_ value: UInt8) {
        data.append(value)
    }

    mutating func put<T: FixedWidthInteger>(_ value: T) {
        for shift in stride(from: T.bitWidth - 8, through: 0, by: -8) {
            data.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }
}

private struct AssetFrameReader {
    let data: Data
    private(set) var offset: Int

    init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    var remaining: Int {
        data.endIndex - offset
    }

    mutating func takeByte() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return data[offset]
    }

    mutating func take<T: FixedWidthInteger>(_ type: T.Type = T.self) -> T? {
        let width = T.bitWidth / 8
        guard remaining >= width else { return nil }
        var raw: UInt64 = 0
        for index in offset ..< offset + width {
            raw = (raw << 8) | UInt64(data[index])
        }
        offset += width
        return T(truncatingIfNeeded: raw)
    }
}

public struct LoomAssetEnvelope: Equatable {
    public typealias Operation = LoomAssetServiceInterface.Operation
    public typealias Status = LoomAssetServiceInterface.Status

    public enum Kind: UInt8, Equatable {
        case request = 1
        case reply = 2
    }

    public static let magic: UInt32 = 0x4c41_5331
    public static let currentVersion: UInt16 = 1
    public static let headerBytes = 36

    public let version: UInt16
    public let kind: Kind
    public let status: Status
    public let operation: Operation
    public let requestId: UInt64
    public let generation: UInt64
    public let body: Data

    public init?(version: UInt16 = LoomAssetEnvelope.currentVersion, kind: Kind, status: Status = .success,
                 operation: Operation, requestId: UInt64, generation: UInt64 = 1, body: Data) {
        guard version == Self.currentVersion, requestId > 0, generation > 0,
              Self.acceptsLength(body.count, kind: kind, status: status, operation: operation) else {
            return nil
        }
        self.version = version
        self.kind = kind
        self.status = status
        self.operation = operation
        self.requestId = requestId
        self.generation = generation
        self.body = body
    }

    public static func acceptsLength(_ length: Int, kind: Kind, status: Status, operation: Operation) -> Bool {
        guard length >= 0 else { return false }
        switch kind {
        case .request:
            return status == .success && (1...operation.maxInputBytes).contains(length)
        case .reply:
            if status == .success {
                return (1...operation.maxReplyBytes).contains(length)
            }
            return length == 0
        }
    }

    public func encode() -> Data {
        var writer = AssetFrameWriter(capacity: Self.headerBytes + body.count)
        writer.put(UInt32(body.count))
        writer.put(Self.magic)
        writer.put(version)
        writer.putByte(kind.rawValue)
        writer.putByte(UInt8(status.rawValue))
        writer.put(UInt32(operation.rawValue))
        writer.put(requestId)
        writer.put(generation)
        writer.put(UInt32(0))
        writer.data.append(body)
        return writer.data
    }

    public static func decode(_ data: Data) -> LoomAssetEnvelope? {
        guard data.count >= headerBytes else { return nil }
        var reader = AssetFrameReader(data)
        guard let rawLength = reader.take(UInt32.self),
              reader.take(UInt32.self) == magic,
              let version = reader.take(UInt16.self), version == currentVersion,
              let rawKind = reader.takeByte(), let kind = Kind(rawValue: rawKind),
              let rawStatus = reader.takeByte(), let status = Status(rawValue: Int32(rawStatus)),
              let rawOperation = reader.take(UInt32.self),
              let operationCode = Int32(exactly: rawOperation),
              let operation = Operation(rawValue: operationCode),
              let requestId = reader.take(UInt64.self), requestId > 0,
              let generation = reader.take(UInt64.self), generation > 0,
              reader.take(UInt32.self) == 0 else {
            return nil
        }
        let length = Int(rawLength)
        guard acceptsLength(length, kind: kind, status: status, operation: operation),
              reader.remaining == length else {
            return nil
        }
        let body = Data(data[reader.offset ..< data.endIndex])
        return LoomAssetEnvelope(version: version, kind: kind, status: status, operation: operation,
                                 requestId: requestId, generation: generation, body: body)
    }
}

public enum LoomAssetDecodedOutput: Equatable {
    case files([String: Data])
    case value(LoomAssetValue)
}

public enum LoomAssetWireResult: Equatable {
    case success(LoomAssetDecodedOutput)
    case status(LoomAssetServiceInterface.Status)
}

public enum LoomAssetWireMessage {
    public typealias Operation = LoomAssetServiceInterface.Operation
    public typealias Status = LoomAssetServiceInterface.Status

    public static func encodeRequest(_ input: Data, operation: Operation,
                                     requestId: UInt64 = 1, generation: UInt64 = 1) -> Data? {
        guard let envelope = LoomAssetEnvelope(kind: .request, status: .success, operation: operation,
                                               requestId: requestId, generation: generation, body: input) else {
            return nil
        }
        return envelope.encode()
    }

    public static func decodeRequest(_ data: Data) -> (requestId: UInt64, generation: UInt64, operation: Operation, input: Data)? {
        guard let envelope = LoomAssetEnvelope.decode(data), envelope.kind == .request else { return nil }
        return (envelope.requestId, envelope.generation, envelope.operation, envelope.body)
    }

    public static func encodeFilesReply(_ files: [String: Data], operation: Operation,
                                        requestId: UInt64 = 1, generation: UInt64 = 1) -> Data? {
        guard operation.valueLimits == nil,
              let payload = try? LoomAssetArchivePayload.encode(files),
              let envelope = LoomAssetEnvelope(kind: .reply, status: .success, operation: operation,
                                               requestId: requestId, generation: generation, body: payload) else {
            return nil
        }
        return envelope.encode()
    }

    public static func encodeValueReply(_ valuePayload: Data, operation: Operation,
                                        requestId: UInt64 = 1, generation: UInt64 = 1) -> Data? {
        guard let limits = operation.valueLimits,
              let value = try? LoomAssetValuePayload.decode(valuePayload, limits: limits),
              acceptsDecodedValue(value, for: operation),
              let envelope = LoomAssetEnvelope(kind: .reply, status: .success, operation: operation,
                                               requestId: requestId, generation: generation, body: valuePayload) else {
            return nil
        }
        return envelope.encode()
    }

    public static func encodeValueReply(_ value: LoomAssetValue, operation: Operation,
                                        requestId: UInt64 = 1, generation: UInt64 = 1) -> Data? {
        guard let limits = operation.valueLimits,
              acceptsDecodedValue(value, for: operation),
              let payload = try? LoomAssetValuePayload.encode(value, limits: limits) else {
            return nil
        }
        return encodeValueReply(payload, operation: operation, requestId: requestId, generation: generation)
    }

    public static func encodeFailureReply(_ status: Status, operation: Operation,
                                          requestId: UInt64 = 1, generation: UInt64 = 1) -> Data? {
        guard status != .success,
              let envelope = LoomAssetEnvelope(kind: .reply, status: status, operation: operation,
                                               requestId: requestId, generation: generation, body: Data()) else {
            return nil
        }
        return envelope.encode()
    }

    public static func decodeReply(_ data: Data, expectedOperation: Operation,
                                   requestId: UInt64 = 1, generation: UInt64 = 1) -> LoomAssetWireResult? {
        guard let envelope = LoomAssetEnvelope.decode(data),
              envelope.kind == .reply,
              envelope.requestId == requestId,
              envelope.generation == generation,
              envelope.operation == expectedOperation else {
            return nil
        }
        guard envelope.status == .success else {
            return .status(envelope.status)
        }
        if let limits = expectedOperation.valueLimits {
            guard let value = try? LoomAssetValuePayload.decode(envelope.body, limits: limits),
                  acceptsDecodedValue(value, for: expectedOperation) else {
                return nil
            }
            return .success(.value(value))
        }
        guard let files = try? LoomAssetArchivePayload.decode(envelope.body),
              (try? LoomAssetArchivePayload.checkedSize(files)) != nil else {
            return nil
        }
        return .success(.files(files))
    }

    private static func acceptsDecodedValue(_ value: LoomAssetValue, for operation: Operation) -> Bool {
        if operation.requiresRecord {
            guard case let .record(fields) = value else { return false }
            if operation == .localization {
                return fields.values.allSatisfy {
                    if case .string = $0 { return true }
                    return false
                }
            }
        }
        return true
    }
}
