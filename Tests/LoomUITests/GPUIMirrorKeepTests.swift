#if DEBUG && os(macOS)
import AppKit
import XCTest
@testable import LoomUI

final class GPUIMirrorKeepTests: XCTestCase {
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state ^ state >> 29
        }
    }

    private let size = CGSize(width: 200, height: 160)
    private var sequence = 0
    private var shown: [[UInt8]] = []
    private var kept = 0
    private var drawn = 0

    private func word(_ bytes: [UInt8], _ index: Int) -> Int { (0 ..< 4).reduce(0) { $0 | Int(bytes[index + $1]) << (8 * $1) } }

    private func records(_ data: Data) -> [[UInt8]] {
        let bytes = [UInt8](data)
        var result: [[UInt8]] = []
        var index = 0
        while index < bytes.count {
            let length = word(bytes, index + 4)
            result.append(Array(bytes[index ..< index + length]))
            index += length
        }
        return result
    }

    private func makeRoot() -> CALayer {
        let root = CALayer()
        root.isGeometryFlipped = true
        root.frame = CGRect(origin: .zero, size: size)
        root.backgroundColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        return root
    }

    private func check(_ mirror: GPUIMirror, _ root: CALayer, _ step: String, line: UInt = #line) {
        CATransaction.flush()
        let frame = mirror.frame(root: root, size: size, scale: 2, time: 1)
        let encoder = GPUIDisplayEncoder()
        encoder.begin(sequence: 1, time: 1)
        for item in mirror.items { encoder.draw(item) }
        encoder.end()
        let full = Array(records(encoder.take()).dropFirst().dropLast())
        guard !frame.isUnchanged else { return XCTAssertEqual(shown, full, step, line: line) }
        let sent = records(frame.data)
        var result: [[UInt8]] = []
        for record in sent.dropFirst().dropLast() where !(13 ... 20).contains(record[0]) && record[0] != 22 {
            guard record[0] == 32 else {
                result.append(record)
                drawn += 1
                continue
            }
            XCTAssertEqual(word(record, 8), sequence, step, line: line)
            let first = word(record, 16), end = first + word(record, 20)
            guard end <= shown.count else { return XCTFail("\(step) keeps records that were never sent", line: line) }
            result += shown[first ..< end]
            kept += end - first
        }
        XCTAssertEqual(result, full, step, line: line)
        sequence = word(sent[0], 16)
        shown = result
    }

    func testKeptRecordsRebuildEveryFrame() {
        for seed in 1 ... 12 {
            var generator = Seeded(state: UInt64(seed) &* 104_729)
            func number(_ range: ClosedRange<CGFloat>) -> CGFloat { CGFloat.random(in: range, using: &generator).rounded() }
            func pick(_ count: Int) -> Int { Int.random(in: 0 ..< count, using: &generator) }
            func frame() -> CGRect { CGRect(x: number(-20 ... 160), y: number(-20 ... 120), width: number(4 ... 90), height: number(4 ... 70)) }
            func tint() -> CGColor { CGColor(srgbRed: number(0 ... 4) / 4, green: number(0 ... 4) / 4, blue: 1, alpha: 1) }
            let root = makeRoot()
            let mirror = GPUIMirror()
            var layers: [CALayer] = []
            func grow() {
                let layer = pick(4) == 0 ? CAShapeLayer() : CALayer()
                layer.delegate = LoomActionlessDelegate.shared
                layer.frame = frame()
                layer.backgroundColor = tint()
                (layer as? CAShapeLayer)?.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 20, height: 20), transform: nil)
                let parent = layers.isEmpty || pick(3) > 0 ? root : layers[pick(layers.count)]
                parent.insertSublayer(layer, at: UInt32(pick((parent.sublayers?.count ?? 0) + 1)))
                layers.append(layer)
            }
            for _ in 0 ..< 12 { grow() }
            check(mirror, root, "seed \(seed) start")
            for step in 0 ..< 40 {
                let layer = layers[pick(layers.count)]
                switch pick(8) {
                case 0: grow()
                case 1: layer.removeFromSuperlayer()
                case 2: layer.opacity = Float(pick(4)) / 4
                case 3: layer.backgroundColor = tint()
                case 4: layer.masksToBounds.toggle()
                case 5: layer.frame = frame()
                case 6: mirror.encodeAgain()
                default: break
                }
                check(mirror, root, "seed \(seed) step \(step)")
            }
            sequence = 0
            shown = []
        }
        XCTAssertGreaterThan(kept, drawn)
    }

    func testAStillTreeSendsNothing() {
        let root = makeRoot()
        let layer = CALayer()
        layer.delegate = LoomActionlessDelegate.shared
        layer.frame = CGRect(x: 10, y: 10, width: 40, height: 40)
        layer.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        root.addSublayer(layer)
        let mirror = GPUIMirror()
        func frame() -> GPUIMirrorFrame { mirror.frame(root: root, size: size, scale: 2, time: 1) }
        XCTAssertFalse(frame().isUnchanged)
        XCTAssertTrue(frame().isUnchanged)
        XCTAssertTrue(frame().isUnchanged)
        layer.frame.origin.x += 1
        let moved = frame()
        XCTAssertFalse(moved.isUnchanged)
        XCTAssertEqual(records(moved.data).filter { $0[0] == 3 }.count, 1)
        XCTAssertTrue(frame().isUnchanged)
        mirror.reset()
        XCTAssertFalse(frame().isUnchanged)
        layer.removeFromSuperlayer()
        XCTAssertFalse(frame().isUnchanged)
        XCTAssertTrue(frame().isUnchanged)
    }
}
#endif
