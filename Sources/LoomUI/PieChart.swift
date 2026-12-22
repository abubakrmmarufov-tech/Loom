import AppKit
import LoomCore

final class PieChartLayer: LoomLayer {
    struct Item: Equatable {
        var id: String
        var count: Int
        var color: CGColor
        var badge: LoomCoreTextBackend.Label?
        var particle: CGImage?
    }

    struct Model: Equatable {
        var items: [Item] = []
        var text = ""
        var stroke: CGColor?
        var strokeWidth: CGFloat = 1
        var textColor: CGColor?
        var labelColor: CGColor?
        var tooltipTint: CGColor?
        var dark = false
        var particleScale: CGFloat = 2
    }

    final class Section: CALayer {
        let shape = CAShapeLayer()
        let gradient = CAGradientLayer()
        let stroke = CAShapeLayer()
        let label = CALayer()
        struct Key: Equatable {
            var start: CGFloat
            var end: CGFloat
            var radius: CGFloat
            var inner: CGFloat
            var strokeWidth: CGFloat
            var color: CGColor
            var stroke: CGColor
            var scale: CGFloat
        }

        var key: Key?
        var particleBox: CALayer?
        var particleImage: CGImage?
        var particleScale: CGFloat = 2
        var color: CGColor?
        var labelKey: (String, CGFloat, CGColor, CGFloat)?

        override init() {
            super.init()
            setup()
        }

        override init(layer: Any) {
            super.init(layer: layer)
        }

        required init?(coder: NSCoder) { nil }

        private func setup() {
            delegate = LoomActionlessDelegate.shared
            for l in [shape, gradient, stroke, label] as [CALayer] { l.delegate = LoomActionlessDelegate.shared }
            shape.fillColor = CGColor(gray: 1, alpha: 1)
            gradient.type = .radial
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 1, y: 1)
            gradient.locations = [0.5, 0.65, 0.75, 0.85, 1]
            stroke.fillColor = nil
            stroke.lineCap = .round
            mask = shape
            addSublayer(gradient)
            addSublayer(stroke)
            addSublayer(label)
        }

        func update(color c: CGColor, size: CGSize, path: CGPath, strokePath: CGPath, strokeColor: CGColor, strokeWidth: CGFloat, scale: CGFloat) {
            let bounds = CGRect(origin: .zero, size: size)
            if shape.frame != bounds {
                shape.frame = bounds
                gradient.frame = bounds
                stroke.frame = bounds
            }
            for l in [shape, gradient, stroke] as [CALayer] where l.contentsScale != scale { l.contentsScale = scale }
            stroke.path = strokePath
            if stroke.strokeColor != strokeColor { stroke.strokeColor = strokeColor }
            if stroke.lineWidth != strokeWidth { stroke.lineWidth = strokeWidth }
            if color != c {
                color = c
                let normal = NSColor(cgColor: c) ?? .white
                let device = normal.usingColorSpace(.deviceRGB) ?? normal
                var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
                device.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
                let darker = NSColor(hue: hue, saturation: saturation, brightness: max(0, min(1, brightness * 0.96)), alpha: alpha).cgColor
                let n = device.cgColor
                gradient.colors = [darker, n, n, n, darker]
            }
            shape.path = path
        }

        func updateLabel(_ text: String?, fontSize: CGFloat, color: CGColor, center: CGPoint, scale: CGFloat, space: CGColorSpace) {
            guard let text = text else {
                if !label.isHidden { label.isHidden = true }
                return
            }
            if label.isHidden { label.isHidden = false }
            if let k = labelKey, k.0 == text, k.1 == fontSize, k.2 == color, k.3 == scale {
            } else {
                labelKey = (text, fontSize, color, scale)
                let image = PieChartText.labelImage(text, size: fontSize, color: color, scale: scale, space: space)
                label.bounds = CGRect(origin: .zero, size: image.size)
                label.contents = image.image
            }
            label.position = center
        }

        func updateParticles(_ image: CGImage?, imageScale: CGFloat, frozen: Bool) {
            let factor = max(1, imageScale)
            guard image !== particleImage || particleScale != factor else {
                if let box = particleBox { SpoilerDust.freeze(box, frozen) }
                return
            }
            particleImage = image
            particleScale = factor
            guard let image = image else {
                particleBox?.removeFromSuperlayer()
                particleBox = nil
                return
            }
            let box: CALayer
            if let existing = particleBox {
                box = existing
            } else {
                let r = CAReplicatorLayer()
                r.delegate = LoomActionlessDelegate.shared
                r.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
                r.instanceCount = PieChartParticles.instances
                r.instanceTransform = CATransform3DMakeRotation(2 * .pi / CGFloat(PieChartParticles.instances), 0, 0, 1)
                r.instanceDelay = PieChartParticles.delay
                insertSublayer(r, above: gradient)
                particleBox = r
                box = r
                let begin = r.convertTime(CACurrentMediaTime(), from: nil) - PieChartParticles.lead
                for track in PieChartParticles.tracks {
                    let p = CALayer()
                    p.delegate = LoomActionlessDelegate.shared
                    r.addSublayer(p)
                    PieChartParticles.animate(p, track, begin: begin)
                }
            }
            let size = CGSize(width: CGFloat(image.width) / factor, height: CGFloat(image.height) / factor)
            for p in box.sublayers ?? [] {
                p.contents = image
                p.bounds = CGRect(origin: .zero, size: size)
            }
            SpoilerDust.freeze(box, frozen)
        }
    }

    static let noActions: [String: CAAction] = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "transform": NSNull(), "contents": NSNull(), "hidden": NSNull(), "frame": NSNull(), "anchorPoint": NSNull(), "sublayers": NSNull(), "mask": NSNull(), "contentsScale": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull(), "path": NSNull(), "colors": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull(), "fillColor": NSNull()]
    static let initialAngle: CGFloat = .pi / 3

    private let chart = CALayer()
    let total = CounterLayer()
    private var sections: [String: Section] = [:]
    private(set) var model = Model()
    private var drawn: (Model, CGSize, CGFloat, Int)?
    private var totalKey: (String, CGFloat)?
    private var totalBox: CounterBox?

    override func commonInit() {
        super.commonInit()
        chart.delegate = LoomActionlessDelegate.shared
        total.actions = PieChartLayer.noActions
        total.clip.masksToBounds = true
        addSublayer(chart)
        addSublayer(total)
    }

    func reset() {
        stopTicking()
        counting = [:]
        countSteps = 0
        started = false
        tooltip?.removeFromSuperlayer()
        leaving?.removeFromSuperlayer()
        tooltip = nil
        leaving = nil
        hovered = nil
        hoverIds = []
        hoverSel = []
        hoverRad = []
        hoverCount = 1
        hoverStart = 0
        for s in sections.values { s.removeFromSuperlayer() }
        sections = [:]
        model = Model()
        drawn = nil
        totalKey = nil
        total.reset()
    }

    override func configure(_ e: Element, theme: LoomTheme) {
        let s = e.style
        var m = Model()
        if let list = s.steps.asList {
            m.items.reserveCapacity(list.count)
            for (i, v) in list.enumerated() {
                guard case let .record(r) = v else { continue }
                let id = r["id"].map { $0.text } ?? String(i)
                let count = r["count"]?.asDouble.map { $0.isFinite ? Int(max(0, min(9.2e18, $0))) : 0 } ?? 0
                let color = theme.color(r["color"].flatMap { ColorRef($0) }, default: "accent")
                m.items.append(Item(id: id, count: count, color: color, badge: r["badge"].flatMap { PieChartText.badge($0, theme: theme) }, particle: r["particle"]?.asString.flatMap { $0.isEmpty ? nil : theme.images?($0) }))
            }
        }
        m.text = s.text
        m.stroke = theme.color(s.borderColor, default: "background")
        m.strokeWidth = s.lineWidth ?? 1
        m.textColor = theme.color(s.foreground, default: "text")
        m.labelColor = theme.color(s.tint, default: "white")
        m.tooltipTint = theme.color(.alpha(.token("card"), 0.8), default: "card")
        m.dark = theme.isDark
        m.particleScale = theme.resolvedImageScale(fallback: max(1, contentsScale))
        let previous = model
        model = m
        startCountUp(from: previous)
        redraw()
        if tooltip != nil { updateTooltip(animated: false) }
    }

    override func layoutContent() {
        redraw()
    }

    struct Count: Equatable {
        var value: Int
        var time: CGFloat
    }

    static var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static let countRate: CFTimeInterval = 60

    private(set) var counting: [String: Count] = [:]
    private var countStart: CFTimeInterval = 0
    private var countSteps = 0
    private var countGeneration = 0
    private var stopFrames: (() -> Void)?

    func shown(_ item: Item) -> Int {
        counting[item.id]?.value ?? item.count
    }

    var isCounting: Bool { !counting.isEmpty }

    private func startCountUp(from previous: Model) {
        guard !PieChartLayer.reduceMotion() else {
            counting = [:]
            return
        }
        let animated = started
        var updated = counting
        let old = Dictionary(previous.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in model.items {
            if let prev = old[item.id] {
                guard prev != item else { continue }
                if let c = updated[item.id] {
                    updated[item.id] = Count(value: c.value, time: 0)
                } else if animated {
                    updated[item.id] = Count(value: prev.count, time: 0)
                }
            } else if animated {
                updated[item.id] = Count(value: 0, time: 0)
            }
        }
        if previous.items.isEmpty, !model.items.isEmpty {
            let average = model.items.reduce(0) { $0 + CGFloat($1.count) } / CGFloat(model.items.count)
            let mean = Int(min(9.2e18, average))
            for item in model.items { updated[item.id] = Count(value: mean, time: 0) }
        }
        let valid = Set(model.items.map { $0.id })
        counting = updated.filter { valid.contains($0.key) }
        guard !counting.isEmpty else { return }
        countStart = convertTime(CACurrentMediaTime(), from: nil)
        countSteps = 1
        stepCount()
        if !counting.isEmpty { startTicking() }
    }

    private func stepCount() {
        let targets = Dictionary(model.items.map { ($0.id, $0.count) }, uniquingKeysWith: { a, _ in a })
        for (key, value) in counting {
            guard let target = targets[key] else { continue }
            let d = CGFloat(target - value.value)
            let time = value.time + 0.016 / 3
            let result = d * PieChartLayer.easeInOut(time)
            let current = Int(result < 0 ? floor(result) : ceil(result))
            if current == 0 {
                counting[key] = nil
            } else {
                counting[key] = Count(value: value.value + current, time: time)
            }
        }
    }

    func tick(at time: CFTimeInterval) {
        var changed = false
        if !counting.isEmpty {
            let due = 1 + Int(((time - countStart) * PieChartLayer.countRate + 0.0001).rounded(.down))
            if due > countSteps {
                while countSteps < due, !counting.isEmpty {
                    stepCount()
                    countSteps += 1
                }
                changed = true
            }
        }
        let frame = hoverFrame(at: time)
        if frame != shownHoverFrame { changed = true }
        let done = counting.isEmpty && frame >= hoverCount - 1
        if changed, done || isOnScreen {
            layoutSections(size: bounds.size, scale: max(1, contentsScale), time: time)
        }
        if done { stopTicking() }
    }

    var isOnScreen: Bool {
        var root: CALayer = self
        while let s = root.superlayer {
            if s.masksToBounds, !s.bounds.intersects(convert(bounds, to: s)) { return false }
            root = s
        }
        return root.bounds.intersects(convert(bounds, to: root))
    }

    private func startTicking() {
        guard stopFrames == nil else { return }
        var host: CALayer? = superlayer
        while let l = host, !((l.delegate as AnyObject?) is LoomView) { host = l.superlayer }
        guard let view = (host?.delegate as AnyObject?) as? LoomView else {
            countGeneration += 1
            let generation = countGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.countGeneration == generation, !self.counting.isEmpty else { return }
                self.startTicking()
            }
            return
        }
        stopFrames = view.loomFrames(maxFps: 0) { [weak self] _ in
            guard let self = self else { return }
            self.tick(at: self.convertTime(CACurrentMediaTime(), from: nil))
        }
    }

    private func stopTicking() {
        countGeneration += 1
        stopFrames?()
        stopFrames = nil
    }

    var isTicking: Bool { stopFrames != nil }

    static func easeInOut(_ x: CGFloat) -> CGFloat {
        let x1: CGFloat = 0.42, y1: CGFloat = 0, x2: CGFloat = 0.58, y2: CGFloat = 1
        func a(_ a1: CGFloat, _ a2: CGFloat) -> CGFloat { 1 - 3 * a2 + 3 * a1 }
        func b(_ a1: CGFloat, _ a2: CGFloat) -> CGFloat { 3 * a2 - 6 * a1 }
        func c(_ a1: CGFloat) -> CGFloat { 3 * a1 }
        func bezier(_ t: CGFloat, _ a1: CGFloat, _ a2: CGFloat) -> CGFloat { ((a(a1, a2) * t + b(a1, a2)) * t + c(a1)) * t }
        func slope(_ t: CGFloat, _ a1: CGFloat, _ a2: CGFloat) -> CGFloat { 3 * a(a1, a2) * t * t + 2 * b(a1, a2) * t + c(a1) }
        var t = x
        for _ in 0..<4 {
            let s = slope(t, x1, x2)
            if s == 0 { break }
            t -= (bezier(t, x1, x2) - x) / s
        }
        let value = bezier(t, y1, y2)
        return value >= 0.997 ? 1 : value
    }

    deinit {
        stopFrames?()
    }

    private var started = false

    private func redraw() {
        let size = bounds.size
        let scale = max(1, contentsScale)
        started = true
        if let d = drawn, d.0 == model, d.1 == size, d.2 == scale, d.3 == countSteps { return }
        drawn = (model, size, scale, countSteps)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chart.frame = CGRect(origin: .zero, size: size)
        layoutSections(size: size, scale: scale, force: true)
        layoutTotal(size: size, scale: scale)
        CATransaction.commit()
    }

    struct HoverState: Equatable {
        var selection: [String: CGFloat] = [:]
        var radius: [String: CGFloat] = [:]
    }

    static let hoverRate: CGFloat = 120
    static let hoverStep: CGFloat = 0.016 * 8 * 60 / hoverRate

    private(set) var hovered: String?
    private var hoverIds: [String] = []
    private var hoverSel: [CGFloat] = []
    private var hoverRad: [CGFloat] = []
    private var hoverCount = 1
    private var hoverStart: CFTimeInterval = 0

    var isHoverAnimating: Bool {
        hoverCount > 1 && convertTime(CACurrentMediaTime(), from: nil) < hoverStart + CFTimeInterval(hoverCount - 1) / CFTimeInterval(PieChartLayer.hoverRate)
    }

    private func hoverFrame(at t: CFTimeInterval) -> Int {
        max(0, min(hoverCount - 1, Int(((t - hoverStart) * CFTimeInterval(PieChartLayer.hoverRate) + 0.0001).rounded(.down))))
    }

    private var shownHoverFrame = 0

    private func resimulateHover(at now: CFTimeInterval) {
        let ids = model.items.map { $0.id }
        let k = hoverFrame(at: now)
        let previous = Dictionary(hoverIds.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let n0 = hoverIds.count
        let sel0 = ids.map { id in previous[id].map { hoverSel[k * n0 + $0] } ?? 0 }
        let rad0 = ids.map { id in previous[id].map { hoverRad[k * n0 + $0] } ?? 0 }
        let simulated = PieChartLayer.simulate(sel0, rad0, selected: hovered.flatMap { ids.firstIndex(of: $0) })
        hoverIds = ids
        hoverSel = simulated.0
        hoverRad = simulated.1
        hoverCount = simulated.2
        hoverStart = now
        shownHoverFrame = 0
        if hoverCount > 1 {
            if !isOnScreen { hoverStart = now - CFTimeInterval(hoverCount) / CFTimeInterval(PieChartLayer.hoverRate) }
            startTicking()
        }
    }

    func simulateHover(from state: HoverState) -> [HoverState] {
        let ids = model.items.map { $0.id }
        let (sel, rad, count) = PieChartLayer.simulate(ids.map { state.selection[$0] ?? 0 }, ids.map { state.radius[$0] ?? 0 }, selected: hovered.flatMap { ids.firstIndex(of: $0) })
        return (0..<count).map { k in
            var s = HoverState()
            for (i, id) in ids.enumerated() {
                if sel[k * ids.count + i] > 0 { s.selection[id] = sel[k * ids.count + i] }
                if rad[k * ids.count + i] > 0 { s.radius[id] = rad[k * ids.count + i] }
            }
            return s
        }
    }

    static func simulate(_ sel0: [CGFloat], _ rad0: [CGFloat], selected: Int?) -> ([CGFloat], [CGFloat], Int) {
        let n = sel0.count
        let step = hoverStep
        var sel = sel0, rad = rad0
        var outSel = sel0, outRad = rad0
        var count = 1
        var nextSel = sel, nextRad = rad
        while count < 512 {
            var any = false
            for i in 0..<n {
                if i == selected {
                    nextSel[i] = min(sel[i] + step, 1)
                } else {
                    nextSel[i] = sel[i] > 0 ? max(0, sel[i] - step) : 0
                }
                if nextSel[i] > 0 { any = true }
            }
            for i in 0..<n {
                nextRad[i] = any && nextSel[i] == 0 ? min(rad[i] + step, 1) : max(rad[i] - step, 0)
            }
            if nextSel == sel && nextRad == rad { break }
            outSel.append(contentsOf: nextSel)
            outRad.append(contentsOf: nextRad)
            sel = nextSel
            rad = nextRad
            count += 1
        }
        return (outSel, outRad, count)
    }

    func item(at point: CGPoint) -> Item? {
        let size = bounds.size
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let side = min(size.width, size.height)
        let radius = side / 2 - model.strokeWidth - 8
        let innerRadius = side / 2.5 / 2
        let distance = hypot(center.x - point.x, center.y - point.y)
        if distance > radius || distance < innerRadius { return nil }
        let angle = atan2(center.y - point.y, center.x - point.x) + .pi
        let total = model.items.reduce(0) { $0 + CGFloat($1.count) }
        var start = PieChartLayer.initialAngle
        for item in model.items {
            let end = start + 2 * .pi * (CGFloat(item.count) / total)
            if angle >= start && angle <= end || angle + .pi * 2 >= start && angle + .pi * 2 <= end { return item }
            start = end
        }
        return nil
    }

    var particlesFrozen = false {
        didSet {
            guard particlesFrozen != oldValue else { return }
            let frozen = particlesFrozen || PieChartLayer.reduceMotion()
            for section in sections.values {
                if let box = section.particleBox { SpoilerDust.freeze(box, frozen) }
            }
        }
    }

    func click(at point: CGPoint) -> String? {
        let id = item(at: point)?.id
        hideTooltip()
        return id
    }

    func hover(_ point: CGPoint?) {
        let id = point.flatMap { item(at: $0)?.id }
        if id != hovered {
            hovered = id
            resimulateHover(at: convertTime(CACurrentMediaTime(), from: nil))
            if !isTicking { layoutSections(size: bounds.size, scale: max(1, contentsScale)) }
        }
        updateTooltip(animated: true)
    }

    final class Tooltip: CALayer {
        let material = LoomMaterial()
        let text = CALayer()
        var key: (LoomCoreTextBackend.Label, CGFloat, CGColor?, Bool)?

        override init() {
            super.init()
            delegate = LoomActionlessDelegate.shared
            text.delegate = LoomActionlessDelegate.shared
            cornerRadius = 10
            loomContinuousCorners = true
            masksToBounds = true
            anchorPoint = .zero
            text.anchorPoint = .zero
            addSublayer(material.root)
            addSublayer(text)
        }

        override init(layer: Any) {
            super.init(layer: layer)
        }

        required init?(coder: NSCoder) { nil }
    }

    private(set) var tooltip: Tooltip?
    private var leaving: Tooltip?

    func tooltipOrigin(_ id: String) -> CGPoint? {
        let size = bounds.size
        let side = min(size.width, size.height)
        let diagramRadius = side / 2 - model.strokeWidth - 8 - 5
        let fraction = CGFloat.pi / 4
        let offset = diagramRadius / 2 + diagramRadius / 2 * (1 - fraction) + 15
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let total = model.items.reduce(0) { $0 + CGFloat($1.count) }
        var start = PieChartLayer.initialAngle
        for item in model.items {
            let end = start + 2 * .pi * (CGFloat(item.count) / total)
            if item.id == id {
                let angle = (start + end) / 2
                let vector = CGPoint(x: cos(angle), y: sin(angle))
                return CGPoint(x: floor(vector.x * offset + center.x + vector.x * 5), y: floor(vector.y * offset + center.y + vector.y * 5))
            }
            start = end
        }
        return nil
    }

    private func updateTooltip(animated: Bool) {
        guard let id = hovered, let item = model.items.first(where: { $0.id == id }), let badge = item.badge, let point = tooltipOrigin(id) else {
            hideTooltip()
            return
        }
        let scale = max(1, contentsScale)
        let current: Tooltip
        if let t = tooltip {
            current = t
        } else {
            current = Tooltip()
            tooltip = current
            addSublayer(current)
            if animated {
                current.add(PieChartLayer.fade(from: 0, to: 1), forKey: "opacity")
            }
        }
        let tint = model.tooltipTint ?? CGColor(gray: 1, alpha: 0.8)
        let line = PieChartText.badgeLine(badge)
        let size = CGSize(width: line.labelSize.width + 16, height: line.labelSize.height + 10)
        if let k = current.key, k.0 == badge, k.1 == scale, k.2 == tint, k.3 == model.dark {
        } else {
            current.key = (badge, scale, tint, model.dark)
            current.text.contentsScale = scale
            current.text.bounds = CGRect(origin: .zero, size: line.labelSize)
            current.text.contents = PieChartText.image(line, size: line.labelSize, color: CGColor(gray: 0, alpha: 1), scale: scale, space: rasterSpace)
            if let material = LoomMaterialTemplates.material("window") {
                current.material.configure(key: LoomMaterialKey(material: material.rawValue, dark: model.dark), tint: tint)
            }
        }
        current.frame = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
        current.text.position = CGPoint(x: ((size.width - line.labelSize.width) / 2).rounded(), y: ((size.height - line.labelSize.height) / 2).rounded())
        current.material.layout(size: CGSize(width: size.width + 20, height: size.height + 10), radius: 0, curve: nil)
        if current.material.root.position != CGPoint(x: -10, y: -5) { current.material.root.position = CGPoint(x: -10, y: -5) }
    }

    private func hideTooltip() {
        guard let t = tooltip else { return }
        tooltip = nil
        leaving?.removeFromSuperlayer()
        leaving = t
        let from = t.presentation()?.opacity ?? t.opacity
        t.opacity = 0
        t.add(PieChartLayer.fade(from: from, to: 0), forKey: "opacity")
    }

    static func fade(from: Float, to: Float) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = to
        a.duration = 0.2
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return a
    }

    private func layoutSections(size: CGSize, scale: CGFloat, time: CFTimeInterval? = nil, force: Bool = false) {
        let center = CGPoint(x: 100, y: 100)
        let chartFrame = CGRect(x: size.width / 2 - 100, y: size.height / 2 - 100, width: 200, height: 200)
        let side = min(size.width, size.height)
        let innerRadius = side / 5
        let baseRadius = side / 2 - model.strokeWidth - 8
        var visibleCount = 0
        var total: CGFloat = 0
        for item in model.items {
            let c = shown(item)
            if c > 0 {
                visibleCount += 1
                total += CGFloat(c)
            }
        }
        var start = PieChartLayer.initialAngle
        let stroke = model.stroke ?? CGColor(gray: 1, alpha: 1)
        let labelColor = model.labelColor ?? CGColor(gray: 1, alpha: 1)
        let now = time ?? convertTime(CACurrentMediaTime(), from: nil)
        if hoverIds.count != model.items.count || !zip(hoverIds, model.items).allSatisfy({ $0.0 == $0.1.id }) { resimulateHover(at: now) }
        let frame = hoverFrame(at: now)
        shownHoverFrame = frame
        let n = hoverIds.count
        let fontFraction = min(CGFloat.pi / 4, 1)
        func radius(_ index: Int) -> CGFloat {
            var r = baseRadius
            if visibleCount > 1, index < n { r -= 5 * hoverRad[frame * n + index] }
            return max(innerRadius, r)
        }
        func paths(_ start: CGFloat, _ end: CGFloat, _ r: CGFloat) -> (CGPath, CGPath) {
            let path = CGMutablePath()
            path.addArc(center: center, radius: r, startAngle: start, endAngle: end, clockwise: false)
            path.addArc(center: center, radius: innerRadius, startAngle: end, endAngle: start, clockwise: true)
            path.closeSubpath()
            let strokePath = CGMutablePath()
            strokePath.move(to: center)
            strokePath.addArc(center: center, radius: r, startAngle: start, endAngle: end, clockwise: false)
            strokePath.closeSubpath()
            return (path, strokePath)
        }
        func label(_ middle: CGFloat, _ r: CGFloat) -> (CGFloat, CGPoint) {
            let fontSize = (4 + (r / 7 - 4) * fontFraction).rounded(.down)
            let diagramRadius = r - 5
            let offset = diagramRadius / 2 + diagramRadius / 2 * (1 - fontFraction) + 15
            return (fontSize, CGPoint(x: center.x + cos(middle) * offset, y: center.y + sin(middle) * offset))
        }
        if total > 0 {
            for (index, item) in model.items.enumerated() where shown(item) > 0 {
                let section: Section
                if let current = sections[item.id] {
                    section = current
                } else {
                    section = Section()
                    sections[item.id] = section
                    chart.addSublayer(section)
                }
                if section.frame != chartFrame { section.frame = chartFrame }
                let fraction = CGFloat(shown(item)) / total
                let end = start + 2 * .pi * fraction
                let middle = (start + end) / 2
                let r = radius(index)
                let key = Section.Key(start: start, end: end, radius: r, inner: innerRadius, strokeWidth: model.strokeWidth, color: item.color, stroke: stroke, scale: scale)
                if section.key == key, !force {
                    start = end
                    continue
                }
                if section.key != key {
                    section.key = key
                    let (path, strokePath) = paths(start, end, r)
                    section.update(color: item.color, size: chartFrame.size, path: path, strokePath: strokePath, strokeColor: stroke, strokeWidth: model.strokeWidth, scale: scale)
                }
                section.updateParticles(item.particle, imageScale: model.particleScale, frozen: particlesFrozen || PieChartLayer.reduceMotion())
                let (fontSize, labelCenter) = label(middle, r)
                let text = fraction >= 0.04 && fraction != 1 ? "\(Int(CGFloat(shown(item)) * 100 / total))%" : nil
                section.updateLabel(text, fontSize: fontSize, color: labelColor, center: labelCenter, scale: scale, space: rasterSpace)
                start = end
            }
        }
        if (total > 0 ? visibleCount : 0) != sections.count {
            let valid = Set(total > 0 ? model.items.filter { shown($0) > 0 }.map { $0.id } : [])
            for (id, s) in sections where !valid.contains(id) {
                s.removeFromSuperlayer()
                sections[id] = nil
            }
        }
    }

    private func layoutTotal(size: CGSize, scale: CGFloat) {
        let color = model.textColor ?? CGColor(gray: 0, alpha: 1)
        let limit = min(size.width, size.height) / 2.5
        let counter: CounterBox
        if let k = totalKey, k.0 == model.text, k.1 == limit, let current = totalBox {
            counter = current
        } else {
            counter = PieChartText.counterBox(model.text, limit: limit)
            totalKey = (model.text, limit)
            totalBox = counter
        }
        let s = counter.size
        let frame = CGRect(x: ((size.width - s.width) / 2).rounded(), y: ((size.height - s.height) / 2).rounded(), width: s.width, height: s.height)
        if total.frame != frame { total.frame = frame }
        if total.contentsScale != scale { total.contentsScale = scale }
        if total.rasterSpace !== rasterSpace { total.rasterSpace = rasterSpace }
        total.show(counter, color: color, inset: Insets(), align: .start, reversed: false)
    }
}

enum PieChartParticles {
    struct Life {
        var velocity: CGFloat
        var alpha: Float
        var scale: CGFloat
        var duration: CFTimeInterval { CFTimeInterval((110 - start) / velocity) }
        var start: CGFloat { 0.4 * 105 }
    }

    struct Track {
        var direction: CGPoint
        var cycle: [Life]
    }

    static let count = 24
    static let instances = 8
    static let lives = 8
    static let delay: CFTimeInterval = 0.37
    static let lead: CFTimeInterval = 997

    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
    }

    static let tracks: [Track] = {
        var g = Seeded(state: 0x5049_4543_4841_5254)
        return (0..<count / instances).map { i in
            let angle = CGFloat(i) / CGFloat(count) * .pi * 2
            let cycle = (0..<lives).map { _ in
                Life(velocity: CGFloat.random(in: 20.0 ..< 40.0, using: &g), alpha: Float(CGFloat.random(in: 0.1 ..< 0.4, using: &g)), scale: CGFloat.random(in: 0.5 ... 1.0, using: &g) * 0.22)
            }
            return Track(direction: CGPoint(x: cos(angle), y: sin(angle)), cycle: cycle)
        }
    }()

    static func point(_ track: Track, _ offset: CGFloat) -> NSValue {
        NSValue(point: CGPoint(x: 100 + track.direction.x * offset, y: 100 + track.direction.y * offset))
    }

    static func animate(_ layer: CALayer, _ track: Track, begin: CFTimeInterval) {
        guard let first = track.cycle.first else { return }
        layer.position = point(track, first.start).pointValue
        layer.opacity = first.alpha
        layer.transform = CATransform3DMakeScale(first.scale, first.scale, 1)
        let total = track.cycle.reduce(0) { $0 + $1.duration }
        var positions: [NSValue] = [], positionTimes: [NSNumber] = []
        var alphas: [NSNumber] = [], scales: [NSValue] = [], times: [NSNumber] = []
        var t: CFTimeInterval = 0
        for life in track.cycle {
            positions += [point(track, life.start), point(track, 110)]
            positionTimes += [NSNumber(value: t / total), NSNumber(value: (t + life.duration) / total)]
            alphas.append(NSNumber(value: life.alpha))
            scales.append(NSValue(caTransform3D: CATransform3DMakeScale(life.scale, life.scale, 1)))
            times.append(NSNumber(value: t / total))
            t += life.duration
        }
        times.append(1)
        let path = CAKeyframeAnimation(keyPath: "position")
        path.values = positions
        path.keyTimes = positionTimes
        let alpha = CAKeyframeAnimation(keyPath: "opacity")
        alpha.values = alphas
        alpha.keyTimes = times
        alpha.calculationMode = .discrete
        let scale = CAKeyframeAnimation(keyPath: "transform")
        scale.values = scales
        scale.keyTimes = times
        scale.calculationMode = .discrete
        for (key, a) in [("cycle", path), ("alpha", alpha), ("scale", scale)] as [(String, CAKeyframeAnimation)] {
            a.duration = total
            a.beginTime = begin
            a.repeatCount = .infinity
            layer.add(a, forKey: key)
        }
    }
}

enum PieChartText {
    struct Line {
        let box: TextBox
        let labelSize: CGSize
    }

    struct Counter {
        let cells: [(box: TextBox, x: CGFloat)]
        let size: CGSize
    }

    private static let baseFont = Style().font
    private static var fonts: [CGFloat: LoomFont] = [:]
    private static var digitWidths: [CGFloat: CGFloat] = [:]

    static func font(_ size: CGFloat) -> LoomFont {
        if let f = fonts[size] { return f }
        let f: LoomFont
        if let rounded = LoomFont.boldSystemFont(ofSize: size).loomRounded(size: size) {
            f = rounded
        } else {
            f = LoomFont.named(".SFCompactRounded-Semibold", size: size) ?? .systemFont(ofSize: size, weight: .heavy)
        }
        if fonts.count > 64 { fonts.removeAll() }
        fonts[size] = f
        return f
    }

    static func metrics(_ font: LoomFont) -> (lineHeight: CGFloat, spacing: CGFloat) {
        let lh = floor(CTFontGetAscent(font) + CTFontGetDescent(font))
        return (lh, floor(lh * 0.12))
    }

    static func box(_ text: String, size: CGFloat, align: Align, width: CGFloat = .greatestFiniteMagnitude) -> TextBox {
        let font = font(size)
        let (lh, spacing) = metrics(font)
        var line = LoomCoreTextBackend.line(text, font: font, fromContext: true)
        var w = LoomTypesetter.lineWidth(line)
        var truncated = false
        if w > width {
            let token = LoomCoreTextBackend.line("\u{2026}", font: font, fromContext: true)
            line = CTLineCreateTruncatedLine(line, Double(max(0, width)), .end, token) ?? token
            w = min(width, LoomTypesetter.lineWidth(line))
            truncated = true
        }
        let free = ceil(w) - w
        let x = align == .center ? free / 2 : 0
        var spec = baseFont
        spec.size = size
        let key = TextKey(text: text, font: spec, lineLimit: 1, align: align, strike: false, underline: false)
        let b = TextBox(key: key, width: width, lines: [line], origins: [CGPoint(x: x, y: floor(lh - spacing * 2))], size: CGSize(width: ceil(w), height: lh))
        b.string = text as NSString
        b.lineHeight = lh
        b.truncated = truncated
        return b
    }

    static func badge(_ v: Value, theme: LoomTheme) -> LoomCoreTextBackend.Label? {
        if case .string = v { return .init(spans: .list([.record(["text": v])]), theme: theme) }
        return .init(spans: v, theme: theme)
    }

    static func badgeLine(_ string: LoomCoreTextBackend.Label) -> Line {
        let font = string.firstFont ?? LoomFont.systemFont(ofSize: 13)
        let lh = floor(CTFontGetAscent(font) + CTFontGetDescent(font))
        let spacing = floor(lh * 0.12)
        let line = string.line
        let w = LoomTypesetter.lineWidth(line)
        var spec = baseFont
        spec.size = font.pointSize
        let key = TextKey(text: string.string, font: spec, lineLimit: 0, align: .start, strike: false, underline: false)
        let b = TextBox(key: key, width: .greatestFiniteMagnitude, lines: [line], origins: [CGPoint(x: 0, y: floor(lh - spacing * 2))], size: CGSize(width: ceil(w), height: lh))
        b.string = string.string as NSString
        b.lineHeight = lh
        return Line(box: b, labelSize: CGSize(width: ceil(w), height: lh + spacing))
    }

    static func line(_ text: String, size: CGFloat) -> Line {
        let b = box(text, size: size, align: .start)
        let spacing = metrics(font(size)).spacing
        return Line(box: b, labelSize: CGSize(width: b.size.width, height: ceil(b.size.height + spacing)))
    }

    static func digitWidth(_ size: CGFloat) -> CGFloat {
        if let w = digitWidths[size] { return w }
        let font = font(size)
        var width: CGFloat = 0
        for digit in 0...9 {
            let line = LoomCoreTextBackend.line("\(digit)", font: font)
            width = max(width, ceil(LoomTypesetter.lineWidth(line)))
        }
        if digitWidths.count > 64 { digitWidths.removeAll() }
        digitWidths[size] = width
        return width
    }

    static func measure(_ text: String, size: CGFloat, width: CGFloat) -> Counter {
        let font = font(size)
        let (lh, spacing) = metrics(font)
        let numSize = digitWidth(size)
        var cells: [(box: TextBox, x: CGFloat)] = []
        var remaining = width
        var x: CGFloat = 0
        var total: CGFloat = 0
        for ch in text {
            let s = String(ch)
            let b = box(s, size: size, align: .center, width: remaining)
            let isDigit = Int(s) != nil
            var w = b.size.width
            if isDigit { w = max(w, numSize) }
            remaining -= max(w, 4) - 2
            cells.append((b, x))
            if s == " " {
                x += 4
                total += 4
            } else {
                x += b.size.width
                total += w
            }
        }
        return Counter(cells: cells, size: CGSize(width: total, height: text.isEmpty ? 0 : lh + spacing))
    }

    static func counterBox(_ text: String, limit: CGFloat) -> CounterBox {
        let c = counter(text, limit: limit)
        let size = c.cells.first.map { $0.box.key.font.size ?? 15 } ?? 15
        let font = font(size)
        let segments = c.cells.map { CounterBox.Segment(text: String($0.box.string), numeric: Int(String($0.box.string)) != nil) }
        let advances = c.cells.map { String($0.box.string) == " " ? 4 : $0.box.size.width }
        let baseline = c.cells.first?.box.origins.first?.y ?? 0
        var spec = baseFont
        spec.size = size
        let key = CounterBox.Key(text: text, font: spec, count: text)
        return CounterBox(key: key, segments: segments, boxes: c.cells.map { $0.box }, offsets: c.cells.map { $0.x }, advances: advances, size: c.size, baseline: baseline, mid: baseline - font.capHeight / 2, morphHeight: font.ascender - font.descender)
    }

    static func counter(_ text: String, limit: CGFloat) -> Counter {
        var size: CGFloat = 15
        var value = measure(text, size: size, width: .greatestFiniteMagnitude)
        while value.size.width > limit && size > 1 {
            size -= 1
            value = measure(text, size: size, width: size < 6 ? limit - 4 : .greatestFiniteMagnitude)
        }
        return value
    }

    private struct LabelKey: Hashable {
        let text: String
        let size: CGFloat
        let color: CGColor
        let scale: CGFloat
        let space: CGColorSpace
    }

    private static var labels: [LabelKey: (image: CGImage?, size: CGSize)] = [:]

    static func labelImage(_ text: String, size: CGFloat, color: CGColor, scale: CGFloat, space: CGColorSpace) -> (image: CGImage?, size: CGSize) {
        let key = LabelKey(text: text, size: size, color: color, scale: scale, space: space)
        if let hit = labels[key] { return hit }
        let l = line(text, size: size)
        let made = (image(l, size: l.labelSize, color: color, scale: scale, space: space), l.labelSize)
        if labels.count >= 256 { labels.removeAll(keepingCapacity: true) }
        labels[key] = made
        return made
    }

    static func image(_ line: Line, size: CGSize, color: CGColor, scale: CGFloat, space: CGColorSpace) -> CGImage? {
        render(size: size, scale: scale, space: space) { ctx in
            line.box.draw(in: ctx, color: color, height: line.box.size.height)
        }
    }

    private static func render(size: CGSize, scale: CGFloat, space: CGColorSpace, _ draw: (CGContext) -> Void) -> CGImage? {
        let w = Int(ceil(size.width * scale)), h = Int(ceil(size.height * scale))
        guard w > 0, h > 0, w <= LoomRuntimeLimits.bitmapSide, h <= LoomRuntimeLimits.bitmapSide, let bitmap = LoomBitmap(width: w, height: h, space: space) else { return nil }
        let ctx = bitmap.context
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        draw(ctx)
        return bitmap.makeImage()
    }
}
