#if (DEBUG || LOOM_BENCH) && os(macOS)
import AppKit

func gpuiRoundedPath(_ path: CGPath) -> (CGRect, CGFloat)? {
    let rect = path.boundingBoxOfPath
    guard !rect.isEmpty else { return nil }
    if path == CGPath(rect: rect, transform: nil) { return (rect, 0) }
    guard path.currentPoint == CGPoint(x: rect.maxX, y: rect.midY),
          let corner = GPUIMirrorResources.commands(path).first(where: { $0.verb == .cubic }) else { return nil }
    let radius = rect.maxX - corner.third.x
    guard radius > 0, path == CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil) else { return nil }
    return (rect, radius)
}

private func material(_ layer: CALayer) -> (base: CGColor, tint: CGColor?, flat: CGColor) {
    var node = layer.superlayer
    var backdrop: CGColor?
    while let ancestor = node {
        let theme = ((ancestor.delegate as AnyObject?) as? LoomView)?.theme ?? (ancestor as? LoomLayerHostRootLayer)?.host?.renderer.theme
        if let background = theme?.colors["background"] {
            backdrop = background
            break
        }
        if backdrop == nil, ancestor.backgroundColor?.alpha == 1 { backdrop = ancestor.backgroundColor }
        node = ancestor.superlayer
    }
    if #available(macOS 11, *), backdrop == nil, let effect = layer.delegate as? NSVisualEffectView {
        effect.effectiveAppearance.performAsCurrentDrawingAppearance {
            backdrop = NSColor.windowBackgroundColor.cgColor
        }
    }
    let base = backdrop ?? NSColor.windowBackgroundColor.cgColor
    var tint = layer.backgroundColor
    let surface = (layer.superlayer as? LoomLayer)?.surface
    if let slot = surface?.hostedGlass, slot.layer === layer, let spec = slot.spec {
        tint = spec.customTint ? spec.tint?.copy(alpha: spec.tintAlpha) : spec.tint
    }
    if let glass = surface?.glass, glass.root === layer,
       let rgba = glass.key?.tint, rgba.count == 4 {
        tint = CGColor(colorSpace: LoomRasterSpace.sRGB, components: rgba)
    }
    guard let tint, tint.alpha > 0, let fg = tint.converted(to: LoomRasterSpace.sRGB, intent: .defaultIntent, options: nil)?.components,
          let bg = base.converted(to: LoomRasterSpace.sRGB, intent: .defaultIntent, options: nil)?.components,
          fg.count == 4, bg.count == 4 else {
        let flat = base.copy(alpha: 1) ?? base
        return (flat, nil, flat)
    }
    let components = (0..<3).map { bg[$0] + (fg[$0] - bg[$0]) * fg[3] }
    return (base, tint, CGColor(colorSpace: LoomRasterSpace.sRGB, components: components + [1]) ?? base)
}

private func isDark(_ appearance: NSAppearance) -> Bool {
    guard #available(macOS 10.14, *) else { return false }
    return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
}

private func look(_ layer: CALayer, base: CGColor) -> (GPUIGlassLook, isLinear: Bool)? {
    if let filters = layer.backgroundFilters, !filters.isEmpty {
        var look = GPUIGlassLook()
        for case let filter as CIFilter in filters {
            func value(_ key: String) -> Float { (filter.value(forKey: key) as? NSNumber)?.floatValue ?? 0 }
            if filter.name == "CIGaussianBlur" { look.blur = value(kCIInputRadiusKey) }
            if filter.name == "CIColorControls" {
                look.chroma = value(kCIInputSaturationKey)
                look.level = value(kCIInputBrightnessKey)
            }
        }
        return (look, true)
    }
    if let visual = layer.delegate as? NSVisualEffectView {
        return visual.blendingMode == .withinWindow ? (isDark(visual.effectiveAppearance) ? .darkVisual : .lightVisual, false) : nil
    }
    if #available(macOS 26.0, *), let glass = layer.delegate as? NSGlassEffectView {
        return (isDark(glass.effectiveAppearance) ? .darkGlass : .lightGlass, false)
    }
    var dark = Renderer.lightness(base) < 0.5
    let surface = (layer.superlayer as? LoomLayer)?.surface
    if let glass = surface?.glass, glass.root === layer {
        dark = glass.key?.dark ?? dark
    } else if let slot = surface?.hostedGlass, slot.layer === layer, let spec = slot.spec {
        if let appearance = spec.appearance { dark = appearance == "dark" }
        if spec.forceBlur { return (dark ? .darkVisual : .lightVisual, false) }
    }
    if #available(macOS 26.0, *) { return (dark ? .darkGlass : .lightGlass, false) }
    return (dark ? .darkVisual : .lightVisual, false)
}

private func eased(_ value: Double, by function: CAMediaTimingFunction?) -> Double {
    guard let function else { return value }
    var a: [Float] = [0, 0], b: [Float] = [0, 0]
    function.getControlPoint(at: 1, values: &a)
    function.getControlPoint(at: 2, values: &b)
    return LoomResidualCurve.bezier(value, Double(a[0]), Double(a[1]), Double(b[0]), Double(b[1]))
}

private func replicaValue(_ animation: CAPropertyAnimation, at time: Double) -> Any? {
    let duration = animation.duration
    guard duration > 0, animation.beginTime != 0 else { return nil }
    var t = (time - animation.beginTime) * Double(animation.speed) + animation.timeOffset
    let cycle = animation.autoreverses ? 2 * duration : duration
    let total = animation.repeatDuration > 0 ? animation.repeatDuration : cycle * Double(max(1, animation.repeatCount))
    if t < 0 {
        guard animation.fillMode == .backwards || animation.fillMode == .both else { return nil }
        t = 0
    }
    if t >= total {
        guard animation.fillMode == .forwards || animation.fillMode == .both else { return nil }
        t = animation.autoreverses ? 0 : duration
    } else {
        t = t.truncatingRemainder(dividingBy: cycle)
        if t > duration { t = cycle - t }
    }
    var fraction = eased(t / duration, by: animation.timingFunction)
    let a: Any?, b: Any?
    if let basic = animation as? CABasicAnimation {
        a = basic.fromValue
        b = basic.toValue
        if let spring = basic as? CASpringAnimation { fraction = LoomResidualCurve.spring(spring, t) }
    } else if let frames = animation as? CAKeyframeAnimation, let values = frames.values, !values.isEmpty {
        let times = frames.keyTimes
        let discrete = frames.calculationMode == .discrete
        func location(_ i: Int) -> Double {
            if let times, times.indices.contains(i) { return times[i].doubleValue }
            return Double(i) / Double(max(1, values.count - (discrete ? 0 : 1)))
        }
        var index = 0
        while index + 1 < values.count && location(index + 1) <= fraction { index += 1 }
        if discrete || index + 1 == values.count { return values[index] }
        a = values[index]
        b = values[index + 1]
        let span = location(index + 1) - location(index)
        fraction = span > 0 ? max(0, (fraction - location(index)) / span) : 1
        if let curves = frames.timingFunctions, curves.indices.contains(index) {
            fraction = eased(fraction, by: curves[index])
        }
    } else { return nil }
    guard let start = a as? NSNumber, let end = b as? NSNumber else { return nil }
    return NSNumber(value: start.doubleValue + fraction * (end.doubleValue - start.doubleValue))
}

private func replicaSample(_ layer: CALayer, time: Double, delay: Double) -> CALayer? {
    guard let keys = layer.animationKeys(), !keys.isEmpty else { return nil }
    if delay == 0, !keys.contains(where: { key in
        guard let animation = layer.animation(forKey: key) as? CAPropertyAnimation, animation.beginTime != 0 else { return false }
        switch animation.keyPath {
        case "strokeStart", "strokeEnd", "lineWidth", "lineDashPhase": return true
        default: return false
        }
    }) { return nil }
    let base = layer.presentation() ?? layer
    let sample: CALayer
    if let shape = base as? CAShapeLayer {
        let copy = CAShapeLayer()
        copy.path = shape.path
        copy.fillColor = shape.fillColor
        copy.fillRule = shape.fillRule
        copy.strokeColor = shape.strokeColor
        copy.lineWidth = shape.lineWidth
        copy.lineCap = shape.lineCap
        copy.lineJoin = shape.lineJoin
        copy.miterLimit = shape.miterLimit
        copy.lineDashPattern = shape.lineDashPattern
        copy.lineDashPhase = shape.lineDashPhase
        copy.strokeStart = shape.strokeStart
        copy.strokeEnd = shape.strokeEnd
        sample = copy
    } else if let gradient = base as? CAGradientLayer {
        let copy = CAGradientLayer()
        copy.colors = gradient.colors
        copy.locations = gradient.locations
        copy.type = gradient.type
        copy.startPoint = gradient.startPoint
        copy.endPoint = gradient.endPoint
        sample = copy
    } else if base is CAReplicatorLayer { return nil }
    else { sample = CALayer() }
    sample.anchorPoint = base.anchorPoint
    sample.transform = base.transform
    sample.sublayerTransform = base.sublayerTransform
    sample.opacity = base.opacity
    sample.backgroundColor = base.backgroundColor
    sample.borderColor = base.borderColor
    sample.borderWidth = base.borderWidth
    sample.cornerRadius = base.cornerRadius
    sample.maskedCorners = base.maskedCorners
    sample.masksToBounds = base.masksToBounds
    sample.shadowColor = base.shadowColor
    sample.shadowOpacity = base.shadowOpacity
    sample.shadowRadius = base.shadowRadius
    sample.shadowOffset = base.shadowOffset
    sample.shadowPath = base.shadowPath
    sample.isGeometryFlipped = base.isGeometryFlipped
    sample.contents = base.contents
    sample.contentsScale = base.contentsScale
    sample.contentsGravity = base.contentsGravity
    sample.contentsRect = base.contentsRect
    sample.contentsCenter = base.contentsCenter
    let geometry = LoomLayerPresentation.geometry(of: layer, at: time - delay)
    sample.position = geometry.position
    sample.bounds = geometry.bounds
    let local = layer.convertTime(time, from: nil) - delay * Double(layer.speed)
    for key in keys {
        guard let animation = layer.animation(forKey: key) as? CAPropertyAnimation, let path = animation.keyPath,
              let value = replicaValue(animation, at: local) else { continue }
        if path == "transform", let transform = value as? NSValue { sample.transform = transform.caTransform3DValue }
        guard let number = value as? NSNumber else { continue }
        switch path {
        case "opacity": sample.opacity = number.floatValue
        case "strokeStart": (sample as? CAShapeLayer)?.strokeStart = CGFloat(number.doubleValue)
        case "strokeEnd": (sample as? CAShapeLayer)?.strokeEnd = CGFloat(number.doubleValue)
        case "lineWidth": (sample as? CAShapeLayer)?.lineWidth = CGFloat(number.doubleValue)
        case "lineDashPhase": (sample as? CAShapeLayer)?.lineDashPhase = CGFloat(number.doubleValue)
        case "transform.rotation", "transform.rotation.z", "transform.scale": sample.setValue(number, forKeyPath: path)
        default: break
        }
    }
    return sample
}

@objc(LoomGPUIMirrorShapes)
final class GPUIMirrorShapes: NSObject, GPUIMirrorHook {
    private func tinted(_ color: UInt32, by tint: SIMD3<Float>) -> UInt32 {
        func channel(_ shift: Int, _ factor: Float) -> UInt32 {
            UInt32((Float((color >> shift) & 255) * factor).rounded()) << shift
        }
        return channel(24, tint.x) | channel(16, tint.y) | channel(8, tint.z) | (color & 255)
    }

    func shown(_ layer: CALayer, delay: Double, in mirror: GPUIMirror) -> CALayer? {
        guard delay != 0 || layer is CAShapeLayer else { return nil }
        return replicaSample(layer, time: mirror.time, delay: delay)
    }

    func clip(_ mask: GPUILayerState, of owner: GPUIMirrorNode, in mirror: GPUIMirror) -> (rect: CGRect, radii: GPUIRadii)? {
        guard mask.kind == .shape, mirror.isLeaf(mask), let shown = mask.shown as? CAShapeLayer, let path = shown.path,
              mask.contents == nil, mask.opacity == 1, mask.shadowOpacity == 0, mask.borderWidth == 0, mask.background == 0, mirror.color(shown.fillColor) & 255 == 255,
              shown.lineWidth == 0 || mirror.color(shown.strokeColor) == 0,
              let (rect, radius) = gpuiRoundedPath(path),
              !mask.masksToBounds || (mask.cornerRadius == 0 && mask.geometry.bounds.contains(rect)) else { return nil }
        let space = owner.space.child(mask.geometry, of: owner.state.geometry).space
        guard GPUIMirrorSpace.isAligned(space.upright), abs(space.upright.a - space.upright.d) < 1e-6 else { return nil }
        let r = Float(radius * space.scale)
        return (space.rect(rect), GPUIRadii(topLeft: r, topRight: r, bottomRight: r, bottomLeft: r))
    }

    func paint(_ node: GPUIMirrorNode, in mirror: GPUIMirror) -> GPUIMirrorPainted {
        switch node.kind {
        case .shape:
            if let layer = node.shown as? CAShapeLayer { shape(layer, node: node, mirror: mirror) }
        case .gradient:
            if let layer = node.shown as? CAGradientLayer { gradient(layer, node: node, mirror: mirror) }
        case .replicator:
            guard let group = node.shown as? CAReplicatorLayer else { return .paint }
            var transform = CATransform3DIdentity
            let rgba = group.instanceColor.map { mirror.color($0.copy(alpha: 1)) } ?? 0xFFFFFFFF
            let initial = SIMD3(Float(rgba >> 24), Float(rgba >> 16 & 255), Float(rgba >> 8 & 255)) / 255
            let offsets = SIMD3(group.instanceRedOffset, group.instanceGreenOffset, group.instanceBlueOffset)
            let alpha = Float(group.instanceColor?.alpha ?? 1)
            for index in 0..<max(0, min(group.instanceCount, 1000)) {
                let rgb = initial + offsets * Float(index)
                let tint = SIMD3(max(0, min(1, rgb.x)), max(0, min(1, rgb.y)), max(0, min(1, rgb.z)))
                let opacity = max(0, min(1, alpha + Float(index) * group.instanceAlphaOffset))
                let mark = mirror.items.count
                mirror.children(of: node, transform: transform, opacity: opacity, delay: Double(index) * group.instanceDelay)
                if tint != SIMD3(repeating: 1) { mirror.recolor(from: mark) { tinted($0, by: tint) } }
                transform = CATransform3DConcat(transform, group.instanceTransform)
            }
            return .subtree
        case .material:
            let slot = (node.layer.superlayer as? LoomLayer)?.surface?.hostedGlass
            let hosted = slot?.layer === node.layer
            let painted: GPUIMirrorPainted = hosted || node.layer is LoomGlassLayer ? .subtree : .paint
            guard node.rect.intersects(node.space.clip) else { return painted }
            let (base, tint, flat) = material(node.layer)
            var radii = node.radii
            if hosted, let radius = slot?.spec?.radius {
                radii = node.space.radii(radius, corners: node.state.maskedCorners, size: node.bounds.size)
            }
            if let (kept, isLinear) = look(node.layer, base: base) {
                var look = kept
                look.blur *= Float(node.space.scale)
                let shade = mirror.color(tint)
                look.lift(for: shade)
                mirror.emit(.backdrop(GPUIBackdrop(rect: node.rect, radii: radii, look: look, tint: shade, fallback: mirror.color(flat), isLinear: isLinear)))
            } else {
                mirror.emit(.quad(GPUIQuad(rect: node.rect, radii: radii, fill: mirror.color(flat))))
            }
            return painted
        case .emitter: return .subtree
        default: return .unsupported
        }
        return .paint
    }

    private func shape(_ layer: CAShapeLayer, node: GPUIMirrorNode, mirror: GPUIMirror) {
        guard let path = layer.path, !path.isEmpty else { return }
        let fill = mirror.color(layer.fillColor)
        let stroke = mirror.color(layer.strokeColor)
        let start = Float(max(0, min(1, layer.strokeStart)))
        let end = Float(max(0, min(1, layer.strokeEnd)))
        let hasStroke = stroke != 0 && layer.lineWidth > 0 && start < end
        guard fill != 0 || hasStroke else { return }
        let reach = hasStroke ? layer.lineWidth * (layer.lineJoin == .miter ? max(1, layer.miterLimit) : 1) : 0
        let drawn = node.space.rect(path.boundingBox.insetBy(dx: -reach, dy: -reach))
        mirror.include(drawn)
        guard drawn.intersects(node.space.clip) else { return }
        let key = mirror.resources.path(path)
        func emit() {
            if fill != 0 {
                mirror.emit(.path(GPUIPath(resource: key, color: fill, evenOdd: layer.fillRule == .evenOdd)))
            }
            if hasStroke {
                let cap: GPUIPath.Cap = layer.lineCap == .round ? .round : layer.lineCap == .square ? .square : .butt
                let join: GPUIPath.Join = layer.lineJoin == .round ? .round : layer.lineJoin == .bevel ? .bevel : .miter
                let dashes = layer.lineDashPattern?.map(\.floatValue) ?? []
                let valid = dashes.count <= 4096 && dashes.contains { $0 > 0 } && dashes.allSatisfy { $0.isFinite && $0 >= 0 }
                mirror.emit(.path(GPUIPath(resource: key, paint: .stroke, color: stroke, width: Float(layer.lineWidth),
                                           cap: cap, join: join, miterLimit: Float(layer.miterLimit), trimStart: start,
                                           trimEnd: end, dashPhase: Float(layer.lineDashPhase), dashes: valid ? dashes : [])))
            }
        }
        if node.space.local.isIdentity { emit() }
        else { mirror.withLocalSpace(node) { _ in emit() } }
    }

    private func gradient(_ layer: CAGradientLayer, node: GPUIMirrorNode, mirror: GPUIMirror) {
        guard let colors = layer.colors as? [CGColor], (2...4096).contains(colors.count), !node.rect.isEmpty, node.rect.intersects(node.space.clip) else { return }
        let locations = layer.locations ?? []
        var stops = [GPUIStop]()
        for (i, color) in colors.enumerated() {
            let t = locations.count == colors.count ? locations[i].floatValue : Float(i) / Float(colors.count - 1)
            let location = max(stops.last?.location ?? 0, min(1, t))
            var rgba = mirror.color(color)
            if rgba == 0, color.alpha == 0 {
                rgba = mirror.color(color.copy(alpha: 1)) & 0xFFFFFF00
            }
            stops.append(GPUIStop(location: location, color: rgba))
        }
        var kind = GPUIGradient.Kind.linear
        if layer.type == .radial { kind = .radial }
        if #available(macOS 10.14, *), layer.type == .conic { kind = .sweep }
        if kind == .sweep && !node.space.flipped {
            stops = stops.reversed().map { GPUIStop(location: 1 - $0.location, color: $0.color) }
        }
        func unit(_ p: CGPoint) -> CGPoint {
            node.space.flipped ? p : CGPoint(x: p.x, y: 1 - p.y)
        }
        mirror.emit(.gradient(GPUIGradient(kind: kind, rect: node.rect, radii: node.radii,
                                            start: unit(layer.startPoint), end: unit(layer.endPoint), stops: stops)))
    }
}
#endif
