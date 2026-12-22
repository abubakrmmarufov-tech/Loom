import Foundation

public enum LoomBase64 {
    public static func decode(_ source: String) -> Data? {
        let count = source.utf8.count
        guard count % 4 == 0 else { return nil }
        if count > 0 {
            let units = source.utf8
            let last = units.index(before: units.endIndex)
            let secondLast = units.index(before: last)
            if units[secondLast] == 61 {
                let thirdLast = units.index(before: secondLast)
                guard let digit = baseDigit(units[thirdLast]), digit & 0x0f == 0 else { return nil }
            } else if units[last] == 61 {
                guard let digit = baseDigit(units[secondLast]), digit & 0x03 == 0 else { return nil }
            }
        }
        var output = Data(capacity: (count / 4) * 3)
        let chunkSize = 3072
        var chunk: [UInt8] = []
        chunk.reserveCapacity(min(chunkSize, (count / 4) * 3))
        var bits: UInt32 = 0
        var position = 0
        var padding = 0
        for byte in source.utf8 {
            let digit: UInt32
            if byte == 61 {
                guard position >= count - 2 else { return nil }
                padding += 1
                digit = 0
            } else {
                guard let value = baseDigit(byte) else { return nil }
                digit = value
            }
            guard padding == 0 || byte == 61 else { return nil }
            bits = (bits << 6) | digit
            position += 1
            if position % 4 == 0 {
                chunk.append(UInt8(truncatingIfNeeded: bits >> 16))
                if padding < 2 { chunk.append(UInt8(truncatingIfNeeded: bits >> 8)) }
                if padding == 0 { chunk.append(UInt8(truncatingIfNeeded: bits)) }
                if chunk.count == chunkSize {
                    output.append(contentsOf: chunk)
                    chunk.removeAll(keepingCapacity: true)
                }
                bits = 0
            }
        }
        output.append(contentsOf: chunk)
        return output
    }

    private static func baseDigit(_ byte: UInt8) -> UInt32? {
        switch byte {
        case 65...90: return UInt32(byte - 65)
        case 97...122: return UInt32(byte - 97) + 26
        case 48...57: return UInt32(byte - 48) + 52
        case 43: return 62
        case 47: return 63
        default: return nil
        }
    }
}
