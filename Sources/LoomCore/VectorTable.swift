import Foundation

public final class LoomVectorTable {
    public struct FormatError: Error, CustomStringConvertible {
        public let description: String
    }

    public enum Scaling: UInt8 {
        case vector = 0
        case raster = 1
    }

    public struct Entry {
        public var name: String
        public var vector: LoomVector
        public var scaling: Scaling

        public init(name: String, vector: LoomVector, scaling: Scaling = .vector) {
            self.name = name
            self.vector = vector
            self.scaling = scaling
        }
    }

    public static let magic: [UInt8] = Array("LVT2".utf8)
    public static let maxEntries = 16_384
    public static let maxBytes = 64 << 20
    public static let maxNameBytes = 128
    public static let maxIconSetEntries = 512
    public static let maxIconSetBytes = 2 << 20

    private let bytes: [UInt8]
    private let ranges: [String: Range<Int>]
    private let scalings: [String: Scaling]
    private let limits: VectorLimits
    private let lock = NSLock()
    private var decoded: [String: LoomVector] = [:]
    private var rejected: Set<String> = []

    public var names: [String] { ranges.keys.sorted() }
    public var count: Int { ranges.count }

    public static let scalingAttribute = "data-loom-scaling"

    public static func scaling(ofSVG text: String) -> Scaling? {
        let bytes = Array(text.utf8)
        guard let range = rootSVGTag(in: bytes) else { return .vector }
        switch scalingAttribute(in: bytes, within: range) {
        case .missing: return .vector
        case .invalid: return nil
        case let .value(scaling): return scaling
        }
    }

    private enum ScalingAttribute {
        case missing
        case invalid
        case value(Scaling)
    }

    private static func scalingAttribute(in bytes: [UInt8], within range: Range<Int>) -> ScalingAttribute {
        let wanted = Array(scalingAttribute.utf8)
        var cursor = range.lowerBound
        while cursor < range.upperBound {
            while cursor < range.upperBound, xmlWhitespace(bytes[cursor]) { cursor += 1 }
            guard cursor < range.upperBound else { break }
            if bytes[cursor] == 47 {
                cursor += 1
                continue
            }
            let nameStart = cursor
            while cursor < range.upperBound, !xmlWhitespace(bytes[cursor]), bytes[cursor] != 61, bytes[cursor] != 47 { cursor += 1 }
            let nameEnd = cursor
            while cursor < range.upperBound, xmlWhitespace(bytes[cursor]) { cursor += 1 }
            guard cursor < range.upperBound, bytes[cursor] == 61 else { continue }
            cursor += 1
            while cursor < range.upperBound, xmlWhitespace(bytes[cursor]) { cursor += 1 }
            guard cursor < range.upperBound, bytes[cursor] == 34 || bytes[cursor] == 39 else { continue }
            let quote = bytes[cursor]
            cursor += 1
            let valueStart = cursor
            while cursor < range.upperBound, bytes[cursor] != quote { cursor += 1 }
            guard cursor < range.upperBound else { return bytes[nameStart..<nameEnd].elementsEqual(wanted) ? .invalid : .missing }
            let valueEnd = cursor
            cursor += 1
            if bytes[nameStart..<nameEnd].elementsEqual(wanted) {
                if bytes[valueStart..<valueEnd].elementsEqual(Array("vector".utf8)) { return .value(.vector) }
                if bytes[valueStart..<valueEnd].elementsEqual(Array("raster".utf8)) { return .value(.raster) }
                return .invalid
            }
        }
        return .missing
    }

    private static func rootSVGTag(in bytes: [UInt8]) -> Range<Int>? {
        var cursor = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
        while cursor < bytes.count {
            if xmlWhitespace(bytes[cursor]) {
                cursor += 1
                continue
            }
            guard bytes[cursor] == 60 else { return nil }
            if matches(bytes, "?", at: cursor + 1) {
                guard let end = bytesEnd(bytes, after: cursor + 2, terminator: [63, 62]) else { return nil }
                cursor = end
                continue
            }
            if matches(bytes, "!--", at: cursor + 1) {
                guard let end = bytesEnd(bytes, after: cursor + 4, terminator: [45, 45, 62]) else { return nil }
                cursor = end
                continue
            }
            if matches(bytes, "!DOCTYPE", at: cursor + 1) {
                guard let end = doctypeEnd(in: bytes, after: cursor + 9) else { return nil }
                cursor = end
                continue
            }
            guard matches(bytes, "svg", at: cursor + 1) else { return nil }
            let content = cursor + 4
            guard content < bytes.count, xmlWhitespace(bytes[content]) || bytes[content] == 47 || bytes[content] == 62 else { return nil }
            return openingTagContents(in: bytes, after: content)
        }
        return nil
    }

    private static func openingTagContents(in bytes: [UInt8], after start: Int) -> Range<Int>? {
        var quote: UInt8?
        var quotedClose: Int?
        var cursor = start
        while cursor < bytes.count {
            let byte = bytes[cursor]
            if let active = quote {
                if byte == active {
                    quote = nil
                } else if byte == 62, quotedClose == nil {
                    quotedClose = cursor
                }
            } else if byte == 34 || byte == 39 {
                quote = byte
            } else if byte == 62 {
                return start..<cursor
            }
            cursor += 1
        }
        return quotedClose.map { start..<$0 }
    }

    private static func doctypeEnd(in bytes: [UInt8], after start: Int) -> Int? {
        var quote: UInt8?
        var subset = 0
        var cursor = start
        while cursor < bytes.count {
            let byte = bytes[cursor]
            if let active = quote {
                if byte == active { quote = nil }
            } else if byte == 34 || byte == 39 {
                quote = byte
            } else if byte == 91 {
                subset += 1
            } else if byte == 93 {
                subset = max(0, subset - 1)
            } else if byte == 62, subset == 0 {
                return cursor + 1
            }
            cursor += 1
        }
        return nil
    }

    private static func bytesEnd(_ bytes: [UInt8], after start: Int, terminator: [UInt8]) -> Int? {
        var cursor = start
        while cursor + terminator.count <= bytes.count {
            if bytes[cursor..<cursor + terminator.count].elementsEqual(terminator) { return cursor + terminator.count }
            cursor += 1
        }
        return nil
    }

    private static func matches(_ bytes: [UInt8], _ text: String, at index: Int) -> Bool {
        let pattern = Array(text.utf8)
        guard index >= 0, index + pattern.count <= bytes.count else { return false }
        return bytes[index..<index + pattern.count].elementsEqual(pattern)
    }

    private static func xmlWhitespace(_ byte: UInt8) -> Bool {
        byte == 32 || byte == 9 || byte == 10 || byte == 13
    }

    public static func isValidName(_ name: String) -> Bool {
        let utf8 = Array(name.utf8)
        guard !utf8.isEmpty, utf8.count <= maxNameBytes else { return false }
        return utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a) || b == 0x5f || b == 0x2d || b == 0x2e
        }
    }

    public static func encode(_ entries: [(name: String, vector: LoomVector)]) throws -> [UInt8] {
        try encode(entries.map { Entry(name: $0.name, vector: $0.vector) })
    }

    public static func encode(_ entries: [Entry]) throws -> [UInt8] {
        guard entries.count <= maxEntries else { throw FormatError(description: "more than \(maxEntries) vectors") }
        var out = magic
        appendU32(&out, UInt32(entries.count))
        var seen = Set<String>()
        for entry in entries.sorted(by: { $0.name < $1.name }) {
            guard isValidName(entry.name) else { throw FormatError(description: "bad vector name \(entry.name)") }
            guard seen.insert(entry.name).inserted else { throw FormatError(description: "duplicate vector name \(entry.name)") }
            let name = Array(entry.name.utf8)
            let body = entry.vector.encoded()
            out.append(UInt8(name.count))
            out += name
            out.append(entry.scaling.rawValue)
            appendU32(&out, UInt32(body.count))
            out += body
            guard out.count <= maxBytes else { throw FormatError(description: "table is larger than \(maxBytes) bytes") }
        }
        return out
    }

    public init(bytes: [UInt8], limits: VectorLimits = .app) throws {
        guard bytes.count <= LoomVectorTable.maxBytes else { throw FormatError(description: "table is larger than \(LoomVectorTable.maxBytes) bytes") }
        guard bytes.count >= 8, Array(bytes[0..<4]) == LoomVectorTable.magic else { throw FormatError(description: "not a vector table") }
        let count = Int(LoomVectorTable.readU32(bytes, 4))
        guard count <= LoomVectorTable.maxEntries else { throw FormatError(description: "too many vectors") }
        var pos = 8
        var ranges: [String: Range<Int>] = [:]
        var scalings: [String: Scaling] = [:]
        ranges.reserveCapacity(count)
        for _ in 0..<count {
            guard pos < bytes.count else { throw FormatError(description: "truncated name") }
            let nameLength = Int(bytes[pos])
            pos += 1
            guard nameLength > 0, pos + nameLength + 5 <= bytes.count else { throw FormatError(description: "truncated name") }
            guard let name = String(bytes: bytes[pos..<pos + nameLength], encoding: .utf8), LoomVectorTable.isValidName(name) else { throw FormatError(description: "bad vector name") }
            pos += nameLength
            guard let scaling = Scaling(rawValue: bytes[pos]) else { throw FormatError(description: "bad scaling for \(name)") }
            pos += 1
            let length = Int(LoomVectorTable.readU32(bytes, pos))
            pos += 4
            guard length > 0, length <= bytes.count - pos else { throw FormatError(description: "truncated vector \(name)") }
            guard ranges.updateValue(pos..<pos + length, forKey: name) == nil else { throw FormatError(description: "duplicate vector name \(name)") }
            scalings[name] = scaling
            pos += length
        }
        guard pos == bytes.count else { throw FormatError(description: "trailing bytes") }
        self.bytes = bytes
        self.ranges = ranges
        self.scalings = scalings
        self.limits = limits
    }

    public func contains(_ name: String) -> Bool { ranges[name] != nil }

    public func scaling(named name: String) -> Scaling? { scalings[name] }

    public func vector(named name: String) -> LoomVector? {
        guard let range = ranges[name] else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let hit = decoded[name] { return hit }
        if rejected.contains(name) { return nil }
        guard let vector = try? LoomVector.decode(Array(bytes[range]), limits: limits) else {
            rejected.insert(name)
            return nil
        }
        decoded[name] = vector
        return vector
    }

    private static func appendU32(_ out: inout [UInt8], _ value: UInt32) {
        out += [UInt8(value & 0xff), UInt8((value >> 8) & 0xff), UInt8((value >> 16) & 0xff), UInt8(value >> 24)]
    }

    private static func readU32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
    }
}
