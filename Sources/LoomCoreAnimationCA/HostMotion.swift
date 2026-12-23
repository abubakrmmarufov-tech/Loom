import AppKit
import LoomCore

package struct LoomSlide {
    package let direction: CGPoint
    package let fade: Bool

    package init?(_ name: Substring) {
        var base = name
        var fade = false
        if base.hasSuffix("Fade") {
            base = base.dropLast(4)
            fade = true
        }
        switch base {
        case "slideRight": direction = CGPoint(x: 1, y: 0)
        case "slideLeft": direction = CGPoint(x: -1, y: 0)
        case "slideBottom": direction = CGPoint(x: 0, y: 1)
        case "slideTop": direction = CGPoint(x: 0, y: -1)
        default: return nil
        }
        self.fade = fade
    }

    package func offset(distance: CGFloat?, size: CGSize, flipped: Bool) -> CGPoint {
        let along = direction.x != 0 ? size.width : size.height
        let length = max(0, distance ?? along)
        return CGPoint(x: direction.x * length, y: direction.y * length * (flipped ? 1 : -1))
    }

    package static func fadeTiming(spring: Bool, timing: CAMediaTimingFunction) -> CAMediaTimingFunction {
        spring ? CAMediaTimingFunction(name: .easeOut) : timing
    }

    package static func position(from: CGPoint, to: CGPoint, spring: Bool, duration: Double, timing: CAMediaTimingFunction) -> CABasicAnimation {
        let a: CABasicAnimation
        if spring {
            let s = CASpringAnimation(keyPath: "position")
            s.mass = 3
            s.stiffness = 1000
            s.damping = 500
            s.duration = 0.5
            s.timingFunction = CAMediaTimingFunction(name: .linear)
            s.speed = Float(0.5 / max(0.001, duration))
            a = s
        } else {
            a = CABasicAnimation(keyPath: "position")
            a.duration = duration
            a.timingFunction = timing
        }
        a.isAdditive = true
        a.fromValue = NSValue(point: from)
        a.toValue = NSValue(point: to)
        return a
    }
}

package struct LoomNativeMotion {
    private let enter: LoomTransition.Side
    package let exit: LoomTransition.Side?
    private let owner: Element

    private init(_ owner: Element) {
        self.owner = owner
        let transition = LoomTransition(owner.style.transition)
        enter = transition.enter
        exit = transition.exit
    }

    package var duration: Double { LoomSideMotion.duration(owner.style.animation) }

    package var curve: LoomCurve? {
        let duration = owner.style.animation
        guard duration > 0 else { return nil }
        return owner.style.animationCurve ?? LoomCurve(kind: .timing("easeInOut"), duration: duration, delay: 0)
    }

    package func move(_ view: NSView, to frame: CGRect) {
        Self.animate(view, to: frame, duration: duration, timing: LoomCurve.timingFunction(LoomSideMotion.timing(ofView: owner.style.animationCurve)))
    }

    private func motion(_ side: LoomTransition.Side) -> (duration: Double, timing: CAMediaTimingFunction) {
        let motion = LoomSideMotion(side, animation: owner.style.animation, curve: owner.style.animationCurve)
        return (motion.duration, LoomCurve.timingFunction(motion.timing))
    }

    package static func owner(_ e: Element) -> LoomNativeMotion? {
        var current: Element? = e
        while let x = current {
            let transition = x.style.transition
            if !transition.isEmpty && transition.contains("|") { return LoomNativeMotion(x) }
            current = x.parent
        }
        return nil
    }

    private static func scaled(_ scale: CGFloat, in layer: CALayer, pivot: CGPoint? = nil) -> CATransform3D {
        let size = layer.bounds.size
        let cx = pivot.map { $0.x - size.width * layer.anchorPoint.x } ?? size.width * (0.5 - layer.anchorPoint.x)
        let cy = pivot.map { $0.y - size.height * layer.anchorPoint.y } ?? size.height * (0.5 - layer.anchorPoint.y)
        return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(cx, cy, 0), scale, scale, 1), -cx, -cy, 0)
    }

    private func transform(from: CATransform3D, to: CATransform3D, spring: Bool, duration: Double, timing: CAMediaTimingFunction) -> CABasicAnimation {
        let a: CABasicAnimation
        if spring {
            let s = CASpringAnimation(keyPath: "transform")
            s.mass = 5
            s.stiffness = 900
            s.damping = 88
            s.duration = s.settlingDuration
            s.speed = Float(s.settlingDuration / duration)
            a = s
        } else {
            a = CABasicAnimation(keyPath: "transform")
            a.duration = duration
            a.timingFunction = timing
        }
        a.fromValue = NSValue(caTransform3D: from)
        a.toValue = NSValue(caTransform3D: to)
        return a
    }

    private func softTransform(from: CATransform3D, to: CATransform3D, duration: Double) -> CABasicAnimation {
        let s = CASpringAnimation(keyPath: "transform")
        s.mass = 3
        s.stiffness = 1000
        s.damping = 500
        s.duration = 0.5
        s.timingFunction = CAMediaTimingFunction(name: .linear)
        s.speed = Float(0.5 / max(0.001, duration))
        s.fromValue = NSValue(caTransform3D: from)
        s.toValue = NSValue(caTransform3D: to)
        return s
    }

    private func opacity(from: Float, to: Float, duration: Double, timing: CAMediaTimingFunction) -> CABasicAnimation {
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = from
        o.toValue = to
        o.duration = duration
        o.timingFunction = timing
        return o
    }

    package func appear(_ view: NSView, springPivot: () -> CGPoint?) {
        let (duration, timing) = motion(enter)
        let (name, scale) = (enter.name, enter.scale)
        let slide = LoomSlide(name)
        guard slide != nil || name == "grow" || name == "springGrow" || name == "nativeSoftGrow" || name == "fade" || name == "opacity" else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        if let slide {
            let offset = slide.offset(distance: scale, size: view.bounds.size, flipped: view.superview?.isFlipped ?? true)
            layer.add(LoomSlide.position(from: offset, to: .zero, spring: enter.curve == .spring, duration: duration, timing: timing), forKey: "loom.appear")
            if slide.fade {
                let fadeTiming = LoomSlide.fadeTiming(spring: enter.curve == .spring, timing: timing)
                layer.add(opacity(from: 0, to: layer.opacity, duration: duration, timing: fadeTiming), forKey: "loom.appearOpacity")
            }
            return
        }
        if name == "nativeSoftGrow" {
            let from = LoomNativeMotion.scaled(scale ?? 0.1, in: layer)
            layer.add(softTransform(from: from, to: layer.transform, duration: duration), forKey: "loom.appear")
            let fade = LoomNativeMotion.softFade(from: 0, to: layer.opacity)
            layer.add(fade, forKey: "loom.appearOpacity")
            return
        }
        if name == "grow" || name == "springGrow" {
            let spring = name == "springGrow"
            let pivot = spring ? springPivot() : nil
            let from = LoomNativeMotion.scaled(scale ?? 0.2, in: layer, pivot: pivot)
            layer.add(transform(from: from, to: layer.transform, spring: spring, duration: duration, timing: timing), forKey: "loom.appear")
        }
        layer.add(opacity(from: 0, to: layer.opacity, duration: duration, timing: timing), forKey: "loom.appearOpacity")
    }

    package static func softFade(from: Float, to: Float) -> CABasicAnimation {
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = from
        o.toValue = to
        o.duration = 0.2
        o.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return o
    }

    package static func move(_ view: NSView, to frame: CGRect, curve: LoomCurve?) {
        guard let curve, curve.duration > 0 else {
            view.frame = frame
            return
        }
        switch curve.kind {
        case .spring:
            view.wantsLayer = true
            guard let layer = view.layer else {
                view.frame = frame
                return
            }
            let from = layer.presentation() ?? layer
            let position = from.position
            let bounds = from.bounds
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.frame = frame
            CATransaction.commit()
            layer.add(curve.animation(keyPath: "position", from: NSValue(point: position), to: NSValue(point: layer.position)), forKey: "position")
            layer.add(curve.animation(keyPath: "bounds", from: NSValue(rect: bounds), to: NSValue(rect: layer.bounds)), forKey: "bounds")
        case let .timing(name):
            animate(view, to: frame, duration: curve.duration, timing: curve.timingFunction(name))
        case let .bezier(a, b, c, d):
            animate(view, to: frame, duration: curve.duration, timing: CAMediaTimingFunction(controlPoints: Float(a), Float(b), Float(c), Float(d)))
        }
    }

    private static func animate(_ view: NSView, to frame: CGRect, duration: Double, timing: CAMediaTimingFunction) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = timing
            ctx.allowsImplicitAnimation = true
            view.animator().frame = frame
        }
    }

    package func leave(_ view: NSView, live: @escaping (NSView) -> Bool) {
        guard let exit, let layer = view.layer else {
            view.removeFromSuperview()
            return
        }
        let (duration, timing) = motion(exit)
        let (name, scale) = (exit.name, exit.scale)
        let slide = LoomSlide(name)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak view] in
            guard let view else { return }
            if !live(view) { view.removeFromSuperview() }
            view.layer?.removeAnimation(forKey: "loom.retire")
            view.layer?.removeAnimation(forKey: "loom.retireScale")
            view.layer?.removeAnimation(forKey: "loom.retireSlide")
        }
        if let slide {
            let offset = slide.offset(distance: scale, size: view.bounds.size, flipped: view.superview?.isFlipped ?? true)
            let move = LoomSlide.position(from: .zero, to: offset, spring: exit.curve == .spring, duration: duration, timing: timing)
            move.fillMode = .forwards
            move.isRemovedOnCompletion = false
            layer.add(move, forKey: "loom.retireSlide")
        }
        if name == "nativeSoftShrink" {
            let fade = LoomNativeMotion.softFade(from: layer.presentation()?.opacity ?? layer.opacity, to: 0)
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer.add(fade, forKey: "loom.retire")
            let shrink = softTransform(from: layer.transform, to: LoomNativeMotion.scaled(scale ?? 0.1, in: layer), duration: duration)
            shrink.fillMode = .forwards
            shrink.isRemovedOnCompletion = false
            layer.add(shrink, forKey: "loom.retireScale")
        } else if slide == nil || slide?.fade == true {
            let fadeTiming: CAMediaTimingFunction = slide == nil ? timing : LoomSlide.fadeTiming(spring: exit.curve == .spring, timing: timing)
            let fade = opacity(from: layer.presentation()?.opacity ?? layer.opacity, to: 0, duration: duration, timing: fadeTiming)
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer.add(fade, forKey: "loom.retire")
        }
        if name == "shrink" || name == "springShrink" {
            let shrink = transform(from: layer.transform, to: LoomNativeMotion.scaled(scale ?? 0.2, in: layer), spring: name == "springShrink", duration: duration, timing: timing)
            shrink.fillMode = .forwards
            shrink.isRemovedOnCompletion = false
            layer.add(shrink, forKey: "loom.retireScale")
        }
        CATransaction.commit()
    }
}
