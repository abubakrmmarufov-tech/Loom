import Foundation
#if canImport(Darwin)
import CoreFoundation
#endif
import LoomAssetWire

public enum LoomAssetJSONParser {
    public static func parse(_ data: Data, limits: LoomAssetValuePayload.Limits, requiresRecord: Bool,
                             uniqueKeys: Bool = false) throws -> LoomAssetValue {
        typealias Failure = LoomAssetValuePayload.Failure
        guard data.count <= limits.inputBytes, !data.contains(0), String(data: data, encoding: .utf8) != nil else {
            throw Failure.malformed
        }
        try checkStructure(data, maximumDepth: limits.depth + (requiresRecord ? 1 : 0), uniqueKeys: uniqueKeys)
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        guard !requiresRecord || object is [String: Any] else { throw Failure.malformed }
        var remaining = limits.nodes
        return try value(object, depth: limits.depth, remaining: &remaining)
    }

    private static func checkStructure(_ data: Data, maximumDepth: Int, uniqueKeys: Bool) throws {
        typealias Failure = LoomAssetValuePayload.Failure
        var objects: [Bool] = []
        var keys: [Set<String>] = []
        var key: [UInt8] = []
        var expectsKey = false
        var quoted = false
        var escaped = false
        var hasEscape = false
        var collecting = false
        for byte in data {
            if quoted {
                if collecting { key.append(byte) }
                if escaped {
                    escaped = false
                } else if byte == 92 {
                    escaped = true
                    hasEscape = true
                } else if byte == 34 {
                    quoted = false
                    if collecting {
                        collecting = false
                        let text: String?
                        if hasEscape {
                            text = (try? JSONSerialization.jsonObject(with: Data([34] + key), options: [.fragmentsAllowed])) as? String
                        } else {
                            text = String(decoding: key.dropLast(), as: UTF8.self)
                        }
                        guard let text, keys[keys.count - 1].insert(text).inserted else { throw Failure.malformed }
                    }
                }
                continue
            }
            switch byte {
            case 34:
                quoted = true
                hasEscape = false
                collecting = uniqueKeys && expectsKey && objects.last == true
                if collecting { key.removeAll(keepingCapacity: true) }
                expectsKey = false
            case 91, 123:
                guard objects.count < maximumDepth else { throw Failure.malformed }
                objects.append(byte == 123)
                if uniqueKeys { keys.append([]) }
                expectsKey = byte == 123
            case 93, 125:
                guard let last = objects.popLast(), last == (byte == 125) else { throw Failure.malformed }
                if uniqueKeys { keys.removeLast() }
                expectsKey = false
            case 44:
                expectsKey = objects.last == true
            default:
                break
            }
        }
        guard !quoted, objects.isEmpty else { throw Failure.malformed }
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        #if canImport(Darwin)
        return CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        return String(cString: number.objCType) == "c"
        #endif
    }

    private static func integer(_ number: NSNumber) -> Int? {
        #if canImport(Darwin)
        return Int(number.stringValue)
        #else
        let firstExponentForm = 1e16
        return Int(number.stringValue) ?? (abs(number.doubleValue) < firstExponentForm ? Int(exactly: number.doubleValue) : nil)
        #endif
    }

    private static func value(_ object: Any, depth: Int, remaining: inout Int) throws -> LoomAssetValue {
        typealias Failure = LoomAssetValuePayload.Failure
        guard depth >= 0, remaining > 0 else { throw Failure.malformed }
        remaining -= 1
        switch object {
        case is NSNull:
            return .null
        case let text as String:
            return .string(text)
        case let number as NSNumber:
            if isBoolean(number) { return .bool(number.boolValue) }
            if let integer = integer(number) { return .int(integer) }
            let value = number.doubleValue
            guard value.isFinite else { throw Failure.malformed }
            return .double(value)
        case let objects as [Any]:
            guard objects.count <= remaining else { throw Failure.malformed }
            return .list(try objects.map { try value($0, depth: depth - 1, remaining: &remaining) })
        case let objects as [String: Any]:
            guard objects.count <= remaining else { throw Failure.malformed }
            return .record(try objects.mapValues { try value($0, depth: depth - 1, remaining: &remaining) })
        default:
            throw Failure.malformed
        }
    }
}
