import Foundation
import LoomAssetWire

public final class LoomAssetProcessor {
    public typealias Status = LoomAssetServiceInterface.Status

    public enum Output: Equatable {
        case files([String: Data])
        case value(Data)
    }

    private let lock = NSLock()
    private var requests = 0
    private var pendingBytes = 0
    private let queue = DispatchQueue(label: "loom.assets", attributes: .concurrent)
    private let workers = DispatchSemaphore(value: 2)
    private let watchdog: LoomAssetWatchdog

    public init(terminate: @escaping () -> Void) {
        watchdog = LoomAssetWatchdog(queue: DispatchQueue(label: "loom.assets.watchdog"), terminate: terminate)
    }

    public func prepare(_ input: Data, operation rawOperation: Int32, reply: @escaping (Status, Output?) -> Void) {
        guard let operation = LoomAssetServiceInterface.Operation(rawValue: rawOperation),
              !input.isEmpty, input.count <= operation.maxInputBytes else {
            reply(.malformed, nil)
            return
        }
        let reservedBytes = input.count + operation.maxReplyBytes
        guard reserve(reservedBytes) else { reply(.busy, nil); return }
        let deadline = DispatchTime.now() + operation.executionSeconds
        queue.async {
            defer { self.release(reservedBytes) }
            guard self.workers.wait(timeout: deadline) == .success else {
                reply(.busy, nil)
                return
            }
            defer { self.workers.signal() }
            guard DispatchTime.now() < deadline else {
                reply(.busy, nil)
                return
            }
            let watch = self.watchdog.begin(until: deadline)
            defer { self.watchdog.end(watch) }
            do {
                let output = try autoreleasepool { try Self.output(input, operation: operation) }
                reply(.success, output)
            } catch {
                reply(.malformed, nil)
            }
        }
    }

    public func prepareMessage(_ requestData: Data, reply: @escaping (Data?) -> Void) {
        guard let decoded = LoomAssetWireMessage.decodeRequest(requestData) else {
            reply(nil)
            return
        }
        prepare(decoded.input, operation: decoded.operation.rawValue) { status, output in
            reply(Self.encode(status, output, operation: decoded.operation, requestId: decoded.requestId, generation: decoded.generation))
        }
    }

    public static func answer(_ requestData: Data) -> Data? {
        guard let decoded = LoomAssetWireMessage.decodeRequest(requestData) else { return nil }
        let output = try? autoreleasepool { try Self.output(decoded.input, operation: decoded.operation) }
        return encode(output == nil ? .malformed : .success, output, operation: decoded.operation,
                      requestId: decoded.requestId, generation: decoded.generation)
    }

    private static func encode(_ status: Status, _ output: Output?, operation: LoomAssetServiceInterface.Operation,
                               requestId: UInt64, generation: UInt64) -> Data? {
        let encoded: Data?
        switch output {
        case let .files(files)? where status == .success:
            encoded = LoomAssetWireMessage.encodeFilesReply(files, operation: operation, requestId: requestId, generation: generation)
        case let .value(payload)? where status == .success:
            encoded = LoomAssetWireMessage.encodeValueReply(payload, operation: operation, requestId: requestId, generation: generation)
        default:
            encoded = nil
        }
        return encoded ?? LoomAssetWireMessage.encodeFailureReply(status == .success ? .malformed : status, operation: operation,
                                                                  requestId: requestId, generation: generation)
    }

    private static func output(_ input: Data, operation: LoomAssetServiceInterface.Operation) throws -> Output {
        switch operation {
        case .archive, .installedPackage:
            let files = try operation == .archive ? LoomAssetArchiveParser.files(input) : LoomAssetArchiveParser.installedFiles(input)
            try LoomAssetArchivePayload.checkedSize(files)
            return .files(files)
        case .json, .widgetState, .pluginMetadata, .widgetCallback:
            guard let limits = operation.valueLimits else { throw LoomAssetValuePayload.Failure.malformed }
            let value = try LoomAssetJSONParser.parse(input, limits: limits, requiresRecord: operation == .widgetState || operation == .widgetCallback,
                                                        uniqueKeys: operation == .pluginMetadata)
            return .value(try LoomAssetValuePayload.encode(value, limits: limits))
        case .storeRegistry, .storeBlob:
            guard let limits = operation.valueLimits else { throw LoomAssetValuePayload.Failure.malformed }
            let value = try LoomAssetLegacyStoreParser.parse(input, blob: operation == .storeBlob, limits: limits)
            return .value(try LoomAssetValuePayload.encode(value, limits: limits))
        case .localization:
            return .value(try localization(input))
        }
    }

    package static func localization(_ input: Data) throws -> Data {
        let limits = LoomAssetValuePayload.Limits.storeRegistry
        guard !input.isEmpty, input.count <= limits.inputBytes,
              let strings = try PropertyListSerialization.propertyList(from: input, options: [], format: nil) as? [String: String],
              strings.count < limits.nodes else { throw LoomAssetValuePayload.Failure.malformed }
        return try LoomAssetValuePayload.encode(.record(strings.mapValues(LoomAssetValue.string)), limits: limits)
    }

    private func reserve(_ count: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard requests < LoomAssetServiceInterface.maxRequests,
              count <= LoomAssetServiceInterface.maxPendingBytes - pendingBytes else { return false }
        requests += 1
        pendingBytes += count
        return true
    }

    private func release(_ count: Int) {
        lock.lock()
        requests -= 1
        pendingBytes -= count
        lock.unlock()
    }
}

#if !canImport(ObjectiveC)
private func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result {
    try body()
}
#endif
