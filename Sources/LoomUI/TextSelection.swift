import AppKit
import CoreText
import LoomCore

extension TextBox {
    func selectedSpans(_ range: NSRange) -> LoomRichText? {
        if let hostSpans { return hostSpans.rich.slice(range) }
        guard key.host == nil, !key.spans.isNull else { return nil }
        let rich = TextSystem.spanText(key.spans, markdown: key.markdown, boldInk: key.boldInk, linkWeight: key.linkWeight)
        guard rich.string.utf16.elementsEqual((string as String).utf16) else { return nil }
        return rich.slice(range)
    }

    func lineFrame(_ i: Int) -> CGRect {
        let line = lines[i]
        let w = LoomTypesetter.lineWidth(line)
        return CGRect(x: origins[i].x, y: origins[i].y, width: ceil(w), height: lineHeight)
    }

    func lineRange(_ i: Int) -> NSRange {
        let r = CTLineGetStringRange(lines[i])
        return NSRange(location: r.location, length: r.length)
    }

    func findIndex(_ location: CGPoint) -> Int {
        guard !lines.isEmpty else { return -1 }
        if location.y == .greatestFiniteMagnitude { return lines.count - 1 }
        if location.y == 0 { return 0 }
        var closest = 0
        var closestDistance = CGFloat.greatestFiniteMagnitude
        let point = CGPoint(x: location.x, y: location.y + 5)
        for i in 0..<lines.count {
            let band = CGRect(origin: origins[i], size: CGSize(width: 0, height: lineHeight))
            let p = CGPoint(x: point.x, y: point.y + band.height / 2)
            if p.y >= band.minY, p.y <= band.maxY, lineFrame(i).contains(p) { return i }
            let d = abs(p.y - band.midY)
            if d < closestDistance {
                closestDistance = d
                closest = i
            }
        }
        return closest
    }

    func isOutsideText(_ point: CGPoint, line i: Int, nativeParagraph: Bool = false) -> Bool {
        point.x > origins[i].x + lineFrame(i).width || isBeforeNativeParagraphLeadingEdge(point, line: i, enabled: nativeParagraph)
    }

    private func isBeforeNativeParagraphLeadingEdge(_ point: CGPoint, line: Int, enabled: Bool) -> Bool {
        enabled && point.x < floor(origins[line].x) && (selectionGeometry?.constrainsLeadingEdge(line) ?? (key.align != .center))
    }

    func findCharacterIndex(_ point: CGPoint, nativeParagraph: Bool = false, underPoint: Bool = false, allowsEnd: Bool = false) -> Int {
        let i = findIndex(point)
        guard i != -1 else { return -1 }
        let line = lines[i]
        let x = point.x - origins[i].x
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        guard width > x, !isBeforeNativeParagraphLeadingEdge(point, line: i, enabled: nativeParagraph) else { return -1 }
        let index = CTLineGetStringIndexForPosition(line, CGPoint(x: x, y: 0))
        if underPoint, index > 0, index <= string.length {
            let previous = string.rangeOfComposedCharacterSequence(at: index - 1).location
            let start = CTLineGetOffsetForStringIndex(line, previous, nil)
            let end = CTLineGetOffsetForStringIndex(line, index, nil)
            if x >= min(start, end), x < max(start, end) { return previous }
        }
        return index == string.length && !allowsEnd ? index - 1 : index
    }

    func selectedRange(start: CGPoint, current: CGPoint, byWord: Bool) -> NSRange {
        var selected = NSRange(location: NSNotFound, length: 0)
        guard !lines.isEmpty else { return selected }
        let anchor = (line: findIndex(start), point: start)
        let cursor = (line: findIndex(current), point: current)
        let reversed = cursor.line < anchor.line
        let first = reversed ? cursor : anchor
        let last = reversed ? anchor : cursor
        for i in stride(from: anchor.line, through: cursor.line, by: reversed ? -1 : 1) {
            let line = lines[i]
            let r = lineRange(i)
            let dx = selectionGeometry?.dragX(i) ?? origins[i].x
            var startIndex = r.location
            var endIndex = NSMaxRange(r)
            if i == first.line {
                startIndex = CTLineGetStringIndexForPosition(line, CGPoint(x: first.point.x - dx, y: first.point.y))
            }
            if i == last.line {
                endIndex = CTLineGetStringIndexForPosition(line, CGPoint(x: last.point.x - dx, y: last.point.y))
            }
            if startIndex > endIndex { swap(&startIndex, &endIndex) }
            if endIndex - startIndex > 0 && (selected.location == NSNotFound || selected.location > startIndex) {
                selected.location = startIndex
            }
            selected.length += endIndex - startIndex
        }
        if selected.location != NSNotFound, selected.length > 0 {
            let lo = map(selected.location, byWord: byWord, forward: false)
            let hi = map(selected.location + selected.length, byWord: byWord, forward: true)
            selected = NSRange(location: lo, length: hi - lo)
        }
        return selected
    }

    private func map(_ index: Int, byWord: Bool, forward: Bool) -> Int {
        guard byWord, string.length > 0 else { return index }
        let r = LoomCoreTextBackend.wordRange(string as String, at: min(max(0, index), string.length - 1))
        return forward ? r.location + r.length : r.location
    }

    func wordRange(at point: CGPoint, nativeParagraph: Bool = false) -> NSRange? {
        let startIndex = findCharacterIndex(point, nativeParagraph: nativeParagraph, underPoint: true)
        guard startIndex != -1, startIndex < string.length else { return nil }
        if let link = links.first(where: { NSLocationInRange(startIndex, $0.range) }) { return link.range }
        func valid(_ c: String) -> Bool {
            let tidy = c.trimmingCharacters(in: .alphanumerics)
            return tidy == "" || tidy == "_" || tidy == "\u{FFFD}"
        }
        var prev = startIndex
        var next = startIndex
        var range = NSRange(location: startIndex, length: 1)
        let char = string.substring(with: range)
        if char == "" { return nil }
        while valid(char) {
            var prevValid = valid(string.substring(with: NSRange(location: prev, length: 1)))
            var nextValid = valid(string.substring(with: NSRange(location: next, length: 1)))
            if prevValid && prev > 0 { prev -= 1 }
            if nextValid && next < string.length - 1 { next += 1 }
            range.location = prevValid ? prev : prev + 1
            range.length = next - range.location
            if prev == 0 {
                prevValid = false
                if range.location == 0, !valid(string.substring(with: NSRange(location: 0, length: 1))) {
                    range.location = 1
                    range.length -= 1
                }
            }
            if next == string.length - 1 {
                nextValid = false
                if valid(string.substring(with: NSRange(location: next, length: 1))) { range.length += 1 }
            }
            if !prevValid && !nextValid { break }
            if prev == 0 && !nextValid { break }
        }
        return NSRange(location: max(range.location, 0), length: min(max(range.length, 0), string.length))
    }

    func paragraphRange(at point: CGPoint, nativeParagraph: Bool = false) -> NSRange? {
        let startIndex = findCharacterIndex(point, nativeParagraph: nativeParagraph, underPoint: true)
        guard startIndex != -1, string.length > 0 else { return nil }
        var first = startIndex
        var last = startIndex
        var firstFound = false
        var lastFound = false
        while (first > 0 && !firstFound) || (last < string.length - 1 && !lastFound) {
            firstFound = string.substring(with: NSRange(location: first, length: 1)) == "\n"
            lastFound = string.substring(with: NSRange(location: last, length: 1)) == "\n"
            if first > 0, !firstFound { first -= 1 }
            if last < string.length - 1, !lastFound { last += 1 }
        }
        if lastFound { last = max(min(last, string.length - 1) - 1, 0) }
        if firstFound { first = min(first + 1, string.length - 1) }
        let location = max(0, min(first, string.length))
        let length = max(0, min(last + 1 - first, string.length - location))
        return NSRange(location: location, length: length)
    }

    private func splitSelection(_ selection: NSRange, in line: CTLine) -> [ClosedRange<CGFloat>] {
        guard let runs = mixedDirectionRuns(line) else { return [] }
        let spans = runSpans(selection, in: line, runs: runs)
        guard spans.count == 1 else { return spans }
        let start = CTLineGetOffsetForStringIndex(line, selection.location, nil)
        let end = CTLineGetOffsetForStringIndex(line, NSMaxRange(selection), nil)
        return end != 0 && spans[0].upperBound - spans[0].lowerBound > abs(end - start) + 0.5 ? spans : []
    }

    private func mixedDirectionRuns(_ line: CTLine) -> [CTRun]? {
        let raw = CTLineGetGlyphRuns(line)
        guard CFArrayGetCount(raw) > 1, let runs = raw as? [CTRun], let first = runs.first else { return nil }
        let rtl: (CTRun) -> Bool = { CTRunGetStatus($0).contains(.rightToLeft) }
        let firstDirection = rtl(first)
        return runs.dropFirst().contains(where: { rtl($0) != firstDirection }) ? runs : nil
    }

    func visualSpans(_ range: NSRange, in line: CTLine) -> [ClosedRange<CGFloat>] {
        if let runs = mixedDirectionRuns(line) {
            let spans = runSpans(range, in: line, runs: runs)
            if !spans.isEmpty { return spans }
        }
        let start = CTLineGetOffsetForStringIndex(line, range.location, nil)
        let end = CTLineGetOffsetForStringIndex(line, NSMaxRange(range), nil)
        return [min(start, end)...max(start, end)]
    }

    func runSpans(_ selection: NSRange, in line: CTLine, runs: [CTRun]) -> [ClosedRange<CGFloat>] {
        var spans: [ClosedRange<CGFloat>] = []
        for run in runs {
            let range = CTRunGetStringRange(run)
            let part = NSIntersectionRange(selection, NSRange(location: range.location, length: range.length))
            guard part.length > 0, CTRunGetGlyphCount(run) > 0 else { continue }
            if truncationSource != nil, (CTRunGetAttributes(run) as NSDictionary)[LoomCoreTextBackend.truncationTokenKey.rawValue as NSString] != nil { continue }
            var origin = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &origin)
            let right = origin.x + CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
            let reversed = CTRunGetStatus(run).contains(.rightToLeft)
            let start = part.location == range.location ? (reversed ? right : origin.x) : CTLineGetOffsetForStringIndex(line, part.location, nil)
            let end = NSMaxRange(part) == range.location + range.length ? (reversed ? origin.x : right) : CTLineGetOffsetForStringIndex(line, NSMaxRange(part), nil)
            if start != end { spans.append(min(start, end)...max(start, end)) }
        }
        guard spans.count > 1 else { return spans }
        spans.sort { $0.lowerBound < $1.lowerBound }
        var last = 0
        for i in 1..<spans.count {
            let span = spans[i], previous = spans[last]
            if span.lowerBound <= previous.upperBound + 0.5 {
                spans[last] = previous.lowerBound...max(previous.upperBound, span.upperBound)
            } else {
                last += 1
                spans[last] = span
            }
        }
        spans.removeLast(spans.count - last - 1)
        return spans
    }

    func selectionRects(_ selection: NSRange, maxY: CGFloat? = nil, overTiles: Bool = false) -> [CGRect] {
        guard selection.location != NSNotFound, selection.length > 0 else { return [] }
        var rects: [CGRect] = []
        for i in lines.indices {
            let line = lines[i]
            let r = lineRange(i)
            if key.host == nil, r.location >= NSMaxRange(selection) { break }
            let part = NSIntersectionRange(r, selection)
            guard part.length > 0 else { continue }
            if let maxY, origins[i].y - lineHeight >= maxY { continue }
            let begin = part.location, end = NSMaxRange(part)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            func append(_ start: CGFloat, _ end: CGFloat) {
                let y = origins[i].y - lineHeight + (overTiles ? 2 : lineHeight * 0.12)
                var rect = CGRect(x: origins[i].x + start, y: y, width: end - start, height: lineHeight + ceil(descent - leading))
                if overTiles {
                    rect = rect.standardized
                } else if let selectionX = selectionGeometry?.paintX {
                    rect.origin.x = selectionX(i, rect.origin)
                }
                rects.append(rect)
            }
            let spans = splitSelection(part, in: line)
            if !spans.isEmpty {
                for span in spans { append(span.lowerBound, span.upperBound) }
                continue
            }
            let startOffset = CTLineGetOffsetForStringIndex(line, begin, nil)
            var endOffset = CTLineGetOffsetForStringIndex(line, end, nil)
            if !overTiles, begin < end, endOffset == 0, !reachesRightToLeftEnd(line, range: r, end: end) {
                var index = end - 1
                let lower = max(1, r.location)
                while endOffset == 0 && index >= lower {
                    endOffset = CTLineGetOffsetForStringIndex(line, index, nil)
                    index -= 1
                }
            }
            append(startOffset, endOffset)
        }
        return rects
    }

    private func reachesRightToLeftEnd(_ line: CTLine, range: NSRange, end: Int) -> Bool {
        var last = min(NSMaxRange(range), string.length) - 1
        while last >= range.location, let scalar = Unicode.Scalar(string.character(at: last)), CharacterSet.whitespacesAndNewlines.contains(scalar) {
            last -= 1
        }
        guard last >= range.location, last < end else { return false }
        return (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).contains { run in
            let runRange = CTRunGetStringRange(run)
            return CTRunGetStatus(run).contains(.rightToLeft)
                && NSLocationInRange(last, NSRange(location: runRange.location, length: runRange.length))
        }
    }
}

final class LoomTextSelection {
    weak var element: Element?
    var range = NSRange(location: NSNotFound, length: 0)
    var string: NSString = ""
    weak var anchorElement: Element?
    var anchor: CGPoint?
    var downLocation: CGPoint?
    weak var observedWindow: NSWindow?

    var hasSelection: Bool { element != nil && range.location != NSNotFound }
}

public struct LoomHostedTextSelection {
    public let hasSelection: () -> Bool
    public let copy: () -> Void
    public let clear: () -> Void

    public init(hasSelection: @escaping () -> Bool, copy: @escaping () -> Void, clear: @escaping () -> Void) {
        self.hasSelection = hasSelection
        self.copy = copy
        self.clear = clear
    }
}

extension LoomView {
    func textBox(_ e: Element) -> TextBox? {
        guard e.kind == .text, !e.style.hidden else { return nil }
        return e.textLayout as? TextBox
    }

    func textPoint(_ e: Element, _ box: TextBox, root p: CGPoint) -> CGPoint {
        let local = drawnPoint(p, in: e) ?? CGPoint(x: -CGFloat.greatestFiniteMagnitude, y: -CGFloat.greatestFiniteMagnitude)
        let inset = e.style.padding
        let content = CGRect(x: inset.leading, y: inset.top, width: e.frame.width - inset.horizontal, height: e.frame.height - inset.vertical)
        let dx: CGFloat
        switch e.style.textAlign {
        case .center: dx = ((content.width - box.size.width) / 2).rounded()
        case .end: dx = content.width - box.size.width
        default: dx = 0
        }
        let dy = max(0, ((content.height - box.size.height) / 2).rounded())
        return CGPoint(x: local.x - content.minX - max(0, dx), y: local.y - content.minY - dy)
    }

    func selectableText(at p: CGPoint) -> (Element, TextBox, CGPoint)? {
        guard let (e, _) = hitTextInteraction(at: p, matching: { $0.kind == .text && $0.style.selectable }), let box = textBox(e) else { return nil }
        let local = textPoint(e, box, root: p)
        guard local.x >= 0, local.y >= 0, local.x <= box.size.width, local.y <= box.size.height else { return nil }
        return (e, box, local)
    }

    public var selectedTextRange: NSRange? {
        guard textSelectionPermitted, textSelection.hasSelection, textSelection.range.length > 0 else { return nil }
        return textSelection.range
    }

    public var selectedText: String? {
        guard let range = selectedTextRange, let element = textSelection.element, let box = textBox(element),
              range.upperBound <= box.string.length else { return nil }
        return box.string.substring(with: range)
    }

    public var selectedSpans: LoomRichText? {
        guard let range = selectedTextRange, let element = textSelection.element, let box = textBox(element) else { return nil }
        return box.selectedSpans(range)
    }

    func selectionColor(for element: Element) -> CGColor {
        if window?.isKeyWindow == false { return NSColor.lightGray.cgColor }
        return textSelectionColor?(element) ?? theme.colorOrNil(.token("selection")) ?? theme.color(.token("accent"), default: "accent").copy(alpha: 0.3) ?? NSColor.selectedTextBackgroundColor.cgColor
    }

    public func setTextSelection(_ e: Element?, _ range: NSRange) {
        guard e == nil || textSelectionPermitted else { return }
        if let e, range.location != NSNotFound {
            guard let box = textBox(e), range.location >= 0, range.location <= box.string.length,
                  range.length >= 0, range.length <= box.string.length - range.location else { return }
        }
        let previous = textSelection.element
        textSelection.element = range.location == NSNotFound ? nil : e
        textSelection.range = textSelection.element == nil ? NSRange(location: NSNotFound, length: 0) : range
        textSelection.string = textSelection.element.flatMap { textBox($0)?.string } ?? ""
        renderer.selectionHolder = textSelection.element
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let previous = previous, previous !== textSelection.element {
            (previous.renderObject as? TextLayer)?.selection = nil
        }
        if let e = textSelection.element {
            (e.renderObject as? TextLayer)?.selection = (textSelection.range, selectionColor(for: e))
        }
    }

    func dropStaleTextSelection() {
        guard let box = textSelection.element?.textLayout as? TextBox, !box.string.isEqual(textSelection.string) else { return }
        setTextSelection(nil, NSRange(location: NSNotFound, length: 0))
    }

    func preservesSelection(on target: Element) -> Bool {
        guard let preserve = preservesTextSelectionOnPress, let element = textSelection.element,
              hasTextSelection(in: element) else { return false }
        return preserve(element, target)
    }

    public func hasTextSelection(in element: Element) -> Bool {
        textSelectionPermitted && textSelection.element === element && textSelection.hasSelection && textSelection.range.length > 0
    }

    public func clearTextSelection(in element: Element) {
        guard textSelection.element === element || textSelection.anchorElement === element else { return }
        clearTextSelection()
    }

    public func clearTextSelection() {
        textSelection.anchor = nil
        textSelection.anchorElement = nil
        guard textSelection.element != nil else { return }
        setTextSelection(nil, NSRange(location: NSNotFound, length: 0))
    }

    func refreshSelectionColor() {
        guard textSelectionPermitted else { clearTextSelection(); return }
        guard let e = textSelection.element else { return }
        (e.renderObject as? TextLayer)?.selection = (textSelection.range, selectionColor(for: e))
    }

    func observeKeyWindow(_ window: NSWindow?) {
        if let observed = textSelection.observedWindow, observed !== window {
            LoomWindowActivity.shared.detach(self, from: observed)
        }
        textSelection.observedWindow = window
        guard let window = window else { return }
        LoomWindowActivity.shared.attach(self, to: window)
        refreshSpoilerPlayback()
        syncInactivePause()
        syncWindowMaterials()
    }

    func windowKeyChanged() {
        refreshSelectionColor()
        refreshSpoilerPlayback()
        syncInactivePause()
        syncWindowMaterials()
    }

    func selectionMouseDown(_ event: NSEvent, _ p: CGPoint) -> Bool {
        guard textSelectionPermitted else {
            clearTextSelection()
            return false
        }
        let shift = event.modifierFlags.contains(.shift)
        if !shift { clearTextSelection() }
        guard let (e, box, local) = selectableText(at: p),
              !usesNativeParagraphTextInteraction || !e.style.disabled else { return false }
        let line = box.findIndex(local)
        guard line != -1, !box.isOutsideText(local, line: line, nativeParagraph: usesNativeParagraphTextInteraction) else { return false }
        if !usesNativeParagraphTextInteraction || !shift { window?.makeFirstResponder(self) }
        if shift { return true }
        textSelection.anchorElement = e
        textSelection.anchor = local
        textSelection.downLocation = event.locationInWindow
        return true
    }

    func selectionMouseDragged(_ event: NSEvent) -> Bool {
        guard textSelectionPermitted else {
            clearTextSelection()
            return false
        }
        guard let e = textSelection.anchorElement, let anchor = textSelection.anchor, let box = textBox(e) else { return false }
        if let down = textSelection.downLocation {
            let old = (ceil(down.x), ceil(down.y))
            let new = (ceil(event.locationInWindow.x), round(event.locationInWindow.y))
            if abs(old.0 - new.0) <= 1 && abs(old.1 - new.1) <= 1 { return true }
            textSelection.downLocation = nil
        }
        let current = textPoint(e, box, root: convert(event.locationInWindow, from: nil))
        if event.clickCount == 2, e.style.selectWhole {
            setTextSelection(e, NSRange(location: 0, length: box.string.length))
            return true
        }
        setTextSelection(e, box.selectedRange(start: anchor, current: current, byWord: event.clickCount == 2))
        return true
    }

    func selectionMouseUp(_ event: NSEvent) -> Bool {
        guard textSelectionPermitted else {
            clearTextSelection()
            return false
        }
        let p = convert(event.locationInWindow, from: nil)
        let anchored = textSelection.anchorElement
        let pressed = textSelection.anchor
        textSelection.anchor = nil
        textSelection.anchorElement = nil
        textSelection.downLocation = nil
        if event.clickCount >= 2,
           let e = anchored ?? (usesNativeParagraphTextInteraction ? selectableText(at: p)?.0 : nil),
           let box = textBox(e) {
            let local = textPoint(e, box, root: p)
            if event.clickCount == 2, let pressed, textSelection.element === e, textSelection.range.length > 0,
               box.wordRange(at: pressed, nativeParagraph: usesNativeParagraphTextInteraction) != box.wordRange(at: local, nativeParagraph: usesNativeParagraphTextInteraction) {
                return true
            }
            let range = event.clickCount == 3 ? box.paragraphRange(at: local, nativeParagraph: usesNativeParagraphTextInteraction) :
                (e.style.selectWhole ? NSRange(location: 0, length: box.string.length) : box.wordRange(at: local, nativeParagraph: usesNativeParagraphTextInteraction))
            if let range = range { setTextSelection(e, range) }
            return true
        }
        if event.clickCount == 1, event.modifierFlags.contains(.shift), textSelection.hasSelection, let e = textSelection.element, let box = textBox(e) {
            if anchored == nil, isTextInteractionOccluded(at: p, matching: { $0 === e }) {
                return false
            }
            var range = textSelection.range
            let index = box.findCharacterIndex(textPoint(e, box, root: p), nativeParagraph: usesNativeParagraphTextInteraction, allowsEnd: true)
            if index >= 0, index < range.location {
                range.length += range.location - index
                range.location = index
            } else if index > range.location + range.length {
                range.length = index - range.location
            }
            setTextSelection(e, range)
            return true
        }
        return textSelection.hasSelection || anchored != nil
    }

    var freezesWindowParticles: Bool {
        guard let window else { return true }
        let foreground = window.isKeyWindow || !window.canBecomeKey
        let shown = (LoomFrameClock.assumeVisible || window.occlusionState.contains(.visible)) && !window.isMiniaturized
        return !(foreground && shown)
    }

    func refreshSpoilerPlayback() {
        renderer.dustFrozen = freezesWindowParticles
        refreshInlinePlayback()
    }

    var showsHostedLayers: Bool {
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        return LoomFrameClock.assumeVisible || window.occlusionState.contains(.visible)
    }

    func refreshInlinePlayback() {
        inlinePlaybackRuns &+= 1
        if renderer.tracksHostedGlass { refreshHostedGlass() }
        renderer.updateHostedVisibility()
        guard renderer.hasPlayableMedia else { return }
        guard let window, !isHiddenOrHasHiddenAncestor, let layer else {
            stopInlinePlayback()
            return
        }
        let windowVisible = LoomFrameClock.assumeVisible || window.occlusionState.contains(.visible)
        let foregroundWindow = LoomView.nativeEmojiPlayback
            ? (window.isKeyWindow || !window.canBecomeKey) && windowVisible
            : window.isKeyWindow
        let background = !foregroundWindow && renderer.playsInBackgroundWindow && windowVisible
        let playbackWindow = foregroundWindow || background
        renderer.backgroundPlayback = background
        guard playbackWindow || renderer.viewportPlaybackHosts.count > 0 else {
            stopInlinePlayback()
            return
        }
        let visible = visibleRect
        let attachedViewport = visible.isEmpty ? nil : layer.convert(visible, to: content)
        let scrolling = pacesHostedStartsWhileScrolling && renderer.hostedStartClock() - lastHostedScrollAt < LoomView.hostedStartHold
        let outrunsStarts = scrolling && hostedScrollSpeed * (LoomView.hostedStartDwell + LoomView.hostedStartLead) > max(visible.width, visible.height)
        renderer.hostedStartDwell = scrolling ? LoomView.hostedStartDwell : 0
        renderer.hostedScrollVelocity = scrolling ? hostedScrollVelocity : .zero
        renderer.hostedStartBudget = outrunsStarts ? 0 : scrolling ? LoomView.hostedStartsPerScrollPass : Int.max
        renderer.heldHostedStarts = false
        if !renderer.nativePlayback.isEmpty { updateNativePlayback(visible: playbackWindow ? visible : nil) }
        renderer.updateInlinePlayback(visible: playbackWindow ? attachedViewport : nil, attachedViewport: attachedViewport)
        if renderer.heldHostedStarts, !hostedStartRetryScheduled {
            hostedStartRetryScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + LoomView.hostedStartDwell + 0.02) { [weak self] in
                guard let self else { return }
                self.hostedStartRetryScheduled = false
                self.refreshInlinePlayback()
            }
        }
    }

    private func stopInlinePlayback() {
        renderer.backgroundPlayback = false
        if !renderer.nativePlayback.isEmpty { updateNativePlayback(visible: nil) }
        renderer.updateInlinePlayback(visible: nil)
    }

    func updateNativePlayback(visible: CGRect?) {
        let dwell = visible == nil ? 0 : renderer.hostedStartDwell
        let now = dwell > 0 ? renderer.hostedStartClock() : 0
        var budget = renderer.hostedStartBudget
        for (id, slot) in renderer.nativePlayback {
            guard let control = slot.control else {
                renderer.nativePlayback[id] = nil
                continue
            }
            var playable = false
            var leaves = false
            if let visible, !renderer.backgroundPlayback || control.playsInBackgroundWindow {
                let view = control.view
                if view.window != nil, !view.isHidden, view.superview != nil {
                    let rect = view.convert(view.bounds, to: self)
                    let area = slot.playing && dwell == 0 ? visible.insetBy(dx: -visible.width * 0.5, dy: -max(200, visible.height * 0.5)) : visible
                    playable = rect.intersects(area)
                    if playable, control.clipsToScrollViewport, let e = slot.element, let viewport = horizontalViewport(of: e) { playable = rect.intersects(viewport) }
                    if playable, dwell > 0, !slot.playing { leaves = renderer.leavesBeforeFirstFrame(rect, visible: visible) }
                }
            }
            if !playable { slot.visibleSince = 0 }
            guard playable != slot.playing else { continue }
            if playable && budget < Int.max {
                if slot.visibleSince == 0 { slot.visibleSince = now }
                guard now - slot.visibleSince >= dwell, budget > 0, !leaves else {
                    renderer.heldHostedStarts = true
                    continue
                }
                budget -= 1
            }
            slot.playing = playable
            control.setPlayable(playable)
        }
        renderer.hostedStartBudget = budget
    }

    private func horizontalViewport(of e: Element) -> CGRect? {
        var viewport: CGRect?
        var ancestor = e.parent
        while let x = ancestor {
            ancestor = x.parent
            guard x.kind == .hscroll, !x.style.pager, let rect = renderer.layerFrameInRoot(x) else { continue }
            viewport = viewport.map { $0.intersection(rect) } ?? rect
        }
        return viewport
    }

    func noteHostedScroll(_ offset: CGPoint) {
        guard offset != hostedScrollOffset else { return }
        let now = renderer.hostedStartClock()
        let elapsed = now - lastHostedScrollAt
        if let previous = hostedScrollOffset, elapsed < LoomView.hostedStartHold {
            let interval = max(CGFloat(elapsed), 0.004)
            let velocity = CGPoint(x: (offset.x - previous.x) / interval, y: (offset.y - previous.y) / interval)
            hostedScrollVelocity = CGPoint(x: (hostedScrollVelocity.x + velocity.x) / 2, y: (hostedScrollVelocity.y + velocity.y) / 2)
            hostedScrollSpeed = hypot(hostedScrollVelocity.x, hostedScrollVelocity.y)
        } else {
            hostedScrollVelocity = .zero
            hostedScrollSpeed = 0
        }
        hostedScrollOffset = offset
        lastHostedScrollAt = now
    }

    static let hostedStartHold: CFTimeInterval = 0.15
    static let hostedStartLead: CFTimeInterval = 0.2
    static let hostedStartDwell: CFTimeInterval = 0.08
    static let hostedStartsPerScrollPass = 4

    public static var nativeEmojiPlayback = ProcessInfo.processInfo.environment["TG_LOOM_NATIVE_EMOJI"] != "0"

    func refreshHostedGlass() {
        guard window != nil, !isHiddenOrHasHiddenAncestor, let layer else { return }
        let visible = visibleRect
        guard !visible.isEmpty else { return }
        renderer.updateHostedGlass(visible: layer.convert(visible, to: content))
    }

    func scheduleInlinePlayback() {
        inlinePlaybackScheduledRuns = inlinePlaybackRuns
        guard !inlinePlaybackScheduled else { return }
        inlinePlaybackScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.inlinePlaybackScheduled = false
            guard self.inlinePlaybackRuns == self.inlinePlaybackScheduledRuns else { return }
            self.refreshInlinePlayback()
        }
    }

    func spoiler(at p: CGPoint) -> TextLayer? {
        spoilerHit(at: p)?.layer
    }

    func spoilerHit(at p: CGPoint) -> (element: Element, layer: TextLayer)? {
        guard pointerCensus.contains(.markupText), let (e, local) = hitTextInteraction(at: p, matching: { $0.kind == .text && !$0.style.disabled && TextSystem.hasMarkup($0) }), let box = e.textLayout as? TextBox, !box.spoilers.isEmpty, let layer = e.renderObject as? TextLayer, !layer.revealed else { return nil }
        let o = TextLayer.origin(box, bounds: CGRect(origin: .zero, size: e.frame.size), inset: e.style.padding, align: e.style.textAlign)
        return box.spoiler(at: CGPoint(x: local.x - o.x, y: local.y - o.y)) ? (e, layer) : nil
    }

    func revealSpoiler(_ hit: (element: Element, layer: TextLayer)) {
        hit.layer.reveal()
        guard let (owner, action) = textActionHandler(hit.element) else { return }
        let size = hit.element.frame.size
        runtime.perform(action: action, on: owner, arguments: [
            .string("reveal"), .string("spoiler"), .null, .double(0), .double(0), .double(Double(size.width)), .double(Double(size.height))
        ])
    }

    public func concealsSpoiler(at point: CGPoint) -> Bool {
        spoiler(at: point) != nil
    }

    func textCursor(at p: CGPoint) -> NSCursor? {
        if spoiler(at: p) != nil { return .pointingHand }
        if let cursor = textActionCursor(at: p) { return cursor }
        if link(at: p) != nil { return .pointingHand }
        if lazyField(at: p) != nil { return .iBeam }
        guard pointerCensus.contains(.selectableText), let (e, _) = hitTextInteraction(at: p, matching: { $0.kind == .text && $0.style.selectable }), let box = textBox(e) else { return nil }
        let local = textPoint(e, box, root: p)
        guard local.x >= 0, local.y >= 0, local.x <= box.size.width, local.y <= box.size.height else { return nil }
        return .iBeam
    }

    public var selectedAttributedText: NSAttributedString? {
        guard textSelectionPermitted, textSelection.hasSelection, let e = textSelection.element, let box = textBox(e) else { return nil }
        let r = textSelection.range
        guard r.location + r.length <= box.string.length, r.length > 0 else { return nil }
        return attributedText(in: r, element: e, box: box)
    }

    @objc func copy(_ sender: Any?) {
        if documentTextInput?.performCommand(#selector(copy(_:)), sender: sender) == true { return }
        guard textSelectionPermitted else { return }
        if let hostedTextSelection {
            hostedTextSelection.copy()
            return
        }
        guard let text = selectedText else { return }
        if let copier = copyAttributedText, let attributed = selectedAttributedText, copier(attributed) { return }
        if copyText?(text) == true { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.declareTypes([.string], owner: nil)
        pb.setString(text, forType: .string)
    }
}
