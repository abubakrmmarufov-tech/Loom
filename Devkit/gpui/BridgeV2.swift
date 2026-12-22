#if DEBUG && os(macOS)
import Foundation
import QuartzCore

struct BridgeV2 {
    enum Opcode: UInt32 {
        case begin = 1, end, quad, linearGradient, image, path
        case pushClip, popClip, pushOpacity, popOpacity, pushTransform, popTransform
        case registerImage, releaseImage, registerPath, releasePath
        case radialGradient = 64, sweepGradient, beginMask, maskContent, endMask
    }

    private(set) var bytes = [UInt8]()

    mutating func word(_ value: UInt32) {
        bytes.append(UInt8(truncatingIfNeeded: value))
        bytes.append(UInt8(truncatingIfNeeded: value >> 8))
        bytes.append(UInt8(truncatingIfNeeded: value >> 16))
        bytes.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    mutating func scalar(_ value: Float) { word(value.bitPattern) }

    mutating func wide(_ value: UInt64) {
        word(UInt32(truncatingIfNeeded: value))
        word(UInt32(value >> 32))
    }

    mutating func record(_ opcode: Opcode, payloadBytes: Int = 0) {
        word(opcode.rawValue)
        word(UInt32(8 + payloadBytes))
    }

    mutating func begin(sequence: UInt64, seconds: Double) {
        bytes.removeAll(keepingCapacity: true)
        record(.begin, payloadBytes: 24)
        word(2)
        word(1)
        wide(sequence)
        wide(seconds.bitPattern)
    }

    mutating func rect(_ rect: CGRect) {
        for value in [rect.origin.x, rect.origin.y, rect.size.width, rect.size.height] { scalar(Float(value)) }
    }

    mutating func radii(_ tl: Float, _ tr: Float, _ br: Float, _ bl: Float) {
        scalar(tl)
        scalar(tr)
        scalar(br)
        scalar(bl)
    }

    mutating func resource(handle: UInt64, generation: UInt64) {
        wide(handle)
        wide(generation)
    }

    mutating func append(_ data: Data) { bytes.append(contentsOf: data) }

    mutating func end() -> Data {
        record(.end)
        return Data(bytes)
    }
}

private final class MetalThread {
    private let condition = NSCondition()
    private var tasks = [() -> Void]()
    private var pending = [UInt64: Int]()
    private var failed = Set<UInt64>()
    private var encodingTimes = [UInt64: [Double]]()

    init() {
        let thread = Thread { [self] in
            while true {
                condition.lock()
                while tasks.isEmpty { condition.wait() }
                let work = tasks.removeFirst()
                condition.unlock()
                autoreleasepool(invoking: work)
            }
        }
        thread.name = "Loom.GPUI.Present"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func enqueue(_ work: @escaping () -> Void) {
        condition.lock()
        tasks.append(work)
        condition.signal()
        condition.unlock()
    }

    func submit(_ surface: UInt64, _ data: Data) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard failed.remove(surface) == nil else { return false }
        pending[surface, default: 0] += 1
        tasks.append { [self] in
            condition.lock()
            let remaining = (pending[surface] ?? 1) - 1
            pending[surface] = remaining > 0 ? remaining : nil
            condition.unlock()
            let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let ok = remaining == 0 ? loom_gpui_v2_submit(surface, data as CFData)
                                    : loom_gpui_v2_resources(surface, data as CFData)
            if remaining == 0 { encodingTimes[surface]?.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 1e6) }
            if !ok {
                condition.lock()
                failed.insert(surface)
                condition.unlock()
                NSLog("Loom GPUI rejected frame for surface %llu", surface)
            }
        }
        condition.signal()
        return true
    }

    func isReady(_ surface: UInt64) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return pending[surface, default: 0] < 3
    }

    func takeEncodingTimes(_ surface: UInt64) -> [Double] {
        sync { [self] in
            defer { encodingTimes[surface] = [] }
            return encodingTimes[surface] ?? []
        }
    }

    func destroy(_ surface: UInt64) {
        enqueue { [self] in
            loom_gpui_v2_destroy(surface)
            encodingTimes[surface] = nil
            CATransaction.flush()
            condition.lock()
            failed.remove(surface)
            condition.unlock()
        }
    }

    func sync<T>(_ work: @escaping () -> T) -> T {
        let done = DispatchSemaphore(value: 0)
        var result: T?
        enqueue {
            result = work()
            done.signal()
        }
        done.wait()
        return result!
    }
}

extension BridgeV2 {
    private static let worker = MetalThread()

    static func transform(_ operation: String, _ input: [Any]) -> Any? {
        guard input.count >= 2 else { return nil }
        if operation == "submit", input.count == 3, let id = input[1] as? NSNumber,
           let data = input[2] as? Data, data.count >= 40 {
            return worker.submit(id.uint64Value, data)
        }
        if operation == "ready", input.count == 2, let id = input[1] as? NSNumber {
            return worker.isReady(id.uint64Value)
        }
        if operation == "statistics", input.count == 2, let id = input[1] as? NSNumber {
            return worker.sync {
                var values = [Double](repeating: 0, count: 11)
                return loom_gpui_v2_statistics_read(id.uint64Value, &values, values.count) ? values : nil
            } as [Double]?
        }
        if operation == "encodingTimes", input.count == 2, let id = input[1] as? NSNumber {
            return worker.takeEncodingTimes(id.uint64Value)
        }
        if operation == "destroy", input.count == 2, let id = input[1] as? NSNumber {
            worker.destroy(id.uint64Value)
            return true
        }
        let i = operation == "render" ? 1 : 2
        guard input.count == 5, let w = input[i] as? NSNumber, let h = input[i + 1] as? NSNumber,
              let s = input[i + 2] as? NSNumber, let width = UInt32(exactly: w.doubleValue),
              let height = UInt32(exactly: h.doubleValue), (1...16384).contains(width),
              (1...16384).contains(height), s.floatValue.isFinite, s.floatValue > 0, s.floatValue <= 64, width * height <= 33_554_432 else { return nil }
        let scale = s.floatValue
        if operation == "create", let layer = input[1] as? CAMetalLayer {
            return worker.sync {
                withExtendedLifetime(layer) {
                    loom_gpui_v2_create(UInt(bitPattern: ObjectIdentifier(layer)), width, height, scale)
                }
            }
        }
        if operation == "resize", let id = input[1] as? NSNumber {
            worker.enqueue { _ = loom_gpui_v2_resize(id.uint64Value, width, height, scale) }
            return true
        }
        if operation == "render", let data = input[4] as? Data, data.count >= 40 {
            let bytes = [UInt8](data)
            let count = Int(width * height) * 4
            var output = [UInt8](repeating: 0, count: count)
            if loom_gpui_v2_readback(width, height, scale, bytes, bytes.count, &output, count) { return Data(output) }
        }
        return nil
    }
}
#endif
