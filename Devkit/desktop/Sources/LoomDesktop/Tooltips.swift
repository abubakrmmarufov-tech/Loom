import Foundation
import LoomCore

final class Tooltips {
    static let delay = 1.0
    static let duration = 10.0

    private let clock: Clock
    private weak var element: Element?
    private var point: CGPoint?
    private var cancel: (() -> Void)?
    private(set) var shown = false

    init(_ clock: Clock) { self.clock = clock }

    func aim(at element: Element?, _ p: CGPoint?) {
        guard element !== self.element || p != point else { return }
        let same = element != nil && element === self.element
        point = p
        if same, shown || cancel == nil { return }
        let ready = shown
        dismiss()
        self.element = element
        guard element != nil else { return }
        if ready { return show() }
        cancel = clock.schedule(Self.delay) { [weak self] in self?.show() }
    }

    func dismiss() {
        cancel?()
        cancel = nil
        shown = false
    }

    private func show() {
        shown = true
        cancel = clock.schedule(Self.duration) { [weak self] in self?.dismiss() }
    }

    func current(in root: Element) -> (text: String, at: CGPoint)? {
        guard shown, let point, let element, !element.style.hidden, element.parent != nil || element === root, !element.style.tooltip.isEmpty else { return nil }
        return (element.style.tooltip, point)
    }
}

extension Painter {
    static func tooltipFrame(_ text: CGSize, at p: CGPoint, in size: CGSize) -> CGRect {
        let box = CGSize(width: text.width.rounded(.up) + 16, height: text.height.rounded(.up) + 8)
        let below = p.y + 20
        let y = below + box.height <= size.height - 4 ? below : max(4, p.y - box.height - 6)
        return CGRect(origin: CGPoint(x: max(4, min(p.x, size.width - box.width - 4)), y: y), size: box)
    }

    func paint(tooltip text: String, at p: CGPoint, in size: CGSize, on canvas: Canvas) {
        var face = palette.face(.init())
        face.size = 11
        let block = type.block(Typesetter.Key(spans: [Span(text: text, face: face, ink: palette.ink(.token("tooltipText"), "text"))], width: max(40, min(300, Double(size.width) - 24)), limit: 20))
        let frame = Self.tooltipFrame(block.size, at: p, in: size), radii = Radii(5)
        canvas.shadow(frame, radius: 5, dx: 0, dy: 2, blur: 8, Ink(0, 0, 0, 0.2))
        canvas.fill(frame, radii, palette.ink(.token("tooltip"), "background").opaque(1), border: 0.5, borderInk: palette.ink(.token("tooltipBorder"), "separator"))
        canvas.text(block, x: Double(frame.minX) + 8, y: Double(frame.minY) + 4, width: Double(block.size.width), align: .start)
    }
}
