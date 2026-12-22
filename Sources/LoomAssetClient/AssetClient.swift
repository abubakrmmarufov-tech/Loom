import Foundation
import LoomAssetWire

public protocol LoomAssetWireTransport: AnyObject {
    var recoversItself: Bool { get }
    func start(onDisconnect: @escaping () -> Void)
    func send(_ request: Data, completion: @escaping (Data?) -> Void)
    func invalidate()
}

public extension LoomAssetWireTransport {
    var recoversItself: Bool { false }
}

private final class ClosureAssetWireTransport: LoomAssetWireTransport {
    private let lock = NSLock()
    private var active = true
    private let sender: (Data, @escaping (Data?) -> Void) -> Void

    init(_ sender: @escaping (Data, @escaping (Data?) -> Void) -> Void) {
        self.sender = sender
    }

    func start(onDisconnect: @escaping () -> Void) {}

    func send(_ request: Data, completion: @escaping (Data?) -> Void) {
        lock.lock()
        let allowed = active
        lock.unlock()
        guard allowed else {
            completion(nil)
            return
        }
        sender(request, completion)
    }

    func invalidate() {
        lock.lock()
        active = false
        lock.unlock()
    }
}

public final class LoomAssetClient {
    private static let sharedLock = NSLock()
    private static var installed: LoomAssetClient?

    public static var shared: LoomAssetClient {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        return installed ?? bundled
    }

    public static func install(_ client: LoomAssetClient) {
        sharedLock.lock()
        defer { sharedLock.unlock() }
        installed = client
    }

    #if canImport(ObjectiveC)
    private static let bundled = LoomAssetClient {
        let services = Bundle.main.bundleURL.appendingPathComponent("Contents/XPCServices", isDirectory: true)
        let url = services.appendingPathComponent(LoomAssetServiceInterface.bundleName, isDirectory: true)
        guard let bundleID = Bundle(url: url)?.bundleIdentifier else { return nil }
        return NSXPCConnection(serviceName: bundleID)
    }
    #else
    private static let bundled = LoomAssetClient.wire { nil }
    #endif

    public enum Failure: Error, Equatable {
        case malformed
        case invalidReply
        case unavailable
        case busy
    }

    private enum Backend {
        case wire(() -> LoomAssetWireTransport?)
        #if canImport(ObjectiveC)
        case xpc(() -> NSXPCConnection?)
        #endif
    }

    private let backend: Backend
    private let lock = NSLock()
    private var wireTransport: LoomAssetWireTransport?
    private var wireGeneration: UInt64 = 0
    private var nextRequestId: UInt64 = 0
    #if canImport(ObjectiveC)
    private var connection: NSXPCConnection?
    #endif
    private var requests = 0
    private var pendingBytes = 0
    private var reconnectAfter = DispatchTime.now()

    private init(wireTransport: @escaping () -> LoomAssetWireTransport?) {
        backend = .wire(wireTransport)
    }

    public static func wire(_ makeTransport: @escaping () -> LoomAssetWireTransport?) -> LoomAssetClient {
        LoomAssetClient(wireTransport: makeTransport)
    }

    public convenience init(sendFrame: @escaping (Data, @escaping (Data?) -> Void) -> Void) {
        self.init(wireTransport: { ClosureAssetWireTransport(sendFrame) })
    }

    #if canImport(ObjectiveC)
    public init(makeConnection: @escaping () -> NSXPCConnection?) {
        backend = .xpc(makeConnection)
    }
    #endif

    public func files(_ input: Data, operation: LoomAssetServiceInterface.Operation) throws -> [String: Data] {
        guard operation.valueLimits == nil else { throw Failure.malformed }
        guard case let .files(files) = try request(input, operation: operation) else { throw Failure.invalidReply }
        return files
    }

    public func value(_ input: Data, operation: LoomAssetServiceInterface.Operation) throws -> LoomAssetValue {
        guard let limits = operation.valueLimits else { throw Failure.malformed }
        guard case let .value(value) = try request(input, operation: operation, limits: limits) else { throw Failure.invalidReply }
        return value
    }

    private enum Payload {
        case value(LoomAssetValue)
        case files([String: Data])
    }

    private func request(_ input: Data, operation: LoomAssetServiceInterface.Operation,
                         limits: LoomAssetValuePayload.Limits? = nil) throws -> Payload {
        guard !Thread.isMainThread else { throw Failure.unavailable }
        guard !input.isEmpty, input.count <= operation.maxInputBytes else { throw Failure.malformed }
        switch backend {
        case let .wire(makeTransport):
            return try requestWire(input, operation: operation, makeTransport: makeTransport)
        #if canImport(ObjectiveC)
        case let .xpc(makeConnection):
            return try requestXPC(input, operation: operation, limits: limits, makeConnection: makeConnection)
        #endif
        }
    }

    private func requestWire(_ input: Data, operation: LoomAssetServiceInterface.Operation,
                             makeTransport: () -> LoomAssetWireTransport?) throws -> Payload {
        let maximumReply = operation.maxReplyBytes
        let deadline = DispatchTime.now() + operation.totalSeconds
        let reservedBytes = input.count + maximumReply
        let (transport, generation, requestId) = try reserveWire(reservedBytes, makeTransport: makeTransport)
        defer { release(reservedBytes) }
        guard let frame = LoomAssetWireMessage.encodeRequest(input, operation: operation,
                                                             requestId: requestId, generation: generation) else {
            throw Failure.malformed
        }
        let result = Reply()
        transport.send(frame) { responseData in
            guard let responseData else {
                result.resolve(.failure(.unavailable))
                return
            }
            guard let decoded = LoomAssetWireMessage.decodeReply(responseData, expectedOperation: operation,
                                                                 requestId: requestId, generation: generation) else {
                result.resolve(.failure(.invalidReply))
                return
            }
            switch decoded {
            case let .success(.files(files)):
                result.resolve(.success(.files(files)))
            case let .success(.value(value)):
                result.resolve(.success(.value(value)))
            case .status(.malformed):
                result.resolve(.failure(.malformed))
            case .status(.busy):
                result.resolve(.failure(.busy))
            case .status(.unavailable):
                result.resolve(.failure(.unavailable))
            case .status(.success):
                result.resolve(.failure(.invalidReply))
            }
        }
        guard let outcome = result.wait(until: deadline) else {
            invalidateWire(transport, retryDelay: 2)
            throw Failure.unavailable
        }
        if case .failure(.invalidReply) = outcome {
            invalidateWire(transport, retryDelay: 2)
        } else if case .failure(.unavailable) = outcome {
            invalidateWire(transport, retryDelay: 1)
        }
        let payload = try outcome.get()
        lock.lock()
        defer { lock.unlock() }
        guard wireTransport === transport, wireGeneration == generation else { throw Failure.unavailable }
        return payload
    }

    private func reserveWire(_ count: Int, makeTransport: () -> LoomAssetWireTransport?) throws -> (LoomAssetWireTransport, UInt64, UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard requests < LoomAssetServiceInterface.maxRequests,
              count <= LoomAssetServiceInterface.maxPendingBytes - pendingBytes else { throw Failure.busy }
        guard DispatchTime.now() >= reconnectAfter else { throw Failure.unavailable }
        let current: LoomAssetWireTransport
        if let wireTransport {
            current = wireTransport
        } else {
            guard let created = makeTransport() else { throw Failure.unavailable }
            wireGeneration &+= 1
            if wireGeneration == 0 { wireGeneration = 1 }
            created.start { [weak self, weak created] in
                if let created { self?.invalidateWire(created, retryDelay: 1) }
            }
            wireTransport = created
            current = created
        }
        nextRequestId &+= 1
        if nextRequestId == 0 { nextRequestId = 1 }
        requests += 1
        pendingBytes += count
        return (current, wireGeneration, nextRequestId)
    }

    private func invalidateWire(_ disconnected: LoomAssetWireTransport, retryDelay: TimeInterval) {
        guard !disconnected.recoversItself else { return }
        lock.lock()
        guard wireTransport === disconnected else { lock.unlock(); return }
        wireTransport = nil
        reconnectAfter = .now() + retryDelay
        lock.unlock()
        disconnected.invalidate()
    }

    #if canImport(ObjectiveC)
    private func requestXPC(_ input: Data, operation: LoomAssetServiceInterface.Operation,
                            limits: LoomAssetValuePayload.Limits?,
                            makeConnection: () -> NSXPCConnection?) throws -> Payload {
        let maximumReply = operation.maxReplyBytes
        let deadline = DispatchTime.now() + operation.totalSeconds
        let reservedBytes = input.count + maximumReply
        let connection = try reserveXPC(reservedBytes, makeConnection: makeConnection)
        defer { release(reservedBytes) }
        let result = Reply()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in result.resolve(.failure(.unavailable)) })
            as? LoomAssetServiceProtocol else { throw Failure.unavailable }
        proxy.prepare(input, operation: operation.rawValue) { status, data, files in
            let reply: Result<Payload, Failure>
            do {
                switch (LoomAssetServiceInterface.Status(rawValue: status), data, files) {
                case let (.success?, data?, nil) where (1...maximumReply).contains(data.count):
                    guard let limits else { throw Failure.invalidReply }
                    reply = .success(.value(try LoomAssetValuePayload.decode(data, limits: limits)))
                case let (.success?, nil, records?) where limits == nil:
                    let files = try Self.files(records)
                    try LoomAssetArchivePayload.checkedSize(files)
                    reply = .success(.files(files))
                case (.malformed?, nil, nil):
                    reply = .failure(.malformed)
                case (.busy?, nil, nil):
                    reply = .failure(.busy)
                case (.unavailable?, nil, nil):
                    reply = .failure(.unavailable)
                default:
                    reply = .failure(.invalidReply)
                }
            } catch {
                reply = .failure(.invalidReply)
            }
            result.resolve(reply)
        }
        guard let outcome = result.wait(until: deadline) else {
            invalidateXPC(connection, retryDelay: 2)
            throw Failure.unavailable
        }
        if case .failure(.invalidReply) = outcome {
            invalidateXPC(connection, retryDelay: 2)
        }
        let payload = try outcome.get()
        lock.lock()
        defer { lock.unlock() }
        guard self.connection === connection else { throw Failure.unavailable }
        return payload
    }

    private static func files(_ records: NSDictionary) throws -> [String: Data] {
        guard (1...LoomAssetArchivePayload.maximumFiles).contains(records.count) else { throw Failure.invalidReply }
        var files: [String: Data] = [:]
        files.reserveCapacity(records.count)
        for case let (name as String, file as Data) in records {
            files[name] = file
        }
        guard files.count == records.count else { throw Failure.invalidReply }
        return files
    }

    private func reserveXPC(_ count: Int, makeConnection: () -> NSXPCConnection?) throws -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        guard requests < LoomAssetServiceInterface.maxRequests,
              count <= LoomAssetServiceInterface.maxPendingBytes - pendingBytes else { throw Failure.busy }
        guard DispatchTime.now() >= reconnectAfter else { throw Failure.unavailable }
        let current: NSXPCConnection
        if let connection {
            current = connection
        } else {
            guard let created = makeConnection() else { throw Failure.unavailable }
            created.remoteObjectInterface = LoomAssetServiceInterface.make()
            created.invalidationHandler = { [weak self, weak created] in
                if let created { self?.invalidateXPC(created, retryDelay: 1) }
            }
            created.interruptionHandler = created.invalidationHandler
            created.resume()
            connection = created
            current = created
        }
        requests += 1
        pendingBytes += count
        return current
    }

    private func invalidateXPC(_ disconnected: NSXPCConnection, retryDelay: TimeInterval) {
        lock.lock()
        guard connection === disconnected else { lock.unlock(); return }
        connection = nil
        reconnectAfter = .now() + retryDelay
        lock.unlock()
        disconnected.invalidate()
    }
    #endif

    private func release(_ count: Int) {
        lock.lock()
        requests -= 1
        pendingBytes -= count
        lock.unlock()
    }

    private final class Reply {
        private let lock = NSLock()
        private let semaphore = DispatchSemaphore(value: 0)
        private var result: Result<Payload, Failure>?

        func resolve(_ outcome: Result<Payload, Failure>) {
            lock.lock()
            guard result == nil else { lock.unlock(); return }
            result = outcome
            lock.unlock()
            semaphore.signal()
        }

        func wait(until deadline: DispatchTime) -> Result<Payload, Failure>? {
            guard semaphore.wait(timeout: deadline) == .success else { return nil }
            lock.lock()
            defer { lock.unlock() }
            return result
        }
    }
}
