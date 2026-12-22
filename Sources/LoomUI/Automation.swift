import AppKit
import LoomCore

extension LoomView {
    @_spi(LoomTools) public func tap(_ element: Element, at local: CGPoint? = nil) {
        activate(element, at: local)
    }

    @_spi(LoomTools) public func findTappable(_ query: String) -> Element? {
        let q = query.lowercased()
        let matches = elements(where: { $0.style.id == query || (!$0.style.secure && $0.style.secretField.isEmpty && !$0.style.text.isEmpty && $0.style.text.lowercased().contains(q)) }, limit: 64)
        for m in matches {
            var e: Element? = m
            while let x = e {
                if isInteractive(x) { return x }
                e = x.parent
            }
            var found: Element?
            func visit(_ e: Element) {
                guard found == nil else { return }
                if isInteractive(e) { found = e; return }
                e.children.forEach(visit)
            }
            visit(m)
            if let f = found { return f }
        }
        return nil
    }

    @_spi(LoomTools) public func inspectionRows() -> [[String: Any]] {
        var rows = agentTree(limit: 5001, details: true, tokens: 64000, analysis: true)
        if rows.count == 5001 { rows.removeLast(); rows[4999]["more"] = true }
        return rows
    }

    @_spi(LoomTools) public func agentTree(limit: Int, details: Bool = false, element: String? = nil, question: String? = nil, tokens: Int = 8000, analysis: Bool = false) -> [[String: Any]] {
        var out: [[String: Any]] = []
        let redactor = runtime.redactor()
        var remaining = analysis ? 8 << 20 : min(64000, max(256, tokens)) * 3
        var found = false
        func visit(_ e: Element, _ depth: Int, _ path: String, _ inside: Bool) {
            guard out.count < limit, remaining > 0, details || !e.style.hidden else { return }
            let selected = inside || (!found && (element == e.style.id || element == path))
            if selected { found = true }
            let shown = selected && !e.kind.isTransparent
            if shown {
                let f = drawnFrameInRoot(e)
                func clamp(_ v: CGFloat) -> Int { v.isFinite ? Int(max(-1_000_000, min(1_000_000, v))) : 0 }
                var item: [String: Any] = ["kind": "\(e.kind)", "depth": depth, "frame": [clamp(f.minX), clamp(f.minY), clamp(f.width), clamp(f.height)]]
                if e.style.secure || !e.style.secretField.isEmpty || !e.style.secretText.isEmpty {
                    item["secure"] = true
                    if !e.style.text.isEmpty { item["text"] = LoomRuntime.redacted }
                } else {
                    if !e.style.text.isEmpty { item["text"] = redactor.text(e.style.text) }
                    if e.style.binding != nil || e.kind == .toggle { item["value"] = e.style.value }
                }
                if !e.style.id.isEmpty { item["id"] = e.style.id }
                if isInteractive(e) { item["tappable"] = true }
                if details {
                    inspect(e, frame: f, path: path, question: question, item: &item)
                    if let label = item["text"] as? String { item["text"] = String(label.prefix(256)) }
                    guard let data = try? JSONSerialization.data(withJSONObject: item) else { return }
                    remaining -= data.count + 1
                    if remaining < 0 {
                        if !out.isEmpty { out[out.count - 1]["more"] = true }
                        return
                    }
                }
                out.append(item)
                if question != nil { return }
            }
            for (index, c) in e.children.enumerated() where e.hostsChosenAlternative(c) {
                if found && !selected || remaining <= 0 || out.count >= limit { break }
                visit(c, shown ? depth + 1 : depth, details ? path + ".\(index)" : "", selected)
            }
        }
        visit(runtime.root, 0, "@0", element == nil)
        return out
    }

    @_spi(LoomTools) public static func withSoftwareSnapshot<T>(_ body: () throws -> T) rethrows -> T {
        let glassTemplates = LoomGlassTemplates.available
        let glassCache = LoomGlassTemplates.cache
        let segmentsLens = LoomSegmentsLens.enabled
        let pieReduceMotion = PieChartLayer.reduceMotion
        let samples = LoomSampledKeyframes.enabled
        let metalStills = LoomMetalGlass.stills
        LoomMetalGlass.stills = true
        LoomSampledKeyframes.enabled = false
        LoomGlassTemplates.available = false
        LoomGlassTemplates.cache = [:]
        LoomSegmentsLens.enabled = { false }
        PieChartLayer.reduceMotion = { true }
        defer {
            LoomGlassTemplates.available = glassTemplates
            LoomGlassTemplates.cache = glassCache
            LoomSegmentsLens.enabled = segmentsLens
            PieChartLayer.reduceMotion = pieReduceMotion
            LoomSampledKeyframes.enabled = samples
            LoomMetalGlass.stills = metalStills
        }
        return try body()
    }

    @_spi(LoomTools) public func snapshotPNG(scale: CGFloat, drawsNativeControls: Bool = false) -> Data? {
        snapshotImage(scale: scale, drawsNativeControls: drawsNativeControls).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    @_spi(LoomTools) @discardableResult public func glassSegmentsPointer(id: String, phase: Int, x: CGFloat, y: CGFloat) -> Int? {
        var found: Element?
        runtime.root.forEachDescendant { if found == nil, $0.style.id == id { found = $0 } }
        guard let l = found?.renderObject as? SegmentsLayer, let native = l.native else { return nil }
        let cs = native.layout.controlSize
        let p = CGPoint(x: x + ((l.bounds.width - cs.width) / 2).rounded(), y: y + ((l.bounds.height - cs.height) / 2).rounded())
        switch phase {
        case 0: l.press(at: p)
        case 1: l.drag(to: p)
        case 3: l.hover(at: p)
        case 4: l.hover(at: nil)
        default: return l.release(at: p)?.index
        }
        return nil
    }

    @_spi(LoomTools) @discardableResult public func glassSegmentsSelect(id: String, index: Int, animated: Bool) -> Bool {
        var found: Element?
        runtime.root.forEachDescendant { if found == nil, $0.style.id == id { found = $0 } }
        guard let l = found?.renderObject as? SegmentsLayer, let native = l.native else { return false }
        native.select(index, animated: animated)
        return true
    }

    @_spi(LoomTools) public func metalGlassFrame(force: Bool = true) -> (seconds: Double, drawn: Int) {
        if force {
            for g in renderer.metalGlass.groups.values { g.dirty = true }
            for c in renderer.metalGlass.controls.values { c.dirty = true }
        }
        let t = CACurrentMediaTime()
        let drawn = renderer.drawMetalGlass(still: false)
        return (CACurrentMediaTime() - t, drawn)
    }

    @_spi(LoomTools) public var metalGlassStats: [String: Double] {
        let b = renderer.metalGlass
        var capture = 0.0, gpu = 0.0, copied = 0.0
        for g in b.groups.values {
            capture += g.lastCaptureSeconds
            gpu += g.lastGPUSeconds
            copied += Double(g.lastCopiedLayers)
        }
        for c in b.controls.values { gpu += c.lastGPUSeconds }
        return ["groups": Double(b.groups.count), "shared": Double(b.groups.values.filter { $0.contentKey != nil }.count), "controls": Double(b.controls.count), "captureSeconds": capture, "gpuSeconds": gpu,
                "copiedLayers": copied, "passes": Double(b.passes), "watching": b.stopFrames == nil ? 0 : 1, "busy": b.busy ? 1 : 0, "idleFrames": Double(b.idleFrames)]
    }

    @_spi(LoomTools) public func snapshotImage(scale: CGFloat, drawsNativeControls: Bool = false, space: CGColorSpace = LoomRasterSpace.sRGB) -> CGImage? {
        let size = bounds.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0, scale.isFinite, scale > 0 else { return nil }
        let scale = min(scale, 8192 / size.width, 8192 / size.height, (16_777_216 / (size.width * size.height)).squareRoot())
        let width = (size.width * scale).rounded(.down)
        let height = (size.height * scale).rounded(.down)
        guard (1...8192).contains(width), (1...8192).contains(height), width * height <= 16_777_216 else { return nil }
        let w = Int(width), h = Int(height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(theme.color(nil, default: "background"))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        if content.isGeometryFlipped == false && isFlipped {
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        CATransaction.flush()
        if !renderer.metalGlass.isEmpty {
            renderer.drawMetalGlass(still: true)
            CATransaction.flush()
        }
        if LoomMetalGlass.enabled {
            LoomMetalLens.drawAll()
            CATransaction.flush()
        }
        belowView?.content.render(in: ctx)
        let reordered = LoomView.orderSublayersByZPosition(content)
        content.render(in: ctx)
        if !reordered.isEmpty {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (layer, sublayers) in reordered { layer.sublayers = sublayers }
            CATransaction.commit()
        }
        var raisedViews: [NSView] = []
        if let raisedView { raisedViews.append(raisedView) }
        for container in mediaContainers.values where container.superview === self {
            if let raised = container.document.raised, raised.superview === container.document { raisedViews.append(raised) }
        }
        for v in scrollRaisedViews.values {
            if let container = v.superview?.superview, container.superview === self { raisedViews.append(v) }
        }
        if drawsNativeControls { drawNativeControls(in: ctx, scale: scale) { view in !raisedViews.contains { view.isDescendant(of: $0) } } }
        if let raisedView {
            raisedView.content.render(in: ctx)
            if drawsNativeControls { drawNativeControls(in: ctx, scale: scale) { $0.isDescendant(of: raisedView) } }
        }
        for container in mediaContainers.values where container.superview === self {
            guard let raised = container.document.raised, raised.superview === container.document else { continue }
            let origin = CGPoint(x: container.frame.minX + container.document.frame.minX, y: container.frame.minY + container.document.frame.minY)
            ctx.saveGState()
            ctx.clip(to: container.frame)
            ctx.translateBy(x: origin.x, y: origin.y)
            raised.content.render(in: ctx)
            ctx.restoreGState()
            if drawsNativeControls { drawNativeControls(in: ctx, scale: scale) { $0.isDescendant(of: raised) } }
        }
        for v in scrollRaisedViews.values {
            guard let container = v.superview?.superview, container.superview === self else { continue }
            let origin = v.convert(CGPoint.zero, to: self)
            ctx.saveGState()
            ctx.clip(to: container.frame)
            ctx.translateBy(x: origin.x, y: origin.y)
            v.content.render(in: ctx)
            ctx.restoreGState()
            if drawsNativeControls { drawNativeControls(in: ctx, scale: scale) { $0.isDescendant(of: v) } }
        }
        return ctx.makeImage()
    }

    static func orderSublayersByZPosition(_ root: CALayer) -> [(CALayer, [CALayer])] {
        var changed: [(CALayer, [CALayer])] = []
        func visit(_ layer: CALayer) {
            guard let sublayers = layer.sublayers else { return }
            sublayers.forEach(visit)
            guard sublayers.contains(where: { $0.zPosition != 0 }) else { return }
            let ordered = sublayers.enumerated().sorted { a, b in
                a.element.zPosition != b.element.zPosition ? a.element.zPosition < b.element.zPosition : a.offset < b.offset
            }.map(\.element)
            guard ordered != sublayers else { return }
            changed.append((layer, sublayers))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.sublayers = ordered
            CATransaction.commit()
        }
        visit(root)
        return changed
    }

    private func drawNativeControls(in ctx: CGContext, scale: CGFloat, where included: (NSView) -> Bool) {
        let flippedSpace = content.isGeometryFlipped == false && isFlipped
        var seen = Set<ObjectIdentifier>()
        let views = natives.values.map(\.view) + fields.values.map { $0 as NSView }
        for view in views where included(view) && seen.insert(ObjectIdentifier(view)).inserted {
            guard !view.isHiddenOrHasHiddenAncestor, view.alphaValue > 0, view.isDescendant(of: self), view.bounds.width > 0, view.bounds.height > 0 else { continue }
            let visible = view.visibleRect
            guard !visible.isEmpty, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((view.bounds.width * scale).rounded(.up)),
                                                               pixelsHigh: Int((view.bounds.height * scale).rounded(.up)), bitsPerSample: 8, samplesPerPixel: 4,
                                                               hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)
            else { continue }
            rep.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let image = rep.cgImage else { continue }
            let frame = view.convert(view.bounds, to: self)
            let clip = view.convert(visible, to: self)
            ctx.saveGState()
            ctx.clip(to: clip)
            ctx.setAlpha(view.alphaValue)
            if flippedSpace == view.isFlipped {
                ctx.translateBy(x: frame.minX, y: frame.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(image, in: CGRect(origin: .zero, size: frame.size))
            } else {
                ctx.draw(image, in: frame)
            }
            ctx.restoreGState()
        }
    }
}


extension LoomView {
    @_spi(LoomTools) public func automationVisible(_ element: Element) -> Bool {
        var frame = drawnFrameInRoot(element).intersection(bounds)
        var ancestor: Element? = element
        while let current = ancestor {
            if current.style.hidden || current.style.opacity <= 0 { return false }
            if current !== element && (current.kind.isScroll || current.style.clip) {
                frame = frame.intersection(drawnFrameInRoot(current))
            }
            ancestor = current.parent
        }
        return !frame.isNull && !frame.isEmpty
    }

    @_spi(LoomTools) public func automationHiddenReason(_ element: Element) -> String? {
        guard !automationVisible(element) else { return nil }
        var ancestor: Element? = element
        while let current = ancestor {
            if current.style.hidden || current.style.opacity <= 0 {
                let name = current === element ? "it is" : (current.style.id.isEmpty ? "a view around it is" : "#\(current.style.id) around it is")
                return "\(name) hidden or fully transparent"
            }
            ancestor = current.parent
        }
        let frame = drawnFrameInRoot(element)
        func describe(_ r: CGRect) -> String { "x \(Int(r.minX)), y \(Int(r.minY)), \(Int(r.width))×\(Int(r.height))" }
        if frame.isEmpty { return "it has no size (\(describe(frame)))" }
        if frame.intersection(bounds).isEmpty {
            return "it is outside the \(Int(bounds.width))×\(Int(bounds.height)) viewport (\(describe(frame))); scroll to it with scroll(…) or set width and height in the mock file"
        }
        ancestor = element.parent
        while let current = ancestor {
            if current.kind.isScroll || current.style.clip, frame.intersection(drawnFrameInRoot(current)).isEmpty {
                let name = current.style.id.isEmpty ? (current.kind.isScroll ? "its scroll view" : "a clipping view around it") : "#\(current.style.id)"
                return "it is clipped by \(name) (\(describe(frame))); scroll to it with scroll(…, id:)"
            }
            ancestor = current.parent
        }
        return "it is not visible (\(describe(frame)))"
    }

    @_spi(LoomTools) public func automationSelect(_ element: Element, index: Int) -> Bool {
        guard element.kind == .segments, !element.style.disabled else { return false }
        pickSegment(element, index, changed: index != Int(element.style.value))
        return true
    }

    @_spi(LoomTools) public func automationMove(_ element: Element, to index: Int) -> String? {
        guard reorder == nil else { return "a drag is in progress" }
        guard let (forEach, row) = reorderItem(containing: element) else { return "neither it nor a row around it is in a loop with .onMove { … }" }
        guard let from = reorderIndex(forEach, row) else { return "its row is not realised; scroll(…) to it first" }
        guard let range = moveRange(forEach, around: from) else { return "its row cannot move (.moveDisabled)" }
        guard range.contains(index) else { return "index \(index) is outside \(range.lowerBound)…\(range.upperBound), where its row can move" }
        guard index != from else { return nil }
        guard runtime.moveRow(forEach, from: from, to: index) else { return "the loop refused the move" }
        updateForReorder(animation: 0, curve: nil)
        runtime.performMove(forEach, from: from, to: index)
        return nil
    }

    @_spi(LoomTools) public func automationPinShift(_ element: Element) -> CGFloat {
        var shift: CGFloat = 0
        var child = element
        var parent = element.parent
        while let x = parent {
            if let pin = x.pinnedRow, pin.row === child { shift += pin.dy }
            child = x
            parent = x.parent
        }
        return shift
    }

    @_spi(LoomTools) public func automationTapProblem(_ element: Element) -> String? {
        if let hidden = automationHiddenReason(element) { return hidden }
        if element.style.disabled && element.kind == .button { return nil }
        guard isInteractive(element) || element.style.disabled else {
            return "it does not respond to taps; give it .onTap { … }, or tap the Button, Toggle or other control itself"
        }
        return nil
    }

    @_spi(LoomTools) public func developerTapTarget(at point: CGPoint) -> Element? {
        hit(runtime.root, point) { !($0.style.id.isEmpty || $0.style.secure) && self.isInteractive($0) }?.0
    }

    @_spi(LoomTools) public func automationTap(_ element: Element, at local: CGPoint? = nil) -> Bool {
        guard automationVisible(element) else { return false }
        if element.style.disabled && element.kind == .button { return true }
        guard isInteractive(element) else { return element.style.disabled }
        tap(element, at: local)
        return true
    }

    @_spi(LoomTools) public func automationType(_ input: String, into element: Element) -> Bool {
        if !element.style.secretField.isEmpty { return automationTypeSecret(input, into: element) }
        guard automationVisible(element), !element.style.disabled,
              element.kind == .textField || element.kind == .searchField,
              element.style.binding != nil || element.style.onChange != nil else { return false }
        let value = Value.string(element.style.text + input)
        if element.style.binding != nil {
            runtime.writeBinding(element, value)
        } else if let action = element.style.onChange {
            runtime.perform(action: action, on: element, arguments: [value])
        }
        return true
    }

    @_spi(LoomTools) public func automationKey(_ name: String) -> Bool {
        let keys: [String: (UInt16, String)] = [
            "tab": (48, "\t"), "space": (49, " "), "return": (36, "\r"), "enter": (76, "\r"),
            "escape": (53, "\u{1b}"), "left": (123, "\u{f702}"), "right": (124, "\u{f703}"),
            "down": (125, "\u{f701}"), "up": (126, "\u{f700}"), "delete": (51, "\u{7f}"),
            "pageup": (116, "\u{f72c}"), "pagedown": (121, "\u{f72d}"), "home": (115, "\u{f729}"), "end": (119, "\u{f72b}"),
            "forwarddelete": (117, "\u{f728}")
        ]
        let letters = Array("asdfhgzxcv_bqweryt123465_97_80_ou_ip_lj_k____nm")
        let parts = name.lowercased().split(separator: "+").map(String.init)
        guard let key = parts.last, let (code, text) = keys[key] ?? (key.count == 1 && key != "_" ? letters.firstIndex(of: Character(key)).map { (UInt16($0), key) } : nil) else { return false }
        let modifiers: [String: NSEvent.ModifierFlags] = ["shift": .shift, "cmd": .command, "ctrl": .control, "option": .option]
        var flags: NSEvent.ModifierFlags = []
        for part in parts.dropLast() {
            guard let flag = modifiers[part] else { return false }
            flags.insert(flag)
        }
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                          windowNumber: window?.windowNumber ?? 0, context: nil, characters: text,
                                          charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { return false }
        keyDown(with: event)
        return true
    }

    @_spi(LoomTools) public func automationLayerCounts() -> (layers: Int, flat: Int) {
        func count(_ layer: CALayer) -> (Int, Int) {
            (layer.sublayers ?? []).reduce((1, layer is FlatLayer ? 1 : 0)) { sum, layer in
                let child = count(layer)
                return (sum.0 + child.0, sum.1 + child.1)
            }
        }
        return count(content)
    }
}
