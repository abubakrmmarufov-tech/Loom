import Foundation
import LoomCore

extension LoomView {
    static func cubeFace(of e: Element) -> (container: Element, index: Int, state: LoomCubeState)? {
        guard let (parent, index) = Renderer.cubeFace(of: e), let state = LoomCubeState(parent.style.cube) else { return nil }
        return (parent, index, state)
    }

    func followCube(_ control: LoomNativeControl, _ e: Element, id: ObjectIdentifier) {
        let view = control.view
        guard let face = LoomView.cubeFace(of: e) else {
            cubeFollowers.remove(id)
            if let layer = view.layer { LoomCubeTurn.end(layer) }
            return
        }
        cubeFollowers.insert(id)
        if view.layer == nil { view.wantsLayer = true }
        guard let layer = view.layer else { return }
        let frame = unposedFrameInRoot(face.container)
        let box = face.state.box.map { $0.offsetBy(dx: frame.minX, dy: frame.minY) } ?? frame
        let state = face.state
        let pose = { (progress: CGFloat) in self.nativeLayerTransform(LoomCubeGeometry.transform(state: state, face: face.index, at: progress, in: box), for: control) }
        let opacity = state.faceOpacity(face.index, at: state.progress)
        LoomCubeTurn.place(layer, transform: pose(state.progress), opacity: opacity)
        if let from = (face.container.renderObject as? LoomLayer).flatMap({ renderer.cubeSettles[ObjectIdentifier($0)] }) {
            LoomCubeTurn.settle(layer, from: from, to: state.progress, fade: (state.faceOpacity(face.index, at: from), opacity), pose: pose)
        } else if !state.settle {
            LoomCubeTurn.cancel(layer)
        }
    }
}
