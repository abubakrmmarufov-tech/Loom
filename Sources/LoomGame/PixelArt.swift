import Foundation

public struct LoomPixelArtError: Error, Equatable, CustomStringConvertible {
    public var message: String
    public var description: String { message }
    public init(_ message: String) { self.message = message }
}

public struct LoomPixelArt: Equatable {
    public static let maxSide = 512
    public static let maxColors = 60

    public var width: Int
    public var height: Int
    public var palette: [UInt32]
    public var indices: [UInt8]

    public init(width: Int, height: Int, palette: [UInt32], indices: [UInt8]) {
        self.width = width
        self.height = height
        self.palette = palette
        self.indices = indices
    }

    public static func parse(_ data: String, width: Int, height: Int, palette: [(key: Character, rgba: UInt32)]) throws -> LoomPixelArt {
        guard width >= 1, height >= 1, width <= maxSide, height <= maxSide else { throw LoomPixelArtError("pixels size: is [width, height], each 1…\(maxSide)") }
        guard !palette.isEmpty, palette.count <= maxColors else { throw LoomPixelArtError("pixels palette: has 1…\(maxColors) colours") }
        var index: [Character: UInt8] = [:]
        for (i, p) in palette.enumerated() {
            guard p.key != ".", !p.key.isWhitespace, index[p.key] == nil else { throw LoomPixelArtError("pixels palette keys are distinct single characters other than \".\" and space") }
            index[p.key] = UInt8(i + 1)
        }
        let count = width * height
        let colors = [0] + palette.map(\.rgba)
        if let cells = asciiCells(data, index: index, count: count) {
            return LoomPixelArt(width: width, height: height, palette: colors, indices: cells)
        }
        var cells: [UInt8] = []
        cells.reserveCapacity(count)
        for ch in data where !ch.isWhitespace {
            guard cells.count < count else { throw LoomPixelArtError("pixels data has more than \(width * height) pixels") }
            if ch == "." { cells.append(0); continue }
            guard let i = index[ch] else { throw LoomPixelArtError("pixels data uses \"\(ch)\", which is not in the palette") }
            cells.append(i)
        }
        guard cells.count == count else { throw LoomPixelArtError("pixels data has \(cells.count) pixels, size [\(width), \(height)] needs \(width * height)") }
        return LoomPixelArt(width: width, height: height, palette: colors, indices: cells)
    }

    private static func asciiCells(_ data: String, index: [Character: UInt8], count: Int) -> [UInt8]? {
        var table = [UInt8](repeating: .max, count: 128)
        table[Int(UInt8(ascii: "."))] = 0
        for (key, color) in index {
            guard let byte = key.asciiValue else { return nil }
            table[Int(byte)] = color
        }
        var cells: [UInt8] = []
        cells.reserveCapacity(count)
        for byte in data.utf8 {
            if byte == 32 || (9...13).contains(byte) { continue }
            guard byte < 128, cells.count < count else { return nil }
            let color = table[Int(byte)]
            guard color != .max else { return nil }
            cells.append(color)
        }
        return cells.count == count ? cells : nil
    }

    public static func color(_ text: String) -> UInt32? {
        var s = Substring(text)
        if s.hasPrefix("#") { s = s.dropFirst() }
        if s.count == 3 || s.count == 4 { s = Substring(s.map { "\($0)\($0)" }.joined()) }
        guard s.count == 6 || s.count == 8, s.allSatisfy(\.isHexDigit), let n = UInt32(s, radix: 16) else { return nil }
        return s.count == 6 ? n << 8 | 0xFF : n
    }

    public func encoded() -> String {
        var out = String.UnicodeScalarView()
        var i = 0
        while i < indices.count {
            var j = i + 1
            while j < indices.count && indices[j] == indices[i] { j += 1 }
            if j - i > 1 { out.append(contentsOf: String(j - i).unicodeScalars) }
            out.append(UnicodeScalar(UInt8(65 + Int(indices[i]))))
            i = j
        }
        return String(out)
    }

    public static func decode(_ s: String, width: Int, height: Int, colors: Int) -> [UInt8]? {
        guard width >= 1, height >= 1, width <= maxSide, height <= maxSide, colors >= 1, colors <= maxColors + 1 else { return nil }
        let total = width * height
        guard s.utf8.count <= total * 2 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(total)
        var run = 0
        for u in s.utf8 {
            if u >= 48 && u <= 57 {
                run = run * 10 + Int(u - 48)
                guard run <= total else { return nil }
                continue
            }
            let v = Int(u) - 65
            guard v >= 0, v < colors else { return nil }
            let n = max(run, 1)
            guard out.count + n <= total else { return nil }
            if n == 1 {
                out.append(UInt8(v))
            } else {
                out.append(contentsOf: repeatElement(UInt8(v), count: n))
            }
            run = 0
        }
        guard run == 0, out.count == total else { return nil }
        return out
    }

    public func premultipliedRGBA() -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 4)
        let colors = palette.prefix(256).map { p -> SIMD4<UInt8> in
            let a = p & 0xFF
            let r = UInt8((p >> 24 & 0xFF) * a / 255)
            let g = UInt8((p >> 16 & 0xFF) * a / 255)
            let b = UInt8((p >> 8 & 0xFF) * a / 255)
            return SIMD4(r, g, b, UInt8(a))
        }
        for (i, c) in indices.enumerated() where c != 0 && Int(c) < colors.count {
            let rgba = colors[Int(c)]
            let offset = i * 4
            out[offset] = rgba.x
            out[offset + 1] = rgba.y
            out[offset + 2] = rgba.z
            out[offset + 3] = rgba.w
        }
        return out
    }
}
