import Foundation
import LoomCore
import LoomGeometry

typealias LoomPointerControls = LoomPointerTransformControls
typealias LoomPointerBinding = LoomPointerTransformBinding<LoomLayer>
typealias LoomPointerTransforms = LoomPointerTransformDriver<LoomViewPointerHost>

final class LoomViewPointerHost: LoomPointerTransformHost {
    private weak var view: LoomView?

    init(view: LoomView) {
        self.view = view
    }

    var isAttached: Bool { view != nil }
    var input: LoomInputHost { LoomView.input }
    var framePeriod: Double { view?.frameClock?.framePeriod ?? 0 }

    func startFrames(_ tick: @escaping (Double) -> Void) -> () -> Void {
        guard let view else { return {} }
        return view.trust == .untrusted ? view.loomFrames(maxFps: LoomPointerHostPlan.untrustedMaxFPS, tick) : view.loomScrollFrames(tick)
    }

    func commit(disablingActions: Bool, _ changes: () -> Void) {
        LoomFrameCommit.frame(bracket: true) {
            if disablingActions { LoomLayerTransaction.disableActions() }
            changes()
        }
    }

    func contentPoint(_ point: CGPoint, in element: Element) -> CGPoint? {
        view?.drawnContentPoint(point, in: element)
    }

    func metrics(of layer: LoomLayer) -> (size: CGSize, scale: CGFloat) {
        (size: layer.bounds.size, scale: layer.contentsScale)
    }

    func posesChanged() {
        view?.pointerPosesChanged()
    }

    func apply(_ binding: LoomPointerBinding, throttled: Bool) {
        guard let layer = binding.layer, let element = layer.owner else { return }
        view?.renderer.applyTransform(element, layer, element.style)
        if binding.spec.hidesWithoutShift {
            let opacity: Float = binding.shiftVisible ? Float(element.style.opacity) : 0
            if layer.opacity != opacity { layer.opacity = opacity }
        }
        if let index = binding.shaderArgument, let shader = layer.shader, binding.shaderDue(throttled: throttled) {
            shader.setPointerArgument(index, binding.argument)
        }
        if let color = binding.color, layer.shader == nil, layer.backgroundColor != color {
            layer.backgroundColor = color
        }
    }
}

extension LoomPointerTransformDriver where Host == LoomViewPointerHost {
    convenience init(view: LoomView) {
        self.init(host: LoomViewPointerHost(view: view), frozen: view.freezesPointerTransforms)
    }

    func state(of layer: LoomLayer) -> LoomPointerState? {
        guard let binding = binding(of: layer) else { return nil }
        let state = binding.state, pose = state.pose
        return LoomPointerState.weighted(x: pose.x, y: pose.y, hover: pose.z, roll: state.roll,
                                         pitch: state.pitchAngle(spec: binding.spec), yaw: state.yawAngle(spec: binding.spec))
    }
}

extension Renderer {
    func bindPointer(_ layer: LoomLayer, _ element: Element) {
        guard let view = hostView as? LoomView else { return }
        let (spec, controls) = LoomPointerControls.split(element.style.pointerTransform)
        let previous = layer.surface?.pointer
        guard let reference = LoomPointerTransformSpec.reference(in: spec, from: element) else {
            unbindPointer(layer)
            if previous?.hasColors == true { layer.backgroundColor = theme.colorOrNil(element.style.background) }
            applyTransform(element, layer, element.style)
            return
        }
        if let binding = previous, binding.specification == spec, binding.reference === reference {
            pointerTransforms?.update(binding, controls)
            return
        }
        let driver = pointerTransforms ?? LoomPointerTransforms(view: view)
        pointerTransforms = driver
        let binding = LoomPointerBinding(layer: layer, reference: reference, specification: spec, colors: pointerColors(spec))
        if LoomPointerHostPlan.shouldClearBackground(hadColors: previous?.hasColors == true, hasColors: binding.hasColors) { layer.backgroundColor = theme.colorOrNil(element.style.background) }
        layer.surfaceIfNeeded().pointer = binding
        driver.bind(binding, controls, to: layer)
    }

    func unbindPointer(_ layer: LoomLayer) {
        guard let driver = pointerTransforms else { return }
        driver.remove(layer)
        layer.surface?.pointer = nil
        if LoomPointerHostPlan.shouldUnbindDriver(isEmpty: driver.isEmpty) { pointerTransforms = nil }
    }

    private func pointerColors(_ spec: Value) -> [LoomColor] {
        guard case let .list(items)? = LoomSurfaceValues.field(spec, "colors"), !items.isEmpty, items.count <= 4096 else { return [] }
        var colors: [LoomColor] = []
        colors.reserveCapacity(items.count)
        for item in items {
            guard let ref = ColorRef(item), let color = theme.colorOrNil(ref) else { return [] }
            colors.append(color)
        }
        return colors
    }
}
