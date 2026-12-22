import AppKit
import LoomCore

public enum LoomTabGroup {
    public static var lensEnabled: () -> Bool = { !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    public static var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    public static var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    public static var eventTime: () -> TimeInterval = { NSApp.currentEvent?.timestamp ?? now() }
    static let settleDuration: TimeInterval = 0.22
    static let holdDuration: TimeInterval = 0.25
    static let selectionDuration: TimeInterval = 0.4
    static let restingBlurRadius: CGFloat = 16
    private static var installed = false

    public static func install() {
        guard !installed else { return }
        installed = true
        LoomPlugins.register { view, document in
            LoomTabGroupPlugin.applies(to: document) ? LoomTabGroupPlugin(view: view, document: document) : nil
        }
    }
}

struct LoomTabGroupLayout {
    static let innerInset: CGFloat = 4

    let itemFrames: [CGRect]
    let rightToLeft: Bool
    private let leadingFrames: [CGRect]
    private let width: CGFloat

    init(size: CGSize, count: Int, scale: CGFloat, rightToLeft: Bool = false) {
        let inner = max(0, size.width - Self.innerInset * 2)
        let frames = (0 ..< max(0, count)).map { index in
            let left = loomFloorPixels(Self.innerInset + inner * CGFloat(index) / CGFloat(count), scale: scale)
            let right = loomFloorPixels(Self.innerInset + inner * CGFloat(index + 1) / CGFloat(count), scale: scale)
            return CGRect(x: left, y: Self.innerInset, width: right - left, height: max(0, size.height - Self.innerInset * 2))
        }
        leadingFrames = frames
        width = size.width
        self.rightToLeft = rightToLeft
        itemFrames = rightToLeft ? frames.map { CGRect(x: size.width - $0.maxX, y: $0.minY, width: $0.width, height: $0.height) } : frames
    }

    var forward: CGFloat { rightToLeft ? -1 : 1 }

    func index(at point: CGPoint) -> Int? {
        itemFrames.indices.min(by: { abs(itemFrames[$0].midX - point.x) < abs(itemFrames[$1].midX - point.x) })
    }

    func position(at x: CGFloat) -> CGFloat {
        let x = rightToLeft ? width - x : x
        for index in 0 ..< max(0, leadingFrames.count - 1) where x < leadingFrames[index + 1].midX {
            let distance = leadingFrames[index + 1].midX - leadingFrames[index].midX
            return CGFloat(index) + min(1, max(0, (x - leadingFrames[index].midX) / max(1, distance)))
        }
        return CGFloat(max(0, leadingFrames.count - 1))
    }

    func selectionFrame(at position: CGFloat, lifted: Bool, nativeLens: Bool) -> CGRect {
        guard !itemFrames.isEmpty else { return .zero }
        let position = min(CGFloat(itemFrames.count - 1), max(0, position))
        let lower = Int(position.rounded(.down))
        let upper = min(lower + 1, itemFrames.count - 1)
        let progress = position - CGFloat(lower)
        let first = itemFrames[lower]
        let second = itemFrames[upper]
        let frame = CGRect(x: first.minX + (second.minX - first.minX) * progress, y: first.minY, width: first.width + (second.width - first.width) * progress, height: first.height)
        return lifted ? frame.insetBy(dx: nativeLens ? -10 : -8, dy: -8) : frame
    }

}

enum LoomTabGroupTransition: Equatable {
    case immediate
    case spring(TimeInterval)
    case easeOut(TimeInterval)

    var lens: LoomLensAnimation {
        switch self {
        case .immediate: return .immediate
        case let .spring(d): return .spring(duration: d)
        case let .easeOut(d): return .animated(duration: d, timingFunction: .easeOut)
        }
    }

    var duration: TimeInterval {
        switch self {
        case .immediate: return 0
        case let .spring(d), let .easeOut(d): return d
        }
    }
}

final class LoomTabGroupPlugin: LoomViewPlugin {
    struct Gesture {
        let start: CGPoint
        let center: CGFloat
        let sourceIndex: Int
        let pressedAt: TimeInterval
        let heldPosition: CGFloat?
        var reordersTabs = false
        var position: CGFloat
        var destination: Int
        var isDragging = false
    }

    static func applies(to document: Document) -> Bool {
        !(document.meta["tabGroup"]?.asString ?? "").isEmpty
    }

    weak var view: LoomView?
    let groupId: String
    let stateName: String
    private let elasticSelection: Bool
    private weak var elasticElement: Element?
    private weak var elasticLayer: LoomLayer?
    private(set) weak var group: Element?
    private weak var itemsContainer: Element?
    private(set) var items: [Element] = []
    private(set) var selectedIndex = 0
    private(set) var allowsReordering = false
    private(set) var gesture: Gesture?
    private(set) var previewIndex: Int?
    private var offsets: [ObjectIdentifier: CGFloat] = [:]
    private var scales: [ObjectIdentifier: CGFloat] = [:]
    private var restingCenters: [ObjectIdentifier: CGFloat] = [:]
    private var restingScale: CGFloat = 0
    private var size: CGSize = .zero
    private var itemKeys: [ObjectIdentifier] = []
    private var itemIDs: [String] = []
    let host = LoomLensLayers.plain()
    let pill = LoomLensLayers.plain()
    let liftedPlate = LoomLensLayers.plain()
    private(set) var lens: LoomLensLayers?
    private var requestedLensMode: Bool?
    private var pickupLens: LoomLensLayers?
    private var pickupPlate: CALayer?
    private weak var pickupItem: Element?
    private var pickupCleanup: DispatchWorkItem?
    private var escapeMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var displayObserver: NSObjectProtocol?
    private var cursorPushed = false
    private var tint: CGColor?
    private var isDark = false

    init(view: LoomView, document: Document) {
        self.view = view
        groupId = document.meta["tabGroup"]?.asString ?? ""
        stateName = document.meta["tabGroupState"]?.asString ?? "tabGroup"
        elasticSelection = document.meta["tabGroupElasticSelection"] == .bool(true)
        pill.masksToBounds = true
        pill.loomContinuousCorners = true
        liftedPlate.opacity = 0
        liftedPlate.loomContinuousCorners = true
        liftedPlate.borderWidth = 0.5
        liftedPlate.shadowOpacity = 0.2
        liftedPlate.shadowRadius = 10
        liftedPlate.shadowOffset = CGSize(width: 0, height: 2)
        liftedPlate.shadowColor = CGColor(gray: 0, alpha: 1)
        host.addSublayer(pill)
        host.addSublayer(liftedPlate)
        displayObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.cancelSelection(animated: false)
            self?.updateSelection(animated: false)
        }
    }

    deinit {
        pickupCleanup?.cancel()
        if cursorPushed { NSCursor.pop() }
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        if let displayObserver { NSWorkspace.shared.notificationCenter.removeObserver(displayObserver) }
    }

    var needs: LoomPluginNeeds { [.transforms] }

    var count: Int { items.count }

    private var scale: CGFloat { view?.window?.loomRasterScale ?? 2 }

    private var layout: LoomTabGroupLayout { LoomTabGroupLayout(size: size, count: items.count, scale: scale, rightToLeft: view?.layoutEngine.rightToLeft == true) }

    private var reduceMotion: Bool { LoomTabGroup.reduceMotion() }

    private var reorderTransition: LoomTabGroupTransition {
        reduceMotion ? .immediate : .easeOut(LoomTabGroup.settleDuration)
    }

    private var reorderGesture: Gesture? {
        guard let gesture, gesture.reordersTabs, gesture.isDragging else { return nil }
        return gesture
    }

    private var selectionGesture: Gesture? {
        gesture.flatMap { $0.reordersTabs ? nil : $0 }
    }

    var selectionFrame: CGRect { lens?.currentFrame ?? pill.frame }

    var isLifted: Bool { selectionGesture != nil && !reduceMotion }

    func transform(for element: Element) -> CATransform3D? {
        let id = ObjectIdentifier(element)
        let dx = offsets[id] ?? 0
        let s = scales[id] ?? 1
        guard dx != 0 || s != 1 else { return nil }
        var t = CATransform3DMakeTranslation(dx, 0, 0)
        if s != 1 { t = CATransform3DScale(t, s, s, 1) }
        return t
    }

    func didRender(_ view: LoomView) {
        sync(view)
    }

    func detach(_ view: LoomView) {
        finishGesture()
        clearPickup()
        lens?.reset()
        lens?.root.removeFromSuperlayer()
        lens = nil
        requestedLensMode = nil
        host.removeFromSuperlayer()
        offsets.removeAll()
        scales.removeAll()
    }

    private func element(_ id: String, in root: Element) -> Element? {
        var found: Element?
        root.forEachDescendant { e in
            if found == nil, e.style.id == id { found = e }
        }
        return found
    }

    private func state() -> (selected: Int, reorder: Bool, hidden: Bool) {
        let v = view?.runtime.value(of: stateName) ?? .null
        let selected = LoomSurfaceValues.field(v, "selected")?.asInt ?? 0
        let reorder = LoomSurfaceValues.field(v, "reorder")?.isTruthy ?? false
        let hidden = LoomSurfaceValues.field(v, "hidden")?.isTruthy ?? false
        return (selected, reorder, hidden)
    }

    func sync(_ view: LoomView) {
        guard let root = view.runtime.root as Element? else { return }
        guard let group = element(groupId, in: root), !group.style.hidden else {
            if self.group != nil || !items.isEmpty || elasticLayer != nil {
                cancelSelection(animated: false)
                items = []
                itemKeys = []
                itemIDs = []
                self.group = nil
                host.removeFromSuperlayer()
                lens?.reset()
            }
            return
        }
        if group.style.disabled || view.isBusy(group) { cancelSelection(animated: false) }
        let groupChanged = self.group !== group
        let container = element(groupId + ".items", in: group) ?? group
        itemsContainer = container
        var found: [Element] = []
        let prefix = groupId + ".item."
        container.forEachDescendant { e in
            if e.style.id.hasPrefix(prefix), !found.contains(where: { e.isDescendant(of: $0) }) { found.append(e) }
        }
        let keys = found.map(ObjectIdentifier.init)
        let ids = found.map(\.style.id)
        let st = state()
        let selectedChanged = st.selected != selectedIndex
        let groupFrame = view.absoluteFrame(group)
        let sizeChanged = groupFrame.size != size
        let membershipChanged = Set(keys) != Set(itemKeys)
        if st.hidden || sizeChanged || membershipChanged || groupChanged || (elasticSelection && !allowsReordering && (selectedChanged || keys != itemKeys || ids != itemIDs)) {
            cancelSelection(animated: false)
        }
        if reorderAllowedChanged(st.reorder) {
            cancelSelection(animated: false)
        }
        self.group = group
        items = found
        itemKeys = keys
        itemIDs = ids
        size = groupFrame.size
        if membershipChanged || sizeChanged {
            offsets = offsets.filter { keys.contains($0.key) }
            scales = scales.filter { keys.contains($0.key) }
            restingCenters = restingCenters.filter { keys.contains($0.key) }
        }
        attachHost(view, container: container)
        updateTheme(view)
        selectedIndex = max(0, min(items.count - 1, st.selected))
        if st.hidden { return }
        if updateLensMode() || membershipChanged || sizeChanged {
            updateItemFrames(transition: .immediate)
            updateSelection(animated: false)
            return
        }
        if gesture == nil, pickupItem == nil, restingLayoutMoved() {
            updateItemFrames(transition: .immediate)
        }
        if selectedChanged && gesture == nil {
            updateSelection(animated: true)
        } else {
            let reordering = reorderGesture != nil || pickupItem != nil
            updateLens(transition: reordering ? reorderTransition : .immediate)
        }
    }

    private func reorderAllowedChanged(_ allows: Bool) -> Bool {
        guard allows != allowsReordering else { return false }
        allowsReordering = allows
        return true
    }

    private func attachHost(_ view: LoomView, container: Element) {
        guard let containerLayer = container.renderObject as? CALayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if container === group {
            if host.superlayer !== containerLayer || containerLayer.sublayers?.first !== host {
                containerLayer.insertSublayer(host, at: 0)
            }
            host.frame = containerLayer.bounds
        } else if let parent = containerLayer.superlayer {
            if host.superlayer !== parent || parent.sublayers.flatMap({ $0.firstIndex(of: host) }).map({ $0 + 1 }) != parent.sublayers?.firstIndex(of: containerLayer) {
                parent.insertSublayer(host, below: containerLayer)
            }
            host.frame = containerLayer.frame
            host.bounds = CGRect(origin: .zero, size: containerLayer.bounds.size)
        }
        lens?.layoutHost(host.bounds)
        CATransaction.commit()
    }

    private func updateTheme(_ view: LoomView) {
        let theme = view.theme
        let text = theme.color(.token("text"), default: "text")
        isDark = theme.isDark
        let next = text.copy(alpha: isDark ? 0.12 : 0.08) ?? text
        guard tint != next else { return }
        tint = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pill.backgroundColor = next
        liftedPlate.backgroundColor = theme.color(.token("card"), default: "card").copy(alpha: 0.85)
        liftedPlate.borderColor = text.copy(alpha: 0.1)
        pickupPlate?.backgroundColor = liftedPlate.backgroundColor
        pickupPlate?.borderColor = liftedPlate.borderColor
        CATransaction.commit()
    }

    private func layer(_ e: Element) -> CALayer? { e.renderObject as? CALayer }

    private func restFrame(_ e: Element) -> CGRect {
        guard let view, let group else { return e.frame }
        let g = view.absoluteFrame(group)
        let f = view.absoluteFrame(e)
        let base = hostOrigin()
        return f.offsetBy(dx: -g.minX - base.x, dy: -g.minY - base.y)
    }

    private func hostOrigin() -> CGPoint {
        guard let view, let group, let container = itemsContainer, container !== group else { return .zero }
        let g = view.absoluteFrame(group)
        let c = view.absoluteFrame(container)
        return CGPoint(x: c.minX - g.minX, y: c.minY - g.minY)
    }

    private func displayedOffset(_ e: Element) -> CGFloat {
        let id = ObjectIdentifier(e)
        guard let l = layer(e), l.animation(forKey: "loom.tabGroup.transform") != nil, let shown = l.presentation()?.transform else { return offsets[id] ?? 0 }
        return shown.m41 - e.style.offsetX * shown.m11
    }

    private func displayedCenter(_ index: Int) -> CGFloat {
        let e = items[index]
        return restFrame(e).midX + hostOrigin().x + displayedOffset(e)
    }

    private func set(_ e: Element, offset: CGFloat?, scale: CGFloat?, transition: LoomTabGroupTransition, fromCenter: CGFloat? = nil) {
        guard let view else { return }
        let id = ObjectIdentifier(e)
        let nextOffset = offset ?? offsets[id] ?? 0
        let nextScale = scale ?? scales[id] ?? 1
        guard fromCenter != nil || nextOffset != (offsets[id] ?? 0) || nextScale != (scales[id] ?? 1) else { return }
        let l = layer(e)
        let previous = l.flatMap { layer -> CATransform3D? in
            guard fromCenter == nil else { return nil }
            if layer.animation(forKey: "loom.tabGroup.transform") != nil, let shown = layer.presentation() {
                return shown.transform
            }
            return layer.transform
        }
        offsets[id] = nextOffset == 0 ? nil : nextOffset
        scales[id] = nextScale == 1 ? nil : nextScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.refreshTransform(e)
        CATransaction.commit()
        guard let l else { return }
        var from = previous ?? l.transform
        if let fromCenter {
            from.m41 += fromCenter - l.convert(l.bounds, to: host).midX
        }
        l.removeAnimation(forKey: "loom.tabGroup.transform")
        guard !CATransform3DEqualToTransform(from, l.transform) else { return }
        switch transition {
        case .immediate:
            break
        case let .spring(d):
            l.add(SegmentsLayer.spring("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: l.transform), duration: d), forKey: "loom.tabGroup.transform")
        case let .easeOut(d):
            let a = CABasicAnimation(keyPath: "transform")
            a.fromValue = NSValue(caTransform3D: from)
            a.toValue = NSValue(caTransform3D: l.transform)
            a.duration = d
            a.timingFunction = CAMediaTimingFunction(name: .easeOut)
            a.isRemovedOnCompletion = true
            l.add(a, forKey: "loom.tabGroup.transform")
        }
    }

    private func updateItemFrames(transition: LoomTabGroupTransition, from centers: [String: CGFloat] = [:]) {
        let scale = self.scale
        let layout = self.layout
        guard layout.itemFrames.count == items.count else { return }
        let drag = reorderGesture
        let base = hostOrigin().x
        for (index, e) in items.enumerated() {
            let isDragged = index == drag?.sourceIndex
            var slot = index
            if let drag, !isDragged {
                if drag.sourceIndex < index && index <= drag.destination {
                    slot -= 1
                } else if drag.destination <= index && index < drag.sourceIndex {
                    slot += 1
                }
            }
            var mid = layout.itemFrames[slot].midX
            let heldPosition = index == gesture?.sourceIndex ? gesture?.heldPosition : nil
            if let position = isDragged ? drag?.position : heldPosition {
                mid = layout.selectionFrame(at: position, lifted: false, nativeLens: false).midX
            }
            let restFrame = self.restFrame(e)
            let rest = restFrame.midX + base
            restingCenters[ObjectIdentifier(e)] = restFrame.midX
            let resting = !isDragged && heldPosition == nil
            let target = resting ? loomFloorPixels(mid - restFrame.width / 2, scale: scale) + restFrame.width / 2 : mid
            set(e, offset: target - rest, scale: nil, transition: isDragged ? .immediate : transition, fromCenter: centers[e.style.id])
            if isDragged { updatePickupFrame() }
        }
        restingScale = scale
    }

    private func restingLayoutMoved() -> Bool {
        scale != restingScale || items.contains { restingCenters[ObjectIdentifier($0)] != restFrame($0).midX }
    }

    private func itemIndex(at point: CGPoint) -> Int? {
        guard !items.isEmpty else { return nil }
        if allowsReordering {
            return items.indices.min { abs(displayedCenter($0) - point.x) < abs(displayedCenter($1) - point.x) }
        }
        return layout.index(at: point)
    }

    func local(_ p: CGPoint) -> CGPoint? {
        guard let view, let group else { return nil }
        let g = view.absoluteFrame(group)
        return CGPoint(x: p.x - g.minX, y: p.y - g.minY)
    }

    func hits(_ p: CGPoint) -> Bool {
        guard let group, !group.style.disabled, view?.isBusy(group) != true, let local = local(p), !state().hidden, !items.isEmpty else { return false }
        let bounds = CGRect(origin: .zero, size: size)
        return CGPath(roundedRect: bounds, cornerWidth: min(size.width, size.height) / 2, cornerHeight: min(size.width, size.height) / 2, transform: nil).contains(local)
    }

    func mouseDown(_ view: LoomView, at point: CGPoint, event: NSEvent) -> Bool {
        guard hits(point), let local = local(point) else { return false }
        beginSelection(at: local, timestamp: event.timestamp)
        return gesture != nil
    }

    func mouseDragged(_ view: LoomView, at point: CGPoint) -> Bool {
        guard gesture != nil, let local = local(point) else { return false }
        updateSelection(at: local, timestamp: LoomTabGroup.eventTime())
        return true
    }

    func mouseUp(_ view: LoomView, at point: CGPoint) -> Bool {
        guard gesture != nil, let local = local(point) else { return false }
        endSelection(at: local)
        return true
    }

    func beginSelection(at point: CGPoint, timestamp: TimeInterval) {
        _ = updateLensMode()
        guard !state().hidden, let index = itemIndex(at: point) else { return }
        finishGesture()
        clearPickup()
        let layout = self.layout
        let center = allowsReordering ? displayedCenter(index) : layout.itemFrames[index].midX
        let restCenter = restFrame(items[index]).midX + hostOrigin().x + (offsets[ObjectIdentifier(items[index])] ?? 0)
        let heldPosition = center == restCenter ? nil : layout.position(at: center)
        gesture = Gesture(start: point, center: center, sourceIndex: index, pressedAt: timestamp, heldPosition: heldPosition, position: CGFloat(index), destination: index)
        if heldPosition != nil {
            set(items[index], offset: center - restFrame(items[index]).midX - hostOrigin().x, scale: nil, transition: .immediate)
        }
        if let window = view?.window {
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.gesture != nil, event.window === self.view?.window, event.keyCode == 53 else { return event }
                self.cancelSelection(animated: true)
                return nil
            }
            resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                self?.cancelSelection(animated: true)
            }
        }
        updateSelection(animated: true)
        if gesture != nil, elasticSelection, !allowsReordering, !reduceMotion, let group, let layer = group.renderObject as? LoomLayer {
            elasticElement = group
            elasticLayer = layer
            updateElasticSelection(stretch: .zero, spring: .liftOn)
        }
    }

    private func updateElasticSelection(stretch: CGPoint, spring: LoomSpring? = nil) {
        guard let element = elasticElement, let layer = elasticLayer, layer.owner === element, element.renderObject === layer else { return }
        let press = LoomGlassTouch.transform(size: size, tracking: true, stretch: stretch)
        LoomGlassTouch.apply(layer, press, spring: spring)
        view?.followGlassPress(element, press: press, spring: spring)
    }

    private func resetElasticSelection(animated: Bool = false) {
        guard let element = elasticElement, let layer = elasticLayer, layer.owner === element, element.renderObject === layer else {
            if let element = elasticElement { view?.followGlassPress(element, press: nil, spring: nil) }
            elasticElement = nil
            elasticLayer = nil
            return
        }
        let spring: LoomSpring? = animated && layer.pressTransform != nil ? .liftOff : nil
        LoomGlassTouch.apply(layer, nil, spring: spring)
        view?.followGlassPress(element, press: nil, spring: spring)
        if !animated {
            elasticElement = nil
            elasticLayer = nil
        }
    }

    func updateSelection(at point: CGPoint, timestamp: TimeInterval, updatesFrames: Bool = true) {
        guard var gesture else { return }
        if elasticSelection, !allowsReordering {
            if reduceMotion {
                resetElasticSelection()
            } else {
                updateElasticSelection(stretch: CGPoint(x: point.x - gesture.start.x, y: point.y - gesture.start.y))
            }
        }
        let delta = point.x - gesture.start.x
        guard gesture.isDragging || abs(delta) >= 3 else {
            if elasticSelection, !allowsReordering { updateLens(transition: .immediate) }
            return
        }
        let startedDragging = !gesture.isDragging
        if startedDragging {
            gesture.reordersTabs = allowsReordering && items.count > 1 && timestamp > gesture.pressedAt + LoomTabGroup.holdDuration
        }
        let layout = self.layout
        let x = gesture.center + delta
        let position = layout.position(at: x)
        if gesture.reordersTabs {
            let direction: CGFloat = position >= CGFloat(gesture.destination) ? 1 : -1
            let destination = Int(layout.position(at: x - direction * layout.forward * 4).rounded())
            if CGFloat(destination - gesture.destination) * direction > 0 {
                gesture.destination = destination
            }
        }
        let changed = gesture.position != position
        gesture.position = position
        gesture.isDragging = true
        self.gesture = gesture
        if gesture.reordersTabs {
            guard updatesFrames else { return }
            if startedDragging {
                if !cursorPushed {
                    NSCursor.closedHand.push()
                    cursorPushed = true
                }
                updateSelection(animated: false)
                startPickup(for: items[gesture.sourceIndex])
            }
            updateItemFrames(transition: reorderTransition)
            updateLens(transition: gesture.sourceIndex == selectedIndex ? .immediate : reorderTransition)
        } else if changed || (elasticSelection && !allowsReordering) {
            updateSelection(animated: false)
        }
    }

    func endSelection(at point: CGPoint) {
        guard let gesture else { return }
        if gesture.reordersTabs {
            endReorder(at: point)
            return
        }
        if gesture.isDragging {
            updateSelection(at: point, timestamp: LoomTabGroup.now())
        }
        let index = max(0, min(items.count - 1, Int((self.gesture ?? gesture).position.rounded())))
        finishGesture(transition: reorderTransition)
        if index == selectedIndex {
            updateSelection(animated: true, emitsPreview: false)
            emit("tabRepeat", [.int(index)])
        } else {
            selectedIndex = index
            updateSelection(animated: true, emitsPreview: false)
            emit("tabSelect", [.int(index), .bool(gesture.isDragging)])
        }
        emitPreview(animated: true)
    }

    private func endReorder(at point: CGPoint) {
        guard CGRect(origin: .zero, size: size).insetBy(dx: -16, dy: -20).contains(point) else {
            cancelSelection()
            return
        }
        let presentedHost = host.presentation()
        var shown: [String: CGFloat] = [:]
        for e in items {
            guard let l = layer(e) else { continue }
            if let presented = l.presentation(), let presentedHost {
                shown[e.style.id] = presented.convert(presented.bounds, to: presentedHost).midX
            } else {
                shown[e.style.id] = l.convert(l.bounds, to: host).midX
            }
        }
        updateSelection(at: point, timestamp: LoomTabGroup.now(), updatesFrames: false)
        guard let drag = reorderGesture else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let source = drag.sourceIndex
        let destination = drag.destination
        let draggedId = items[source].style.id
        let transition = reorderTransition
        if source != destination {
            var order = Array(items.indices)
            order.insert(order.remove(at: source), at: destination)
            selectedIndex = order.firstIndex(of: selectedIndex) ?? selectedIndex
        }
        finishGesture(transition: transition, updateFrames: false)
        if source != destination {
            emit("tabReorder", [.int(source), .int(destination)])
            if let pickupItem, let dragged = items.first(where: { $0.style.id == draggedId }), pickupItem !== dragged {
                layer(pickupItem)?.zPosition = 0
                layer(dragged)?.zPosition = 1
                self.pickupItem = dragged
            }
        }
        updateItemFrames(transition: transition, from: shown)
        updateLens(transition: transition)
    }

    func cancelSelection(animated: Bool = true) {
        guard let gesture else {
            if !animated { resetElasticSelection() }
            if !animated, pickupItem != nil || pickupLens != nil || pickupPlate != nil {
                clearPickup()
                updateLens(transition: .immediate)
            }
            return
        }
        let transition = animated ? reorderTransition : .immediate
        finishGesture(transition: transition)
        if gesture.reordersTabs {
            updateLens(transition: transition)
        } else {
            updateSelection(animated: animated)
        }
    }

    private func finishGesture(transition: LoomTabGroupTransition = .immediate, updateFrames: Bool = true) {
        let previous = gesture
        gesture = nil
        resetElasticSelection(animated: transition.duration > 0 && previous != nil && !allowsReordering && !reduceMotion)
        if let previous {
            if updateFrames, previous.reordersTabs || previous.heldPosition != nil {
                updateItemFrames(transition: transition)
            }
            if previous.reordersTabs {
                if cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
                settlePickup(transition: transition)
            }
        }
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }

    private func emit(_ name: String, _ args: [Value]) {
        _ = view?.handle(name, args)
    }

    private var currentPreview: Int? {
        selectionGesture.map { max(0, min(items.count - 1, Int($0.position.rounded()))) }
    }

    private func emitPreview(animated: Bool) {
        let preview = currentPreview
        guard preview != previewIndex else { return }
        previewIndex = preview
        emit("tabPreview", [.int(preview ?? -1), .bool(animated)])
    }

    func updateSelection(animated: Bool, emitsPreview: Bool = true) {
        let modeChanged = updateLensMode()
        let reduceMotion = self.reduceMotion
        let animated = animated && !reduceMotion && !modeChanged
        let selectionGesture = self.selectionGesture
        let shownIndex = currentPreview ?? selectedIndex
        for (index, e) in items.enumerated() {
            let selected = index == shownIndex
            let s: CGFloat = lens == nil && selectionGesture != nil && selected && !reduceMotion ? 1.15 : 1
            set(e, offset: nil, scale: s, transition: animated ? .spring(LoomTabGroup.selectionDuration) : .immediate)
        }
        updateLens(transition: animated ? .spring(LoomTabGroup.selectionDuration) : .immediate)
        if emitsPreview { emitPreview(animated: animated) }
    }

    private func updateLens(transition: LoomTabGroupTransition) {
        guard group != nil else { return }
        let hidesResting = reorderGesture != nil && !reduceMotion
        pill.isHidden = items.isEmpty
        let position = selectionGesture?.position ?? CGFloat(selectedIndex)
        let lifted = selectionGesture != nil && !reduceMotion
        var frame: CGRect
        if reorderGesture != nil, items.indices.contains(selectedIndex) {
            let e = items[selectedIndex]
            let rest = restFrame(e)
            let slotWidth = layout.itemFrames.indices.contains(selectedIndex) ? layout.itemFrames[selectedIndex].width : rest.width
            let mid = rest.midX + (offsets[ObjectIdentifier(e)] ?? 0)
            frame = CGRect(x: mid - slotWidth / 2, y: rest.minY, width: slotWidth, height: rest.height)
        } else {
            frame = layout.selectionFrame(at: position, lifted: lifted, nativeLens: lens != nil)
            frame = frame.offsetBy(dx: -hostOrigin().x, dy: -hostOrigin().y)
        }
        if elasticSelection, !allowsReordering, lifted, let transform = elasticLayer?.pressTransform {
            frame = frame.offsetBy(dx: transform.m41 / max(0.001, transform.m11) / 3, dy: transform.m42 / max(0.001, transform.m22) / 3)
        }
        if let lens {
            let sources: [LoomLensSource] = reorderGesture != nil || pickupItem != nil ? [] : items.compactMap { e in
                guard let l = layer(e), l.animation(forKey: "loom.tabGroup.transform") == nil else { return nil }
                let f = l.convert(l.bounds, to: host)
                return LoomLensSource(layer: l, frame: f, bounds: l.bounds, magnificationCenter: CGPoint(x: f.midX, y: f.midY))
            }
            lens.layoutHost(host.bounds)
            lens.update(lensFrame: frame, progress: lifted ? 1 : 0, backingScale: scale, animation: transition.lens, restingBlurRadius: LoomTabGroup.restingBlurRadius, restingTint: tint, sources: sources)
            fade(lens.root, to: hidesResting ? 0 : 1, transition: transition)
            pill.opacity = 0
            liftedPlate.opacity = 0
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pill.cornerRadius = frame.height / 2
        move(pill, to: frame, transition: transition)
        liftedPlate.cornerRadius = frame.height / 2
        move(liftedPlate, to: frame, transition: transition)
        CATransaction.commit()
        fade(pill, to: hidesResting ? 0 : 1, transition: transition)
        fade(liftedPlate, to: lifted ? 1 : 0, transition: transition)
    }

    private func fade(_ l: CALayer, to opacity: Float, transition: LoomTabGroupTransition) {
        guard l.opacity != opacity else { return }
        let from = l.animation(forKey: "opacity") != nil ? (l.presentation()?.opacity ?? l.opacity) : l.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.opacity = opacity
        CATransaction.commit()
        l.removeAnimation(forKey: "opacity")
        guard transition.duration > 0 else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = from
        a.toValue = opacity
        a.duration = transition.duration
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        l.add(a, forKey: "opacity")
    }

    private func move(_ l: CALayer, to frame: CGRect, transition: LoomTabGroupTransition) {
        guard l.position != frame.origin || l.bounds.size != frame.size else { return }
        let presented = l.presentation()
        let fromPosition = l.animation(forKey: "position") != nil ? (presented?.position ?? l.position) : l.position
        let fromBounds = l.animation(forKey: "bounds") != nil ? (presented?.bounds ?? l.bounds) : l.bounds
        l.position = frame.origin
        l.bounds = CGRect(origin: .zero, size: frame.size)
        l.removeAnimation(forKey: "position")
        l.removeAnimation(forKey: "bounds")
        guard transition.duration > 0 else { return }
        if fromPosition != frame.origin {
            l.add(animation("position", from: NSValue(point: fromPosition), to: NSValue(point: frame.origin), transition), forKey: "position")
        }
        if fromBounds.size != frame.size {
            l.add(animation("bounds", from: NSValue(rect: CGRect(origin: .zero, size: fromBounds.size)), to: NSValue(rect: l.bounds), transition), forKey: "bounds")
        }
    }

    private func animation(_ key: String, from: Any, to: Any, _ transition: LoomTabGroupTransition) -> CAAnimation {
        if case let .spring(d) = transition { return SegmentsLayer.spring(key, from: from, to: to, duration: d) }
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from
        a.toValue = to
        a.duration = transition.duration
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return a
    }

    @discardableResult
    func updateLensMode() -> Bool {
        let enabled = LoomLensLayers.available && LoomTabGroup.lensEnabled()
        guard requestedLensMode != enabled else { return false }
        requestedLensMode = enabled
        finishGesture()
        clearPickup()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let lens {
            lens.reset()
            lens.root.removeFromSuperlayer()
            self.lens = nil
        }
        if enabled, let lens = LoomLensLayers.make() {
            self.lens = lens
            host.addSublayer(lens.root)
            lens.layoutHost(host.bounds)
        }
        CATransaction.commit()
        for e in items { set(e, offset: nil, scale: 1, transition: .immediate) }
        return true
    }

    private func pickupFrame(for e: Element) -> CGRect? {
        guard let l = layer(e) else { return nil }
        let f = l.convert(l.bounds, to: host)
        return lens != nil ? f.insetBy(dx: -10, dy: -8) : f.insetBy(dx: -8, dy: -8)
    }

    private func startPickup(for e: Element) {
        guard !reduceMotion else { return }
        clearPickup()
        pickupItem = e
        layer(e)?.zPosition = 1
        guard let frame = pickupFrame(for: e) else { return }
        if lens != nil, let glass = LoomLensLayers.make() {
            pickupLens = glass
            host.addSublayer(glass.root)
            glass.layoutHost(host.bounds)
            glass.update(lensFrame: frame, progress: 1, backingScale: scale, animation: .immediate, restingBlurRadius: 0, restingTint: nil, sources: [])
        } else {
            let plate = LoomLensLayers.plain()
            plate.frame = frame
            plate.cornerRadius = 28
            plate.loomContinuousCorners = true
            plate.backgroundColor = liftedPlate.backgroundColor
            plate.borderColor = liftedPlate.borderColor
            plate.borderWidth = liftedPlate.borderWidth
            plate.shadowColor = liftedPlate.shadowColor
            plate.shadowOpacity = liftedPlate.shadowOpacity
            plate.shadowRadius = liftedPlate.shadowRadius
            plate.shadowOffset = liftedPlate.shadowOffset
            pickupPlate = plate
            host.addSublayer(plate)
        }
    }

    private func updatePickupFrame() {
        guard let e = pickupItem, let frame = pickupFrame(for: e) else { return }
        if let pickupLens {
            pickupLens.update(lensFrame: frame, progress: 1, backingScale: scale, animation: .immediate, restingBlurRadius: 0, restingTint: nil, sources: [])
        }
        if let pickupPlate {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            pickupPlate.frame = frame
            CATransaction.commit()
        }
    }

    private func settlePickup(transition: LoomTabGroupTransition) {
        guard pickupLens != nil || pickupPlate != nil, transition.duration > 0 else {
            clearPickup()
            return
        }
        if let pickupLens, let frame = pickupLens.currentFrame {
            pickupLens.update(lensFrame: frame.insetBy(dx: 10, dy: 8), progress: 0, backingScale: scale, animation: transition.lens, restingBlurRadius: 0, restingTint: nil, sources: [])
        }
        if let pickupPlate { fade(pickupPlate, to: 0, transition: transition) }
        let cleanup = DispatchWorkItem { [weak self] in self?.clearPickup() }
        pickupCleanup = cleanup
        DispatchQueue.main.asyncAfter(deadline: .now() + transition.duration, execute: cleanup)
    }

    private func clearPickup() {
        pickupCleanup?.cancel()
        pickupCleanup = nil
        pickupLens?.reset()
        pickupLens?.root.removeFromSuperlayer()
        pickupLens = nil
        pickupPlate?.removeFromSuperlayer()
        pickupPlate = nil
        if let e = pickupItem { layer(e)?.zPosition = 0 }
        pickupItem = nil
    }
}

extension Element {
    var hasSegmentsDescendant: Bool {
        children.contains { $0.kind == .segments || $0.hasSegmentsDescendant }
    }

    func isDescendant(of ancestor: Element) -> Bool {
        var p = parent
        while let x = p {
            if x === ancestor { return true }
            p = x.parent
        }
        return false
    }
}

extension LoomView {
    func tabGroupChildren(of group: Element, parent: LoomAccessibilityElement) -> [Any] {
        var out: [Any] = []
        var live: [ObjectIdentifier: LoomAccessibilityElement] = [:]
        let pagers = runtime.hasPagers
        func visit(_ e: Element) {
            if e.style.hidden || e.style.accessibilityRole == "none" { return }
            if e.kind == .segments, let layer = e.renderObject as? SegmentsLayer {
                out.append(contentsOf: layer.accessibilityItems(view: self, element: e, parent: parent))
                return
            }
            if accessibilityRole(for: e) != nil {
                let id = ObjectIdentifier(e)
                let ax: LoomAccessibilityElement
                if let cached = parent.tabChildren[id], cached.element === e {
                    ax = cached
                } else {
                    ax = LoomAccessibilityElement()
                    ax.view = self
                    ax.element = e
                    ax.setAccessibilityParent(parent)
                }
                live[id] = ax
                out.append(ax)
                return
            }
            if pagers, e.isPager {
                for page in e.layoutChildren where page.rendered { visit(page) }
                return
            }
            for c in e.children where e.hostsChosenAlternative(c) { visit(c) }
        }
        for c in group.children where group.hostsChosenAlternative(c) { visit(c) }
        parent.tabChildren = live
        return out
    }
}
