#if (DEBUG || LOOM_BENCH) && os(macOS)
import CoreGraphics
import Foundation

final class GPUIPictureNames: NSObject {
    struct Name: Hashable {
        let first: UInt64
        let second: UInt64
        let width: Int
        let height: Int
        let space: ObjectIdentifier?
    }

    static let largest = 1 << 20
    private static let seeds = (UInt64.random(in: .min ... .max), UInt64.random(in: .min ... .max))
    private static let names = NSMapTable<CGImage, GPUIPictureNames>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private static let lock = NSLock()
    private let name: Name

    private init(_ name: Name) { self.name = name }

    static func name(_ image: CGImage, _ pixels: [UInt8], bytesPerRow: Int) {
        guard bytesPerRow * image.height <= largest else { return }
        var (first, second) = seeds
        for row in 0 ..< image.height {
            var at = row * bytesPerRow
            let end = at + image.width * 4
            while at < end {
                let low = UInt64(pixels[at]) | UInt64(pixels[at + 1]) << 8 | UInt64(pixels[at + 2]) << 16 | UInt64(pixels[at + 3]) << 24
                first = ((first << 5 | first >> 59) ^ low) &* 0x517C_C1B7_2722_0A95
                second = ((second << 23 | second >> 41) ^ low) &* 0x9E37_79B9_7F4A_7C15
                at += 4
            }
        }
        let name = Name(first: first, second: second, width: image.width, height: image.height, space: image.colorSpace.map(ObjectIdentifier.init))
        lock.lock()
        names.setObject(GPUIPictureNames(name), forKey: image)
        lock.unlock()
    }

    static func of(_ image: CGImage) -> Name? {
        lock.lock()
        defer { lock.unlock() }
        return names.count == 0 ? nil : names.object(forKey: image)?.name
    }
}
#endif
