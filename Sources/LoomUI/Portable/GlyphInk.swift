import Foundation

final class LoomGlyphInk {
    typealias Bounds = (minX: CGFloat, minY: CGFloat, maxX: CGFloat, maxY: CGFloat)

    private struct Slot {
        var glyph: UInt32 = .max
        var minX: Float = 0
        var minY: Float = 0
        var maxX: Float = 0
        var maxY: Float = 0
    }

    static let shared = LoomGlyphInk()
    private static let slots = 256
    private static let fontLimit = 64
    private final class Table {
        let font: AnyObject
        var slots = [Slot](repeating: Slot(), count: LoomGlyphInk.slots)

        init(_ font: AnyObject) { self.font = font }
    }

    private let lock = NSLock()
    private var tables: [ObjectIdentifier: Table] = [:]
    private var glyphs: [UInt16] = []
    private var positions: [CGPoint] = []

    func purge() {
        lock.lock()
        tables.removeAll()
        glyphs = []
        positions = []
        lock.unlock()
    }

    private func table(_ font: AnyObject) -> Table {
        let id = ObjectIdentifier(font)
        if let t = tables[id] { return t }
        if tables.count >= LoomGlyphInk.fontLimit { tables.removeAll() }
        let t = Table(font)
        tables[id] = t
        return t
    }

    func include(font: AnyObject, count: Int, into b: inout Bounds,
                 read: (inout [UInt16], inout [CGPoint]) -> Void, boundsOf: (UInt16) -> CGRect) {
        guard count > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        if count > glyphs.count {
            glyphs = [UInt16](repeating: 0, count: count)
            positions = [CGPoint](repeating: .zero, count: count)
        }
        read(&glyphs, &positions)
        let t = table(font)
        for k in 0..<count {
            let g = glyphs[k]
            let i = Int(g) & (LoomGlyphInk.slots - 1)
            if t.slots[i].glyph != UInt32(g) {
                let rect = boundsOf(g)
                t.slots[i] = rect.isEmpty
                    ? Slot(glyph: UInt32(g), minX: 1, minY: 1, maxX: 0, maxY: 0)
                    : Slot(glyph: UInt32(g), minX: Float(rect.minX), minY: Float(rect.minY), maxX: Float(rect.maxX), maxY: Float(rect.maxY))
            }
            let s = t.slots[i]
            guard s.maxX >= s.minX else { continue }
            let x = positions[k].x, y = positions[k].y
            b.minX = min(b.minX, x + CGFloat(s.minX))
            b.maxX = max(b.maxX, x + CGFloat(s.maxX))
            b.minY = min(b.minY, y + CGFloat(s.minY))
            b.maxY = max(b.maxY, y + CGFloat(s.maxY))
        }
    }
}
