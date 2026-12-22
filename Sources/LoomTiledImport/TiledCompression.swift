import Foundation
import LoomWireBytes
#if canImport(zlib)
import zlib
#elseif canImport(LoomZlib)
import LoomZlib
#endif

enum TiledCompression {
    static func inflate(_ input: Data, expected: Int) -> [UInt8]? {
        #if canImport(zlib) || canImport(LoomZlib)
        guard !input.isEmpty, expected > 0 else { return nil }
        var consumed = uLong(input.count)
        var written = uLongf(expected)
        var bytes = [UInt8](repeating: 0, count: expected)
        let status = uncompress2(&bytes, &written, Array(input), &consumed)
        guard status == Z_OK, consumed == input.count, written == expected else { return nil }
        return bytes
        #else
        return nil
        #endif
    }

    static func gunzip(_ input: Data, expected: Int) -> [UInt8]? {
        #if canImport(zlib) || canImport(LoomZlib)
        guard expected > 0, expected <= Int(UInt32.max), input.count >= 20, input.count <= Int(UInt32.max),
              input.prefix(3).elementsEqual([0x1f, 0x8b, 8]) else { return nil }
        let flags = input[input.startIndex + 3]
        let trailer = input.endIndex - 8
        guard flags & 0xe0 == 0,
              LoomWireBytes.word(input, at: trailer + 4, as: UInt32.self) == expected else { return nil }
        var cursor = input.startIndex + 10
        if flags & 4 != 0 {
            guard trailer - cursor >= 2 else { return nil }
            let length = Int(LoomWireBytes.word(input, at: cursor, as: UInt16.self))
            cursor += 2
            guard length <= trailer - cursor else { return nil }
            cursor += length
        }
        for flag: UInt8 in [8, 16] where flags & flag != 0 {
            guard let end = input[cursor..<trailer].firstIndex(of: 0) else { return nil }
            cursor = end + 1
        }
        if flags & 2 != 0 {
            guard trailer - cursor >= 2 else { return nil }
            let header = Array(input[..<cursor])
            let check = UInt16(truncatingIfNeeded: crc32(0, header, UInt32(header.count)))
            guard LoomWireBytes.word(input, at: cursor, as: UInt16.self) == check else { return nil }
            cursor += 2
        }
        guard trailer - cursor >= 2 else { return nil }
        var stream: [UInt8] = [0x78, 0x01]
        stream.reserveCapacity(trailer - cursor + 6)
        stream.append(contentsOf: input[cursor..<trailer])
        stream.append(contentsOf: [0, 0, 0, 0])
        var output = [UInt8](repeating: 0, count: expected + 1)
        var consumed = uLong(stream.count)
        var written = uLongf(output.count)
        let status = uncompress2(&output, &written, stream, &consumed)
        guard status == Z_DATA_ERROR || status == Z_OK, consumed == stream.count, written == expected,
              crc32(0, output, UInt32(expected)) == LoomWireBytes.word(input, at: trailer, as: UInt32.self) else { return nil }
        let checksum = adler32(1, output, UInt32(expected))
        stream.removeLast(4)
        for shift in [24, 16, 8, 0] { stream.append(UInt8(truncatingIfNeeded: checksum >> shift)) }
        consumed = uLong(stream.count)
        written = uLongf(output.count)
        guard uncompress2(&output, &written, stream, &consumed) == Z_OK,
              consumed == stream.count, written == expected else { return nil }
        output.removeLast()
        return output
        #else
        return nil
        #endif
    }
}
