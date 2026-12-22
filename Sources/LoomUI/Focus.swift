import AppKit
import LoomCore

extension LoomView {
    var isPassivePreview: Bool {
        var parent = superview
        while let view = parent {
            if (view as? LoomNativeContainerView)?.surface?.passive == true { return true }
            parent = view.superview
        }
        return false
    }

    func focusables(keeping kept: Element? = nil) -> [Element] {
        var out: [Element] = []
        func visit(_ e: Element) {
            if e.style.hidden { return }
            let field = e.kind == .textField || e.kind.isFieldInput
            if e === kept || !e.style.disabled && (field || isInteractive(e)) {
                out.append(e)
                if !e.style.disabled, e.kind == .button || e.style.onTap != nil { return }
            }
            if e.kind == .fits {
                if let chosen = e.chosenAlternative { visit(chosen) }
            } else if e.isPager {
                if let selected = selectedFocusPage(in: e) { visit(selected) }
            } else {
                e.children.forEach(visit)
            }
        }
        visit(runtime.root)
        return runtime.hasTabOptOuts ? out.filter { !skipsTab($0) } : out
    }

    private func skipsTab(_ e: Element) -> Bool {
        var current: Element? = e
        while let x = current {
            if x.style.skipsTab { return true }
            current = x.parent
        }
        return false
    }

    private func selectedFocusPage(in pager: Element) -> Element? {
        let pages = pager.layoutChildren
        return pages.isEmpty ? nil : pages[pager.selectedPage]
    }

    func clearFocusOutsideSelection() {
        guard var element = focused else { return }
        while let parent = element.layoutParent {
            if parent.kind == .fits && parent.chosenAlternative !== element ||
                parent.isPager && selectedFocusPage(in: parent) !== element {
                focus(nil)
                return
            }
            element = parent
        }
    }

    public func absoluteFrame(_ e: Element) -> CGRect {
        var r = e.frame
        var p = e.layoutParent
        while let x = p {
            r = r.offsetBy(dx: x.frame.minX, dy: x.frame.minY)
            if x.kind.isScroll { r = r.offsetBy(dx: -x.scrollOffset.x, dy: -x.scrollOffset.y) }
            p = x.layoutParent
        }
        return r
    }

    public func moveFocus(forward: Bool) {
        let items = focusables(keeping: focused)
        guard !items.isEmpty else { return }
        var index = items.firstIndex { $0 === focused } ?? (forward ? -1 : items.count)
        index = (index + (forward ? 1 : -1) + items.count) % items.count
        focus(items[index])
    }

    public func focus(_ e: Element?) {
        if e != nil, isPassivePreview { return }
        if let e, e.style.disabled, e.kind == .textField || e.kind.isFieldInput { return }
        focused = e
        defer { publishFocusedField() }
        guard let e = e else {
            focusRing.isHidden = true
            return
        }
        guard takeFirstResponder(for: e) else {
            focusRing.isHidden = true
            focusRing.removeFromSuperlayer()
            return
        }
        revealFocused()
    }

    func holdsFirstResponder(for e: Element) -> Bool {
        e.kind == .textField || e.kind.isFieldInput ? focusedInputElement === e : window?.firstResponder === self
    }

    func takeFirstResponder(for e: Element) -> Bool {
        if e.kind == .textField || e.kind.isFieldInput, let responder = keyFieldResponder(e) ?? materializedInput(e)?.responder {
            window?.makeFirstResponder(responder)
            return false
        }
        if e.kind == .textField, let field = textField(for: e) {
            window?.makeFirstResponder(field)
        } else {
            window?.makeFirstResponder(self)
        }
        return true
    }

    func revealFocused() {
        guard let e = focused else { return }
        var parent = e.layoutParent
        while let ancestor = parent {
            if ancestor.kind.isScroll {
                let frame = absoluteFrame(e)
                let viewport = absoluteFrame(ancestor)
                if ancestor.kind == .hscroll {
                    if frame.minX < viewport.minX { scroll(ancestor, byX: frame.minX - viewport.minX - 8) }
                    else if frame.maxX > viewport.maxX { scroll(ancestor, byX: frame.maxX - viewport.maxX + 8) }
                } else {
                    if frame.minY < viewport.minY { scroll(ancestor, by: frame.minY - viewport.minY - 8) }
                    else if frame.maxY > viewport.maxY { scroll(ancestor, by: frame.maxY - viewport.maxY + 8) }
                }
            }
            parent = ancestor.layoutParent
        }
        drawFocusRing(around: e)
    }

    func drawFocusRing(around e: Element) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        focusRing.borderColor = theme.color(nil, default: "accent").copy(alpha: 0.6)
        if focusRing.superlayer == nil { content.addSublayer(focusRing) }
        focusRing.zPosition = 1000
        placeFocusRing()
        CATransaction.commit()
    }

    func placeFocusRing() {
        guard focusRing.superlayer != nil, let e = focused else { return }
        let frame = absoluteFrame(e)
        var ring = frame.insetBy(dx: -3, dy: -3)
        let radius = max(4, min(e.style.cornerRadius + 3, ring.height / 2))
        var visible = isAttached(e) && !sequence(first: e, next: { $0.parent }).contains { $0.style.hidden }
        var current = e.layoutParent
        while visible, let ancestor = current {
            if ancestor.kind.isScroll {
                let viewport = absoluteFrame(ancestor)
                visible = viewport.intersects(frame)
                ring = ring.intersection(viewport.insetBy(dx: -3, dy: -3))
            }
            current = ancestor.layoutParent
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if visible {
            focusRing.frame = ring
            focusRing.cornerRadius = radius
        }
        focusRing.isHidden = !visible
        CATransaction.commit()
    }

    public func routeGameKey(_ event: NSEvent, down: Bool) {
        if down, event.keyCode == 53 { releasePointerLock() }
        if plugins.contains(where: { down ? $0.keyDown(self, event: event) : $0.keyUp(self, event: event) }) { return }
        let name = LoomPlugins.keyName(event)
        if down {
            if focusTakesKey(name) { keyDown(with: event) }
            else { _ = handle("key", [.string(name), LoomView.keyModifiers(event.modifierFlags)]) }
        } else {
            _ = handle("keyUp", [.string(name)])
        }
    }

    public override func keyUp(with event: NSEvent) {
        if !plugins.isEmpty, plugins.contains(where: { $0.keyUp(self, event: event) }) { return }
        super.keyUp(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        if let documentTextInput {
            if !hasMarkedText(), documentTextInput.handleKey(event) { return }
            if inputContext?.handleEvent(event) != true { super.keyDown(with: event) }
            return
        }
        if event.keyCode == 53 { releasePointerLock() }
        if !plugins.isEmpty, plugins.contains(where: { $0.keyDown(self, event: event) }) { return }
        if routesKeys, let name = LoomView.keyName(event) ?? (routesShortcutKeys ? LoomView.shortcutKeyName(event) : nil), !focusTakesKey(name),
           handleTaking("key", [.string(name), LoomView.keyModifiers(event.modifierFlags), .bool(event.isARepeat)], directInput: routesShortcutKeys && !event.isARepeat) { return }
        if focused == nil, layerScrollMotion.keyDown(event) { return }
        switch event.keyCode {
        case 48:
            moveFocus(forward: !event.modifierFlags.contains(.shift))
        case 49, 36, 76:
            if let e = focused, e.kind == .toggle {
                activate(e, flipping: e, directInput: !event.isARepeat)
            } else if let e = focused { activate(e, directInput: !event.isARepeat) } else { super.keyDown(with: event) }
        case 123, 124:
            if let e = focused, isBusy(e) { return }
            let towardsMaximum = (event.keyCode == 124) != (focused?.style.flipsForRightToLeft == true)
            if let e = focused, e.kind == .slider {
                let step = sliderStep(e)
                setSlider(e, max(e.style.minValue, min(e.style.maxValue, e.style.value + (towardsMaximum ? step : -step))))
            } else if let e = focused, e.kind == .stepSlider {
                stepSlider(e, by: towardsMaximum ? 1 : -1)
            } else { super.keyDown(with: event) }
        case 125, 126:
            if let e = focused, e.kind == .slider, e.style.vertical {
                if isBusy(e) { return }
                let step = event.keyCode == 126 ? sliderStep(e) : -sliderStep(e)
                setSlider(e, max(e.style.minValue, min(e.style.maxValue, e.style.value + step)))
            } else { super.keyDown(with: event) }
        case 53:
            focus(nil)
        default:
            super.keyDown(with: event)
        }
    }
}
