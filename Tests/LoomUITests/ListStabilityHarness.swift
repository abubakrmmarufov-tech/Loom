import AppKit
import Metal
import XCTest
@testable import LoomCompiler
@testable import LoomCore
import LoomCoreAnimation
@testable import LoomUI

final class ListTestRenderer {
    static func offscreen(_ layer: CALayer?) -> ListTestRenderer? {
        CATransaction.flush()
        guard var root = layer else { return nil }
        while let parent = root.superlayer { root = parent }
        guard root.presentation() == nil else { return nil }
        let display = ListTestRenderer(layer: root)
        display?.advance()
        return display
    }

    private static let device = MTLCreateSystemDefaultDevice()
    private static let queue = device?.makeCommandQueue()

    private let texture: MTLTexture
    private let renderer: CARenderer

    init?(layer: CALayer) {
        guard let device = Self.device, let queue = Self.queue else { return nil }
        let width = max(1, Int(ceil(layer.bounds.width)))
        let height = max(1, Int(ceil(layer.bounds.height)))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        self.texture = texture
        if #available(macOS 10.14, *) {
            renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue])
        } else {
            renderer = CARenderer(mtlTexture: texture, options: nil)
        }
        renderer.layer = layer
        renderer.bounds = layer.bounds
    }

    func advance() {
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.endFrame()
    }
}

struct FuzzRNG {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ r: Range<Int>) -> Int { r.isEmpty ? r.lowerBound : r.lowerBound + Int(next() % UInt64(r.count)) }
    mutating func int(_ r: ClosedRange<Int>) -> Int { int(r.lowerBound..<(r.upperBound + 1)) }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func chance(_ p: Double) -> Bool { unit() < p }
    mutating func pick<T>(_ a: [T]) -> T { a[int(0..<a.count)] }
}

struct FuzzItem: Equatable {
    var id: Int
    var h: Double
    var sticky = false
    var tint = 0
}

final class ListStabilityHarness {
    enum Mode: String { case top, chat }

    static let tolerance: CGFloat = 0.5 + 1e-6
    static let frameTime: CFTimeInterval = 1.0 / 120

    let mode: Mode
    let spacing: Int
    let seed: UInt64
    let view: LoomView
    let window: NSWindow
    private let testRenderer: ListTestRenderer?
    var items: [FuzzItem] = []
    var nextID = 1
    var t: CFTimeInterval = 1000
    var frames = 0
    var checks = 0
    var failures: [String] = []
    var trace: [String] = []
    var maxFailures = 6

    private var anchorID: Int?
    private var anchorY: CGFloat = 0
    private var candidates: [(id: Int, y: CGFloat)] = []
    private var pinnedBottom = false
    private var pinnedTop = false
    private var busyUntil: CFTimeInterval = 0

    static func source(mode: Mode, spacing: Int) -> String {
        let anchor = mode == .chat ? "(anchor: .bottom)" : ""
        return """
        state items = []
        ScrollView\(anchor) {
            List(spacing: \(spacing)) {
                for item in items key item.id {
                    if item.s {
                        Rect().fill("#808080").frame(height: item.h).fillWidth().id(item.k).sticky()
                    } else {
                        Rect().fill(item.c).frame(height: item.h).fillWidth().id(item.k)
                    }
                }
            }
        }
        """
    }

    var held = false
    var spacerShort = 0

    init(mode: Mode, spacing: Int, seed: UInt64, initial: [FuzzItem], size: NSSize = NSSize(width: 400, height: 600), open: (id: Int, y: CGFloat)? = nil, follows: Bool = false) throws {
        self.mode = mode
        self.spacing = spacing
        self.seed = seed
        let doc = try Document(data: LoomCompiler.compile(ListStabilityHarness.source(mode: mode, spacing: spacing)).encoded())
        view = LoomView(document: doc, frame: NSRect(origin: .zero, size: size))
        window = RetinaTestWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.adoptBacking(of: window)
        testRenderer = NSScreen.screens.isEmpty ? ListTestRenderer(layer: view.content) : nil
        view.content.speed = 0
        view.content.timeOffset = t
        view.hostedViewsFollowScroll = follows
        items = initial
        nextID = (initial.map(\.id).max() ?? 0) + 1
        view.structuralAnimation = 0.2
        if let o = open { view.setScrollPosition(LoomView.LoomScrollPosition(key: .int(o.id), offset: o.y)) }
        push()
        flushLayers()
        if let o = open {
            held = true
            anchorID = o.id
            anchorY = viewport.minY + o.y
            checkAnchor("open frame 0")
            if let s = snapshot()[o.id], reachable(o.id), abs(s.y - anchorY) > ListStabilityHarness.tolerance { fail("open frame 0: row \(o.id) presented at \(s.y), expected \(anchorY)") }
            if snapshot()[o.id] == nil, reachable(o.id) { fail("open frame 0: row \(o.id) not presented") }
            idle()
            checkAnchor("open idle")
            return
        }
        idle()
        if mode == .chat {
            view.scroll(scroll, toOffset: maxOffset, animated: false)
            flushLayers()
            idle()
        }
        resetExpectations()
    }

    deinit { window.close() }

    func flushLayers() {
        CATransaction.flush()
        testRenderer?.advance()
    }

    func value() -> Value {
        .list(items.map { .record(["id": .int($0.id), "k": .string("r\($0.id)"), "s": .bool($0.sticky), "c": .string($0.tint % 2 == 0 ? "#3366cc" : "#66cc33"), "h": .double($0.h)]) })
    }

    func push() {
        view.runtime.set("items", value())
        view.updateNow()
    }

    var scroll: Element { view.firstScroll()! }
    var list: Element? { view.runtime.lazyForEaches.first }
    var viewport: CGRect { view.absoluteFrame(scroll) }
    var maxOffset: CGFloat { max(0, scroll.contentSize.height - scroll.frame.height) }

    static var debugLog: [String] = []

    func fail(_ message: String) {
        guard failures.count < maxFailures else { return }
        if ProcessInfo.processInfo.environment["LIST_DEBUG"] != nil { print("DEBUG at failure:\n" + ListStabilityHarness.debugLog.suffix(400).joined(separator: "\n")) }
        failures.append("seed \(seed) mode \(mode.rawValue) spacing \(spacing) frame \(frames): \(message) | last ops: \(trace.suffix(6).joined(separator: "; "))")
    }

    struct Shot {
        var y: CGFloat
        var maxY: CGFloat
        var opacity: Float
        var z: CGFloat
    }

    func id(of row: Element) -> Int? {
        guard row.locals.count >= 2, case let .record(r) = row.locals[row.locals.count - 2] else { return nil }
        return r["id"]?.asInt
    }

    func topLayer(_ e: Element) -> CALayer? {
        if let l = e.renderObject as? CALayer, l.superlayer != nil { return l }
        for c in e.children { if let l = topLayer(c) { return l } }
        return nil
    }

    func topElement(_ e: Element) -> Element? {
        if e.renderObject is CALayer { return e }
        for c in e.children { if let x = topElement(c) { return x } }
        return nil
    }

    func screenFrame(_ l: CALayer) -> CGRect {
        var r = (l.presentation() ?? l).frame
        var p = l.superlayer
        while let x = p, x !== view.content {
            let px = x.presentation() ?? x
            r = r.offsetBy(dx: px.frame.minX - px.bounds.minX, dy: px.frame.minY - px.bounds.minY)
            p = x.superlayer
        }
        return r
    }

    func modelLayerFrame(_ l: CALayer) -> CGRect {
        var r = l.frame
        var p = l.superlayer
        while let x = p, x !== view.content {
            r = r.offsetBy(dx: x.frame.minX - x.bounds.minX, dy: x.frame.minY - x.bounds.minY)
            p = x.superlayer
        }
        return r
    }

    func checkLayers(_ what: String) {
        guard let fe = list else { return }
        let pinned = fe.pinnedRow?.row
        let vp = viewport.insetBy(dx: 0, dy: -100000)
        for row in fe.children where row !== pinned {
            guard let id = id(of: row), let e = topElement(row), let l = e.renderObject as? CALayer, l.superlayer != nil else { continue }
            let m = view.absoluteFrame(e)
            guard m.intersects(vp) else { continue }
            if let i = row.locals.last?.asInt, let r = rowModelRange(i), abs(r.lowerBound - m.minY) > 0.01 {
                fail("\(what): row \(id) (index \(i)) element at \(m.minY) but its offset says \(r.lowerBound)")
                return
            }
            let f = modelLayerFrame(l)
            if abs(f.minY - m.minY) > 0.51 || abs(f.height - m.height) > 0.51 {
                fail("\(what): row \(id) layer model at \(f.minY)/\(f.height) but element at \(m.minY)/\(m.height) (layer \(ObjectIdentifier(l).hashValue % 100000), owner ok \((l as? LoomLayer)?.owner === e), index \(row.locals.last?.asInt ?? -1), touched \(e.touched)/\(row.touched), rendered \(e.rendered), renderedRange \(fe.renderedRange), createdRange \(fe.createdRange), content \(scrollLayer?.content.position.y ?? 0) offset \(scroll.scrollOffset.y) layer.y \(l.frame.minY) e.frame \(e.frame.minY) super \(l.superlayer === scrollLayer?.content), sticky \(fe.stickyRows?.contains(row.locals.last?.asInt ?? -1) ?? false), pinned \(fe.pinnedRow.map { $0.row.locals.last?.asInt ?? -1 } ?? -1), z \(l.zPosition))")
                return
            }
        }
    }

    func snapshot() -> [Int: Shot] {
        var out: [Int: Shot] = [:]
        guard let fe = list else { return out }
        let vp = viewport
        for row in fe.children {
            guard let id = id(of: row), let l = topLayer(row) else { continue }
            let f = screenFrame(l)
            guard f.maxY > vp.minY + 0.5, f.minY < vp.maxY - 0.5 else { continue }
            guard f.height >= 0.5 else { continue }
            let o = (l.presentation() ?? l).opacity
            out[id] = Shot(y: f.minY, maxY: f.maxY, opacity: o, z: l.zPosition)
        }
        return out
    }

    func modelFrame(_ id: Int) -> CGRect? {
        guard let fe = list else { return nil }
        for row in fe.children where self.id(of: row) == id {
            guard let e = topElement(row) else { return nil }
            return view.absoluteFrame(e)
        }
        return nil
    }

    func layerEnd(_ l: CALayer) -> CFTimeInterval {
        var end: CFTimeInterval = 0
        for key in l.animationKeys() ?? [] {
            guard let a = l.animation(forKey: key) else { continue }
            let speed = a.speed == 0 ? 1 : Double(a.speed)
            end = max(end, a.beginTime + a.duration / speed * Double(max(1, a.repeatCount)) * (a.autoreverses ? 2 : 1))
        }
        for s in l.sublayers ?? [] { end = max(end, layerEnd(s)) }
        return end
    }

    func prune(_ l: CALayer) {
        for key in l.animationKeys() ?? [] {
            guard let a = l.animation(forKey: key), a.isRemovedOnCompletion, a.repeatCount == 0, a.beginTime > 0 else { continue }
            let speed = a.speed == 0 ? 1 : Double(a.speed)
            if a.beginTime + a.duration / speed * (a.autoreverses ? 2 : 1) < t { l.removeAnimation(forKey: key) }
        }
        for s in l.sublayers ?? [] { prune(s) }
    }

    func refreshBusy() { busyUntil = max(busyUntil, layerEnd(view.content)) }

    var atRest: Bool { t > busyUntil + 1e-6 }

    func idle() {
        for _ in 0..<4 { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0)) }
    }

    func modelCandidates() -> [(id: Int, y: CGFloat)] {
        guard let fe = list else { return [] }
        var vp = viewport
        if let l = scrollLayer, l.hasResiduals { vp = vp.offsetBy(dx: 0, dy: l.residualOffsetY()) }
        let pinned = fe.pinnedRow?.row
        var out: [(id: Int, y: CGFloat)] = []
        for row in fe.children where row !== pinned {
            guard let id = id(of: row), let e = topElement(row) else { continue }
            let m = view.absoluteFrame(e)
            if m.height > 0.5 && m.maxY > vp.minY + 0.5 && m.minY < vp.maxY { out.append((id, m.minY)) }
        }
        return out.sorted { $0.y < $1.y }
    }

    var navigating: Bool { scrollLayer?.activeNavigation != nil }

    func resetExpectations() {
        if held { return }
        if navigating {
            pinnedBottom = false
            pinnedTop = false
            candidates = []
            anchorID = nil
            return
        }
        let off = scroll.scrollOffset.y
        pinnedBottom = mode == .chat && off >= maxOffset - 0.5
        pinnedTop = mode == .top && off <= 0.5
        candidates = pinnedBottom || pinnedTop ? [] : modelCandidates()
        anchorID = candidates.first?.id
        anchorY = candidates.first?.y ?? 0
    }

    func reanchor(moved: Set<Int>) {
        guard !pinnedBottom, !pinnedTop, !held, !candidates.isEmpty else { return }
        var index: [Int: Int] = [:]
        for (i, it) in items.enumerated() { index[it.id] = i }
        let ranksRaw = candidates.map { index[$0.id] }
        let order = ranksRaw.indices.filter { ranksRaw[$0] != nil }.sorted { ranksRaw[$0]! < ranksRaw[$1]! }
        var ranks = [Int?](repeating: nil, count: ranksRaw.count)
        for (r, k) in order.enumerated() { ranks[k] = r }
        if let k = LoomListAnchor.stable(ranks) {
            anchorID = candidates[k].id
            anchorY = candidates[k].y
        } else {
            anchorID = nil
        }
    }

    func anchorLayer(_ id: Int) -> CALayer? {
        guard let fe = list else { return nil }
        for row in fe.children where self.id(of: row) == id { return topLayer(row) }
        return nil
    }

    func newMotion(_ l: CALayer, old: Set<String>) -> CGFloat {
        var position: CGFloat = 0
        var height: CGFloat = 0
        for key in l.animationKeys() ?? [] where !old.contains(key) && !key.hasPrefix("loom.residual.i") {
            guard let a = l.animation(forKey: key) as? CABasicAnimation else { continue }
            if a.keyPath == "position", let p = (a.fromValue as? NSValue)?.pointValue {
                position += a.isAdditive ? p.y : p.y - l.position.y
            } else if a.keyPath == "bounds.size.height", a.isAdditive, let h = a.fromValue as? NSNumber {
                height += CGFloat(h.doubleValue)
            } else if a.keyPath == "bounds", let r = (a.fromValue as? NSValue)?.rectValue {
                height += r.height - l.bounds.height
            }
        }
        return position - height * l.anchorPoint.y
    }

    func reachable(_ id: Int) -> Bool {
        guard let m = modelFrame(id) else { return false }
        let target = scroll.scrollOffset.y + (m.minY - anchorY)
        return target >= -0.01 && target <= maxOffset + 0.01
    }

    func checkInstant(_ before: [Int: Shot], _ after: [Int: Shot], animated: Bool, scrolled: CGFloat?, what: String, navigation: Bool = false) {
        checks += 1
        if let dy = scrolled {
            for (id, b) in before {
                guard let a = after[id], b.z == 0, a.z == 0, b.opacity > 0.99 else { continue }
                if abs((a.y - b.y) + dy) > ListStabilityHarness.tolerance {
                    if ProcessInfo.processInfo.environment["LIST_DEBUG"] != nil, let l = anchorLayer(id) { print("DEBUG pan row", id, b.y, "->", a.y, "layer", l.frame, "anims", l.animationKeys() ?? [], "offset", scroll.scrollOffset.y, "presented", presentedOffset, "max", maxOffset, "content anims", scrollLayer?.content.animationKeys() ?? []) }
                    fail("\(what): row \(id) moved \(a.y - b.y) under a finger delta of \(-dy)")
                    return
                }
            }
            return
        }
        if animated {
            for (id, b) in before {
                guard let a = after[id], b.opacity > 0.01, a.opacity > 0.01, a.z == b.z, !(navigation && (a.z != 0 || b.z != 0)) else { continue }
                if abs(a.y - b.y) > ListStabilityHarness.tolerance {
                    let index = items.firstIndex { $0.id == id } ?? -1
                    if ProcessInfo.processInfo.environment["LIST_DEBUG"] != nil, let l = anchorLayer(id) {
                        print("DEBUG jump row", id, "layer", l.frame, l.superlayer.map { String(describing: type(of: $0)) } ?? "nil", "anims", (l.animationKeys() ?? []).map { k in "\(k) \((l.animation(forKey: k) as? CABasicAnimation)?.keyPath ?? "") from \((l.animation(forKey: k) as? CABasicAnimation)?.fromValue ?? "") begin \(l.animation(forKey: k)!.beginTime)" }, "t", t, "model", modelFrame(id) ?? .zero, "element", list?.children.first { self.id(of: $0) == id }.map { topElement($0)!.frame } ?? .zero)
                    }
                    fail("\(what): row \(id) (index \(index)) jumped \(a.y - b.y) at the update instant (\(b.y) -> \(a.y), anchor \(anchorID ?? -1) at \(anchorY), pinned \(pinnedTop)/\(pinnedBottom), offset \(scroll.scrollOffset.y), presented \(presentedOffset))")
                    return
                }
            }
        }
    }

    func checkAnchor(_ what: String) {
        checks += 1
        if let id = anchorID {
            guard let m = modelFrame(id) else { return }
            if held, !reachable(id) { anchorY = m.minY }
            if abs(m.minY - anchorY) > ListStabilityHarness.tolerance, reachable(id) {
                fail("\(what): anchor row \(id) model moved \(m.minY - anchorY)")
                anchorID = nil
                return
            }
            guard abs(m.minY - anchorY) <= ListStabilityHarness.tolerance, let s = snapshot()[id], s.z == 0, let l = anchorLayer(id), (l.animationKeys() ?? []).isEmpty, !(scrollLayer?.hasResiduals ?? false) else { return }
            if abs(s.y - anchorY) > ListStabilityHarness.tolerance {
                fail("\(what): anchor row \(id) drifted \(s.y - anchorY) on screen")
                anchorID = nil
            }
        } else if pinnedBottom, atRest, maxOffset > 0, scroll.scrollOffset.y <= maxOffset + 0.5 {
            if abs(scroll.scrollOffset.y - maxOffset) > 0.5 {
                fail("\(what): pinned to the bottom, but offset \(scroll.scrollOffset.y) of \(maxOffset)")
                pinnedBottom = false
            }
        } else if pinnedTop, atRest {
            if scroll.scrollOffset.y > 0.5 {
                fail("\(what): pinned to the top, but offset \(scroll.scrollOffset.y)")
                pinnedTop = false
            }
        }
    }

    func checkRest(_ what: String) {
        guard atRest, let fe = list else { return }
        checks += 1
        let vp = viewport
        let pinned = fe.pinnedRow?.row
        var rows: [(index: Int, id: Int, model: CGRect, shot: CGRect, pinned: Bool)] = []
        for row in fe.children {
            guard let id = id(of: row), let index = row.locals.last?.asInt, let e = topElement(row), let l = e.renderObject as? CALayer, l.superlayer != nil else { continue }
            let model = view.absoluteFrame(e)
            let shot = screenFrame(l)
            let isPinned = row === pinned
            if !isPinned && l.zPosition != 0 && shot.intersects(vp) { fail("\(what): row \(id) is a stale sticky layer (z \(l.zPosition))"); return }
            if !isPinned, abs(shot.minY - model.minY) > ListStabilityHarness.tolerance || abs(shot.height - model.height) > ListStabilityHarness.tolerance {
                if shot.intersects(vp) || model.intersects(vp) { fail("\(what): row \(id) presented at \(shot.minY)/\(shot.height), model \(model.minY)/\(model.height)"); return }
            }
            rows.append((index, id, model, shot, isPinned))
        }
        rows.sort { $0.index < $1.index }
        let offsets = fe.rowOffsets
        let top = vp.minY + max(0, -scroll.scrollOffset.y)
        let visible = rows.filter { !$0.pinned && $0.model.maxY > vp.minY && $0.model.minY < vp.maxY && $0.model.height > 0 }
        for i in 0..<offsets.count {
            guard let m = rowModelRange(i) else { continue }
            if m.upperBound > vp.minY + 0.5 && m.lowerBound < vp.maxY - 0.5 && m.upperBound - m.lowerBound > 0.5 {
                if !visible.contains(where: { $0.index == i }) && !(pinned.map { fe.lazyRows?[i] === $0 } ?? false) {
                    fail("\(what): row index \(i) is in the viewport but has no layer")
                    return
                }
            }
        }
        for k in 1..<max(1, visible.count) {
            let a = visible[k - 1], b = visible[k]
            guard b.index == a.index + 1 else { continue }
            let gap = b.shot.minY - a.shot.maxY
            if abs(gap - CGFloat(spacing)) > ListStabilityHarness.tolerance {
                fail("\(what): gap \(gap) between rows \(a.id) and \(b.id)")
                return
            }
        }
        if let p = fe.pinnedRow, let l = topLayer(p.row), let e = topElement(p.row) {
            let shot = screenFrame(l)
            let expected = view.absoluteFrame(e).minY + p.dy
            if abs(shot.minY - expected) > ListStabilityHarness.tolerance { fail("\(what): pinned header at \(shot.minY), expected \(expected)") }
        }
        _ = top
    }

    func rowModelRange(_ i: Int) -> ClosedRange<CGFloat>? {
        guard let fe = list, i < fe.rowOffsets.count, let l = fe.layoutParent else { return nil }
        let h = fe.rowHeights[i]
        guard LayoutEngine.measured(h) || fe.lazyRows?[i] != nil else { return nil }
        let listTop = view.absoluteFrame(l).minY + l.style.padding.top
        let y = listTop + fe.rowOffsets[i]
        return y...(y + h)
    }

    func advance(_ n: Int, during: (() -> Void)? = nil) {
        for _ in 0..<n {
            t += ListStabilityHarness.frameTime
            frames += 1
            view.content.timeOffset = t
            prune(view.content)
            flushLayers()
            let mid = snapshot()
            ListStabilityHarness.debugLog.append("frame \(frames) idle")
            idle()
            flushLayers()
            checkLayers("idle")
            let after = snapshot()
            for (id, a) in mid {
                guard let b = after[id], a.opacity > 0.01, b.opacity > 0.01, a.z == b.z else { continue }
                if abs(a.y - b.y) > ListStabilityHarness.tolerance {
                    let l = anchorLayer(id)
                    fail("idle pass: [layer \(l.map { ObjectIdentifier($0).hashValue % 100000 } ?? 0) touched \(list?.children.first { self.id(of: $0) == id }.map { topElement($0)?.touched ?? false } ?? false)] row \(id) (index \(items.firstIndex { $0.id == id } ?? -1)) jumped \(b.y - a.y) (\(a.y) -> \(b.y), h \(a.maxY - a.y) -> \(b.maxY - b.y)), anims \(l?.animationKeys() ?? []), offset \(scroll.scrollOffset.y), presented \(presentedOffset), content anims \(scrollLayer?.content.animationKeys() ?? [])")
                    break
                }
            }
            during?()
            checkAnchor("frame")
            checkRest("rest")
        }
    }

    func update(_ what: String, animated: Bool, moved: Set<Int> = [], _ change: () -> Void) {
        trace.append(what + (animated ? "" : " (instant)") + (ProcessInfo.processInfo.environment["LIST_DEBUG"] != nil ? " @\(frames) nav \(scrollLayer?.activeNavigation.map { "\($0.target) end \($0.end - t)" } ?? "-") res \(scrollLayer?.content.animationKeys() ?? [])" : ""))
        let before = snapshot()
        view.structuralAnimation = animated ? 0.2 : 0
        let interrupting = navigating
        resetExpectations()
        let oldKeys = Dictionary(uniqueKeysWithValues: (list?.children ?? []).compactMap { row in id(of: row).flatMap { i in topLayer(row).map { (i, Set($0.animationKeys() ?? [])) } } })
        let oldAnims = Dictionary(uniqueKeysWithValues: (list?.children ?? []).compactMap { row in id(of: row).flatMap { i in topLayer(row).map { l in (i, (l.animationKeys() ?? []).compactMap { k in (l.animation(forKey: k) as? CABasicAnimation).map { (k, $0) } }) } } })
        change()
        reanchor(moved: moved)
        push()
        flushLayers()
        refreshBusy()
        checkLayers(what)
        let after = snapshot()
        checkInstant(before, after, animated: animated, scrolled: nil, what: what, navigation: interrupting)
        let wasReachable = anchorID.map { reachable($0) } ?? false
        checkAnchor(what)
        let pinnedNow = list?.pinnedRow.flatMap { self.id(of: $0.row) }
        if wasReachable, let id = anchorID, id != pinnedNow, let m = modelFrame(id), abs(m.minY - anchorY) <= ListStabilityHarness.tolerance, let l = anchorLayer(id) {
            var motion = newMotion(l, old: oldKeys[id] ?? [])
            let now = Set(l.animationKeys() ?? [])
            var folded: CGFloat = 0, foldedH: CGFloat = 0
            for (k, a) in oldAnims[id] ?? [] where !now.contains(k) && a.isAdditive {
                let left = CGFloat(1 - LoomResidualCurve.progress(a, elapsed: t - a.beginTime))
                if a.keyPath == "position", let p = (a.fromValue as? NSValue)?.pointValue { folded += p.y * left }
                if a.keyPath == "bounds.size.height", let h = a.fromValue as? NSNumber { foldedH += CGFloat(h.doubleValue) * left }
            }
            motion = abs(motion - (folded - foldedH * l.anchorPoint.y))
            if motion > ListStabilityHarness.tolerance { fail("\(what): the update animated the anchor row \(id) by \(motion)") }
        }
    }

    var scrollLayer: ScrollLayer? { scroll.renderObject as? ScrollLayer }
    var presentedOffset: CGFloat { scrollLayer.map { -(($0.content.presentation() ?? $0.content).position.y) } ?? scroll.scrollOffset.y }

    @discardableResult
    func userScroll(_ dy: CGFloat, fling: Bool = false) -> CGFloat {
        held = false
        let before = snapshot()
        let old = presentedOffset
        if ProcessInfo.processInfo.environment["LIST_DEBUG"] != nil { ListStabilityHarness.debugLog.append("PAN \(dy) model \(scroll.scrollOffset.y) presented \(old) content anims \(scrollLayer?.content.animationKeys() ?? []) max \(maxOffset)") }
        view.scrollByUser(scroll, by: dy)
        flushLayers()
        checkLayers("pan")
        if ProcessInfo.processInfo.environment["LIST_DEBUG"] != nil { ListStabilityHarness.debugLog.append("PAN done model \(scroll.scrollOffset.y) presented \(presentedOffset) max \(maxOffset)") }
        let inside = scroll.scrollOffset.y > 0.01 && scroll.scrollOffset.y < maxOffset - 0.01
        let applied = inside ? dy : presentedOffset - old
        let after = snapshot()
        if inside || abs(applied) < 1e-6 { checkInstant(before, after, animated: false, scrolled: applied, what: fling ? "fling" : "pan") }
        refreshBusy()
        resetExpectations()
        return applied
    }

    func newItem(_ rng: inout FuzzRNG, sticky: Double = 0.06) -> FuzzItem {
        defer { nextID += 1 }
        return FuzzItem(id: nextID, h: rng.pick([22, 30, 44, 44, 44, 60, 90, 130, 0.0, 37.5]), sticky: rng.chance(sticky), tint: rng.int(0..<2))
    }

    func visibleIndexRange() -> Range<Int> {
        let ids = Set(snapshot().keys)
        let idx = items.indices.filter { ids.contains(items[$0].id) }
        guard let a = idx.min(), let b = idx.max() else { return 0..<0 }
        return a..<(b + 1)
    }

    func region(_ rng: inout FuzzRNG) -> Int {
        let v = visibleIndexRange()
        switch rng.int(0..<4) {
        case 0: return rng.int(0...max(0, v.lowerBound))
        case 1: return rng.int(v.lowerBound...max(v.lowerBound, v.upperBound))
        case 2: return rng.int(min(items.count, v.upperBound)...items.count)
        default: return rng.int(0...items.count)
        }
    }

    func randomStep(_ rng: inout FuzzRNG) {
        let animated = rng.chance(0.75)
        switch rng.int(0..<100) {
        case 0..<18:
            let at = region(&rng)
            let n = rng.chance(0.2) ? rng.int(2...40) : 1
            let new = (0..<n).map { _ in newItem(&rng) }
            update("insert \(n) at \(at)", animated: animated) { items.insert(contentsOf: new, at: min(at, items.count)) }
        case 18..<32:
            guard items.count > 4 else { return }
            let at = min(region(&rng), items.count - 1)
            let n = min(items.count - at, rng.chance(0.2) ? rng.int(2...20) : 1)
            update("delete \(n) at \(at)", animated: animated) { items.removeSubrange(at..<(at + n)) }
        case 32..<38:
            guard items.count > 2 else { return }
            let from = min(region(&rng), items.count - 1)
            let to = min(region(&rng), items.count - 1)
            update("move \(items[from].id) \(from)->\(to)", animated: animated, moved: [items[from].id]) {
                let x = items.remove(at: from)
                items.insert(x, at: to)
            }
        case 38..<56:
            guard !items.isEmpty else { return }
            let n = rng.chance(0.3) ? rng.int(2...8) : 1
            var picks: [Int] = []
            for _ in 0..<n { picks.append(min(region(&rng), items.count - 1)) }
            let hs = picks.map { _ in rng.pick([0.0, 22, 30, 44, 60, 90, 130, 200, 51.5]) }
            update("resize \(zip(picks.map { items[$0].id }, hs).map { "\($0)=\($1)" })", animated: animated) {
                for (i, h) in zip(picks, hs) { items[i].h = h }
            }
        case 56..<60:
            update("replace same keys", animated: animated) { for i in items.indices { items[i].tint += 1 } }
        case 60..<63:
            let w = CGFloat(rng.pick([320, 400, 480, 360]))
            trace.append("width \(w)")
            let before = snapshot()
            view.setFrameSize(NSSize(width: w, height: view.frame.height))
            flushLayers()
            refreshBusy()
            checkInstant(before, snapshot(), animated: true, scrolled: nil, what: "width")
            checkAnchor("width")
        case 63..<75:
            let dy = CGFloat(rng.int(-90...90)) + (rng.chance(0.3) ? 0.5 : 0)
            trace.append("pan \(dy)")
            userScroll(dy)
        case 75..<83:
            var v = CGFloat(rng.int(-6000...6000))
            let n = rng.int(10...90)
            trace.append("fling \(v) x\(n)")
            for _ in 0..<n {
                let dy = v * CGFloat(ListStabilityHarness.frameTime)
                let s0 = snapshot()
                let applied = userScroll(dy, fling: true)
                let tracked = anchorID.flatMap { id in anchorLayer(id).flatMap { ($0.animationKeys() ?? []).isEmpty ? id : nil } }
                v *= 0.95
                if rng.chance(0.12) { randomUpdateMidGesture(&rng) }
                advance(1)
                if let id = tracked, id == anchorID, let a = s0[id], let b = snapshot()[id], a.z == 0, b.z == 0, a.opacity > 0.99, abs(applied) > 1e-6, scroll.scrollOffset.y > 0.01, scroll.scrollOffset.y < maxOffset - 0.01, !(scrollLayer?.hasResiduals ?? false) {
                    checks += 1
                    if abs((b.y - a.y) + applied) > ListStabilityHarness.tolerance { fail("fling: row \(id) moved \(b.y - a.y) in a frame with momentum delta \(-applied)") }
                }
            }
        case 83..<87:
            guard !items.isEmpty else { return }
            let target = items[rng.int(0..<items.count)]
            trace.append("reveal \(target.id)")
            navigate("reveal") { _ = view.reveal(id: "r\(target.id)", animated: true, flash: false) }
        case 87..<90:
            trace.append("toBottom")
            navigate("scroll to bottom") { scrollToBottom(animated: true) }
        default:
            let n = rng.int(0...3)
            trace.append("burst \(n)")
            for _ in 0..<n { randomUpdateMidGesture(&rng) }
        }
        advance(rng.chance(0.3) ? 0 : rng.int(1...40))
    }

    func randomUpdateMidGesture(_ rng: inout FuzzRNG) {
        let animated = rng.chance(0.75)
        switch rng.int(0..<3) {
        case 0:
            let at = region(&rng)
            let new = newItem(&rng, sticky: 0)
            update("mid insert at \(at)", animated: animated) { items.insert(new, at: min(at, items.count)) }
        case 1:
            guard items.count > 4 else { return }
            let at = min(region(&rng), items.count - 1)
            update("mid delete \(items[at].id)", animated: animated) { _ = items.remove(at: at) }
        default:
            guard !items.isEmpty else { return }
            let at = min(region(&rng), items.count - 1)
            let h = rng.pick([22.0, 44, 90, 150])
            update("mid resize \(items[at].id)=\(h)", animated: animated) { items[at].h = h }
        }
    }

    func navigate(_ what: String, _ action: () -> Void) {
        held = false
        let before = snapshot()
        let p0 = presentedOffset
        let probe = modelCandidates().first.map { (id: $0.id, y: $0.y + scroll.scrollOffset.y) }
        action()
        flushLayers()
        refreshBusy()
        checkLayers(what)
        let shift = probe.flatMap { p in modelFrame(p.id).map { $0.minY + scroll.scrollOffset.y - p.y } } ?? 0
        if abs(p0 + shift - scroll.scrollOffset.y) <= viewport.height {
            checkInstant(before, snapshot(), animated: true, scrolled: nil, what: what, navigation: true)
        }
        resetExpectations()
    }

    func scrollToBottom(animated: Bool) {
        view.scroll(scroll, toOffset: maxOffset, animated: animated)
    }

    func run(_ rng: inout FuzzRNG, steps: Int) {
        for _ in 0..<steps {
            randomStep(&rng)
            if failures.count >= maxFailures { return }
        }
        advance(40)
    }

    func openStream(_ rng: inout FuzzRNG, steps: Int) {
        for _ in 0..<steps {
            let animated = rng.chance(0.6)
            switch rng.int(0..<100) {
            case 0..<55:
                guard !items.isEmpty else { break }
                let n = rng.chance(0.3) ? rng.int(2...10) : 1
                var picks: [Int] = []
                for _ in 0..<n { picks.append(min(region(&rng), items.count - 1)) }
                let hs = picks.map { _ in rng.pick([0.0, 22, 30, 44, 60, 90, 130, 200, 51.5, 300]) }
                update("measure \(zip(picks.map { items[$0].id }, hs).map { "\($0)=\($1)" })", animated: animated) {
                    for (i, h) in zip(picks, hs) where items[i].id != anchorID { items[i].h = h }
                }
            case 55..<75:
                let page = (0..<rng.int(10...60)).map { _ in newItem(&rng, sticky: 0) }
                let top = rng.chance(0.5)
                update("page \(page.count) at \(top ? "top" : "bottom")", animated: animated) { items.insert(contentsOf: page, at: top ? 0 : items.count) }
            case 75..<85:
                guard items.count > 4 else { break }
                let at = min(region(&rng), items.count - 1)
                guard items[at].id != anchorID else { break }
                update("drop \(items[at].id)", animated: animated) { _ = items.remove(at: at) }
            default:
                break
            }
            advance(rng.chance(0.3) ? 0 : rng.int(1...30))
            if failures.count >= maxFailures { return }
        }
        advance(40)
    }

    func overscroll(to y: CGFloat, what: String) {
        trace.append("\(what) \(y)")
        let before = snapshot()
        let old = presentedOffset
        let start = scroll.scrollOffset.y
        scroll.elasticOffsets = true
        scroll.scrollOffset.y = y
        scroll.sticksToBottom = y >= scroll.maxScrollOffset - 0.5
        view.applyScroll(scroll)
        flushLayers()
        refreshBusy()
        let moved = presentedOffset - old
        if abs(moved - (scroll.scrollOffset.y - start)) > ListStabilityHarness.tolerance { fail("\(what): content moved \(moved) for a rubber-band delta of \(y - old) (model \(scroll.scrollOffset.y))") }
        checkInstant(before, snapshot(), animated: false, scrolled: scroll.scrollOffset.y - start, what: what)
        if abs(scroll.scrollOffset.y - y) > 0.01 { fail("\(what): model offset \(scroll.scrollOffset.y), asked \(y)") }
        resetExpectations()
    }

    func elasticStream(_ rng: inout FuzzRNG, steps: Int) {
        for _ in 0..<steps {
                switch rng.int(0..<100) {
            case 0..<25:
                let d = CGFloat(rng.int(10...120))
                let top = mode == .top ? rng.chance(0.6) : rng.chance(0.3)
                userScroll(top ? -scroll.scrollOffset.y : maxOffset - scroll.scrollOffset.y)
                advance(1)
                for k in 1...4 { overscroll(to: top ? -d * CGFloat(k) / 4 : maxOffset + d * CGFloat(k) / 4, what: "rubber band") }
                for _ in 0..<rng.int(0...6) {
                    randomUpdateMidGesture(&rng)
                    advance(rng.int(0...4))
                }
                let n = rng.int(4...20)
                for k in 1...n {
                    let from = scroll.scrollOffset.y
                    let to = min(max(0, from), maxOffset)
                    let p = 1 - pow(1 - 1 / CGFloat(n - k + 1), 3)
                    overscroll(to: k == n ? to : from + (to - from) * p, what: "bounce")
                    if rng.chance(0.15) { randomUpdateMidGesture(&rng) }
                    advance(1)
                }
            case 25..<70:
                randomUpdateMidGesture(&rng)
            default:
                let dy = CGFloat(rng.int(-90...90))
                trace.append("pan \(dy)")
                userScroll(dy)
            }
            advance(rng.chance(0.3) ? 0 : rng.int(1...20))
            if failures.count >= maxFailures { return }
        }
        advance(40)
    }

    func chatStream(_ rng: inout FuzzRNG, steps: Int) {
        var streaming: Int?
        var typing: Int?
        var widgets: [Int] = []
        for _ in 0..<steps {
            let animated = rng.chance(0.9)
            switch rng.int(0..<100) {
            case 0..<40:
                if let id = streaming, let i = items.firstIndex(where: { $0.id == id }) {
                    let grow = Double(rng.int(4...48))
                    update("stream \(id) +\(grow)", animated: animated) { items[i].h += grow }
                } else {
                    let new = FuzzItem(id: nextID, h: 22)
                    nextID += 1
                    streaming = new.id
                    update("reply \(new.id)", animated: animated) { items.append(new) }
                }
            case 40..<48:
                if let id = typing {
                    typing = nil
                    update("typing off", animated: animated) { items.removeAll { $0.id == id } }
                } else {
                    let new = FuzzItem(id: nextID, h: 30)
                    nextID += 1
                    typing = new.id
                    update("typing on", animated: animated) { items.append(new) }
                }
            case 48..<58:
                if !widgets.isEmpty && rng.chance(0.4) {
                    let id = widgets.removeFirst()
                    update("widget \(id) off", animated: animated) { items.removeAll { $0.id == id } }
                } else if let id = widgets.last, rng.chance(0.5), let i = items.firstIndex(where: { $0.id == id }) {
                    let h = Double(rng.pick([80, 160, 240, 60]))
                    update("widget \(id) = \(h)", animated: animated) { items[i].h = h }
                } else {
                    let new = FuzzItem(id: nextID, h: Double(rng.pick([90, 140, 200])))
                    nextID += 1
                    widgets.append(new.id)
                    let at = max(0, items.count - rng.int(0...2))
                    update("widget \(new.id) on at \(at)", animated: animated) { items.insert(new, at: at) }
                }
            case 58..<64:
                streaming = nil
                let new = FuzzItem(id: nextID, h: Double(rng.pick([44, 60, 90])))
                nextID += 1
                update("message \(new.id)", animated: animated) { items.append(new) }
            case 64..<72:
                trace.append("toBottom")
                navigate("scroll to bottom") { scrollToBottom(animated: true) }
            case 72..<82:
                let dy = CGFloat(rng.int(-160...60))
                trace.append("pan \(dy)")
                userScroll(dy)
            case 82..<86:
                let new = (0..<rng.int(5...30)).map { _ in newItem(&rng, sticky: 0) }
                update("load more \(new.count)", animated: animated) { items.insert(contentsOf: new, at: 0) }
            default:
                break
            }
            advance(rng.int(0...36))
            if failures.count >= maxFailures { return }
        }
        advance(40)
    }

    static func traceHarness(_ trace: ListTrace, spacing: Int) throws -> (ListStabilityHarness, [String: Int]) {
        var keys: [String: Int] = [:]
        var items: [FuzzItem] = []
        for (i, r) in trace.initial.enumerated() {
            keys[r.key] = i + 1
            items.append(FuzzItem(id: i + 1, h: r.height, tint: i % 2))
        }
        let h = try ListStabilityHarness(mode: trace.list.anchor == "bottom" ? .chat : .top, spacing: spacing, seed: 0, initial: items, size: NSSize(width: trace.list.width, height: trace.list.viewport_height))
        h.nextID = items.count + 1
        return (h, keys)
    }

    func replay(trace: ListTrace, keys initialKeys: [String: Int]) {
        var keys = initialKeys
        func id(_ k: String) -> Int {
            if let i = keys[k] { return i }
            keys[k] = nextID
            nextID += 1
            return keys[k]!
        }
        var expected: [[ListTrace.Row]] = []
        try? trace.replay { _, rows, _ in expected.append(rows) }
        var gestures: [[CGFloat]] = []
        var clock: Double = 0
        var reading: [Int: (id: Int, y: CGFloat)] = [:]
        var stablePrev: [Int: Shot]?
        var leftBottom = false
        var holding: Int?
        func expectations() {
            if let k = holding, Int(clock) >= trace.expect[k].to_ms {
                holding = nil
                view.setScrollPosition(nil)
                held = false
                if trace.expect.contains(where: { $0.mode == "pinned_bottom" && abs($0.from_ms - trace.expect[k].to_ms) <= 20 }) && scroll.scrollOffset.y < maxOffset - 0.5 {
                    navigate("host pins the bottom after the reading space fills") { view.scroll(scroll, toOffset: maxOffset, animated: true, duration: 0.2) }
                }
                resetExpectations()
            }
            if !gestures.isEmpty && scroll.scrollOffset.y < maxOffset - 0.5 { leftBottom = true }
            if leftBottom && scroll.scrollOffset.y >= maxOffset - 0.5 { leftBottom = false }
            let ms = Int(clock)
            let scrolling = !gestures.isEmpty
            for (k, w) in trace.expect.enumerated() where ms >= w.from_ms && ms < w.to_ms {
                checks += 1
                switch w.mode {
                case "pinned_bottom":
                    if !scrolling && !leftBottom && scroll.scrollOffset.y < maxOffset - 0.5 { fail("trace \(trace.name) t=\(ms): expected pinned to the bottom, offset \(scroll.scrollOffset.y) of \(maxOffset)") }
                case "reading_anchor":
                    guard let key = w.key, let rid = keys[key], let m = modelFrame(rid) else { continue }
                    if let r = reading[k], !scrolling {
                        let target = scroll.scrollOffset.y + (m.minY - r.y)
                        if target > maxOffset + 0.5 || target < -0.5 {
                            spacerShort += 1
                            reading[k] = (rid, m.minY)
                        } else if abs(m.minY - r.y) > ListStabilityHarness.tolerance {
                            fail("trace \(trace.name) t=\(ms): reading anchor \(key) moved \(m.minY - r.y)")
                        }
                    } else {
                        reading[k] = (rid, m.minY)
                        view.setScrollPosition(LoomView.LoomScrollPosition(key: .int(rid), offset: m.minY - viewport.minY))
                        held = true
                        anchorID = rid
                        anchorY = m.minY
                        holding = k
                    }
                case "stable":
                    let now = snapshot()
                    if let prev = stablePrev, !scrolling {
                        for (rid, a) in prev {
                            guard let b = now[rid], a.opacity > 0.99, b.opacity > 0.99 else { continue }
                            if abs(b.y - a.y) > ListStabilityHarness.tolerance { fail("trace \(trace.name) t=\(ms): row \(rid) moved \(b.y - a.y) in a stable window"); break }
                        }
                    }
                    stablePrev = now
                default:
                    break
                }
            }
        }
        func tick() {
            if !gestures.isEmpty {
                for g in gestures.indices where !gestures[g].isEmpty {
                    let dy = gestures[g].removeFirst()
                    trace_(String(format: "scroll %.1f", dy))
                    userScroll(dy)
                }
                gestures.removeAll { $0.isEmpty }
            }
            advance(1)
            clock += ListStabilityHarness.frameTime * 1000
            expectations()
        }
        for (u, batch) in trace.updates.enumerated() {
            while clock + ListStabilityHarness.frameTime * 1000 <= Double(batch.t_ms) { tick() }
            var changed = false
            var animated = false
            var size: NSSize?
            var next = items
            for ev in batch.events {
                switch ev.op {
                case "insert":
                    let item = FuzzItem(id: id(ev.key ?? "?"), h: ev.height ?? 44, tint: nextID % 2)
                    var at = next.count
                    if let a = ev.after, let i = next.firstIndex(where: { $0.id == keys[a] }) { at = i + 1 }
                    else if let b = ev.before, let i = next.firstIndex(where: { $0.id == keys[b] }) { at = i }
                    else if ev.at == "top" { at = 0 }
                    next.insert(item, at: at)
                    changed = true
                    animated = animated || (ev.anim ?? true)
                case "insert_many":
                    let rows = (ev.rows ?? []).map { FuzzItem(id: id($0.key), h: $0.height) }
                    next.insert(contentsOf: rows, at: ev.at == "top" ? 0 : next.count)
                    changed = true
                    animated = animated || (ev.anim ?? true)
                case "remove":
                    let rid = id(ev.key ?? "?")
                    next.removeAll { $0.id == rid }
                    changed = true
                    animated = animated || (ev.anim ?? true)
                case "resize", "reload":
                    let rid = id(ev.key ?? "?")
                    if let i = next.firstIndex(where: { $0.id == rid }) { next[i].h = ev.height ?? next[i].h }
                    changed = true
                    animated = animated || (ev.anim ?? true)
                case "viewport":
                    size = NSSize(width: ev.width ?? view.frame.width, height: ev.viewport_height ?? view.frame.height)
                    for (k, hh) in ev.heights ?? [:] {
                        let rid = id(k)
                        if let i = next.firstIndex(where: { $0.id == rid }) { next[i].h = hh }
                    }
                case "scroll":
                    let total = -CGFloat(ev.dy ?? 0)
                    let n = max(1, Int((Double(ev.duration_ms ?? 0) / 1000 / ListStabilityHarness.frameTime).rounded()))
                    var weights: [CGFloat] = []
                    for k in 0..<n { weights.append(ev.kind == "fling" ? pow(0.9, CGFloat(k)) : 1) }
                    let sum = weights.reduce(0, +)
                    gestures.append(weights.map { total * $0 / sum })
                case "scroll_to_bottom":
                    let d = Double(ev.duration_ms ?? 350) / 1000
                    trace_("toBottom")
                    navigate("scroll to bottom") { view.scroll(scroll, toOffset: maxOffset, animated: ev.anim ?? true, duration: d) }
                default:
                    fail("trace \(trace.name): unknown op \(ev.op)")
                }
            }
            if let size {
                trace_("viewport \(size)")
                let before = snapshot()
                resetExpectations()
                items = next
                reanchor(moved: [])
                view.runtime.set("items", value())
                view.setFrameSize(size)
                flushLayers()
                refreshBusy()
                checkInstant(before, snapshot(), animated: false, scrolled: nil, what: "viewport")
                checkAnchor("viewport")
            } else if changed {
                let target = next
                self.update("trace \(trace.name) update \(u) t=\(batch.t_ms)", animated: animated) { items = target }
            }
            if u < expected.count {
                let want = expected[u].map { (keys[$0.key] ?? -1, $0.height) }
                let have = items.map { ($0.id, $0.h) }
                if want.count != have.count || zip(want, have).contains(where: { $0.0 != $1.0 || abs($0.1 - $1.1) > 0.001 }) { fail("trace \(trace.name): adapter rows differ from the trace replay at update \(u)") }
            }
            if failures.count >= maxFailures { return }
        }
        for _ in 0..<60 { tick() }
    }

    func trace_(_ s: String) { trace.append(s) }
}
