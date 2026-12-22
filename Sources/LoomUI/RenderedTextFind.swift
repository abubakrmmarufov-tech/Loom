import AppKit
import CoreText
import LoomCore

public struct LoomRenderedTextID: Hashable {
    let generation: UUID
    let index: Int
}

public struct LoomRenderedTextSegment {
    public let id: LoomRenderedTextID
    public let text: String
    public let sourceRange: NSRange
}

public struct LoomRenderedTextMatch: Hashable {
    public let segmentID: LoomRenderedTextID
    public let range: NSRange

    init(segmentID: LoomRenderedTextID, range: NSRange) {
        self.segmentID = segmentID
        self.range = range
    }
}

public struct LoomRenderedTextSnapshot {
    public enum Omission: Hashable {
        case pendingUpdate
        case unrealizedContent
        case unsupportedContent
        case limitExceeded
    }

    public let generation: UUID
    public let segments: [LoomRenderedTextSegment]
    public let omissions: Set<Omission>
    public var isComplete: Bool { omissions.isEmpty }

    public func matches(_ query: String) -> [LoomRenderedTextMatch] {
        guard !query.isEmpty else { return [] }
        var matches: [LoomRenderedTextMatch] = []
        for segment in segments {
            let string = segment.text as NSString
            var start = 0
            while start < string.length {
                let range = string.range(of: query, options: .caseInsensitive, range: NSRange(location: start, length: string.length - start))
                guard range.location != NSNotFound, range.length > 0 else { break }
                matches.append(LoomRenderedTextMatch(segmentID: segment.id, range: range))
                start = NSMaxRange(range)
            }
        }
        return matches
    }
}

struct LoomFindGlyph {
    let range: NSRange
    let rect: CGRect
    let line: Int
}

struct LoomFindGlyphGroup {
    private var glyphs: [LoomFindGlyph] = []
    private var inSourceOrder = true

    mutating func append(_ glyph: LoomFindGlyph) {
        if let last = glyphs.last, last.range.location > glyph.range.location || NSMaxRange(last.range) > NSMaxRange(glyph.range) {
            inSourceOrder = false
        }
        glyphs.append(glyph)
    }

    func forEachSegment(_ visit: (NSRange, LoomFindGlyphGroup) -> Void) {
        guard let first = glyphs.first else { return }
        var available = IndexSet()
        var span = first.range
        for glyph in glyphs.dropFirst() {
            if glyph.range.location > NSMaxRange(span) || NSMaxRange(glyph.range) < span.location {
                available.insert(integersIn: span.location..<NSMaxRange(span))
                span = glyph.range
            } else {
                span = NSUnionRange(span, glyph.range)
            }
        }
        if available.isEmpty {
            visit(span, self)
            return
        }
        available.insert(integersIn: span.location..<NSMaxRange(span))
        let ranges = Array(available.rangeView)
        var grouped = Array(repeating: LoomFindGlyphGroup(), count: ranges.count)
        for glyph in glyphs {
            var lower = 0, upper = ranges.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if ranges[middle].upperBound <= glyph.range.location { lower = middle + 1 } else { upper = middle }
            }
            if grouped.indices.contains(lower) { grouped[lower].append(glyph) }
        }
        for (index, range) in ranges.enumerated() {
            let sourceRange = NSRange(location: range.lowerBound, length: range.count)
            visit(sourceRange, grouped[index])
        }
    }

    func visibleGlyphs(in range: NSRange) -> [LoomFindGlyph] {
        guard range.length > 0 else { return [] }
        guard inSourceOrder else {
            return glyphs.filter { NSIntersectionRange($0.range, range).length > 0 && $0.rect.width > 0 }
        }
        var lower = 0
        var upper = glyphs.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if NSMaxRange(glyphs[middle].range) <= range.location {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        let end = NSMaxRange(range)
        return glyphs[lower...].prefix { $0.range.location < end }.filter { $0.rect.width > 0 }
    }
}

extension TextBox {
    static func clusterEnds(in line: CTLine) -> [Int: Int] {
        var result: [Int: Int] = [:]
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
            let range = CTRunGetStringRange(run)
            let boundaries = Array(Set(indices + [range.location + range.length])).sorted()
            for (start, end) in zip(boundaries, boundaries.dropFirst()) { result[start] = end }
        }
        return result
    }

    func forEachFindGlyph(revealed: Bool, color: CGColor, budget: inout Int, _ visit: (LoomFindGlyph) -> Void) {
        var truncatedClusterEnds: [Int: Int] = [:]
        if let source = truncationSource {
            let count = CTLineGetGlyphCount(source)
            guard count <= budget else { budget = -1; return }
            budget -= count
            truncatedClusterEnds = Self.clusterEnds(in: source)
        }
        let length = string.length
        var excluded = IndexSet()
        for range in emojis.map(\.range) + images.map(\.range) + (revealed ? [] : spoilers) {
            let clipped = NSIntersectionRange(range, NSRange(location: 0, length: length))
            if clipped.length > 0 { excluded.insert(integersIn: clipped.location..<NSMaxRange(clipped)) }
        }
        let hasExclusions = !excluded.isEmpty
        for (lineIndex, line) in lines.enumerated() {
            guard origins.indices.contains(lineIndex) else { continue }
            let origin = origins[lineIndex]
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                guard count <= budget else { budget = -1; return }
                budget -= count
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard attributes[LoomCoreTextBackend.truncationTokenKey.rawValue as NSString] == nil, (runInk(attributes) ?? color).alpha > 0 else { continue }
                var indices = [CFIndex](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                var advances = [CGSize](repeating: .zero, count: count)
                CTRunGetStringIndices(run, CFRange(location: 0, length: count), &indices)
                CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
                CTRunGetAdvances(run, CFRange(location: 0, length: count), &advances)
                let runRange = CTRunGetStringRange(run)
                let runEnd = runRange.location + runRange.length
                let ordered = indices[0] >= runRange.location && indices[count - 1] < runEnd
                    && (1..<count).allSatisfy { indices[$0 - 1] < indices[$0] }
                var ends: [Int: Int] = [:]
                if !ordered {
                    let boundaries = Array(Set(indices + [runEnd])).sorted()
                    ends = Dictionary(uniqueKeysWithValues: zip(boundaries, boundaries.dropFirst()))
                }
                var ascent: CGFloat = 0, descent: CGFloat = 0
                CTRunGetTypographicBounds(run, CFRange(location: 0, length: count), &ascent, &descent, nil)
                for i in indices.indices {
                    let start = indices[i]
                    let localEnd = ordered ? (i + 1 < count ? indices[i + 1] : runEnd) : ends[start]
                    guard let end = truncatedClusterEnds[start] ?? localEnd, start >= 0, end > start, end <= length,
                          !hasExclusions || !excluded.intersects(integersIn: start..<end) else { continue }
                    let range = NSRange(location: start, length: end - start)
                    let isReplacement = range.length == 1
                        ? string.character(at: start) == 0xfffc
                        : string.range(of: "\u{fffc}", range: range).location != NSNotFound
                    guard !isReplacement else { continue }
                    let x = positions[i].x, advance = advances[i].width
                    let rect = CGRect(x: origin.x + min(x, x + advance), y: origin.y - positions[i].y - ascent, width: abs(advance), height: ascent + descent)
                    guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite, rect.height > 0 else { continue }
                    visit(LoomFindGlyph(range: range, rect: rect, line: lineIndex))
                }
            }
        }
    }
}

final class LoomRenderedTextState {
    struct Entry {
        weak var element: Element?
        weak var layer: CALayer?
        weak var box: TextBox?
        let sourceRange: NSRange
        let glyphs: LoomFindGlyphGroup
        let flatGeneration: Int?
        let revealed: Bool
    }

    var generation = UUID()
    var entries: [Entry] = []
    var overlays: [CAShapeLayer] = []
    var notificationPending = false

    func entry(for match: LoomRenderedTextMatch) -> Entry? {
        let id = match.segmentID
        let range = match.range
        guard id.generation == generation, entries.indices.contains(id.index), range.location >= 0, range.length > 0 else { return nil }
        let entry = entries[id.index]
        guard range.location <= entry.sourceRange.length, range.length <= entry.sourceRange.length - range.location else { return nil }
        return entry
    }

    func clearHighlights() {
        for overlay in overlays { overlay.removeFromSuperlayer() }
        overlays.removeAll()
    }

    func invalidate() {
        generation = UUID()
        entries.removeAll()
        clearHighlights()
    }
}

extension LoomView {
    public func renderedTextSnapshot(maximumGlyphs: Int = 262_144) -> LoomRenderedTextSnapshot {
        precondition(Thread.isMainThread)
        let state = renderedTextState ?? LoomRenderedTextState()
        renderedTextState = state
        state.invalidate()
        var budget = min(max(0, maximumGlyphs), 1_048_576)
        guard !hasPendingUpdate else {
            return LoomRenderedTextSnapshot(generation: state.generation, segments: [], omissions: [.pendingUpdate])
        }
        return Self.collectRenderedText(runtime.root, rootLayer: layer, state: state, budget: &budget, hidden: isHiddenOrHasHiddenAncestor, theme: theme)
    }

    static func collectRenderedText(_ root: Element, rootLayer: CALayer?, state: LoomRenderedTextState, budget: inout Int, hidden: Bool, theme: LoomTheme) -> LoomRenderedTextSnapshot {
        var segments: [LoomRenderedTextSegment] = []
        var omissions: Set<LoomRenderedTextSnapshot.Omission> = []
        func visit(_ element: Element, flat: FlatLayer? = nil, offset: CGPoint = .zero) {
            guard budget >= 0, !element.style.hidden, element.style.opacity > 0 else { return }
            if element.isLazy, element.children.count < element.rowCount { omissions.insert(.unrealizedContent) }
            let ownFlat = element.renderObject as? FlatLayer
            let flat = ownFlat ?? flat
            let offset = ownFlat != nil ? CGPoint.zero : (element.kind.isTransparent ? offset : CGPoint(x: offset.x + element.frame.minX, y: offset.y + element.frame.minY))
            if element.kind == .text, let box = element.textLayout as? TextBox, !box.key.secret {
                let textLayer = element.renderObject as? TextLayer
                let layer: CALayer? = textLayer ?? flat
                if let layer, (textLayer?.displayedBox === box || (flat?.displayedGeneration == flat?.generation && flat?.paintedContents != nil)) {
                    if box.key.host != nil || textLayer?.roll != nil || textLayer?.letters != nil || textLayer?.morph != nil || textLayer?.shader != nil {
                        omissions.insert(.unsupportedContent)
                    } else if let clip = findClip(in: layer, root: rootLayer, viewport: false) {
                        let revealed = textLayer?.revealed == true
                        let bounds = textLayer?.bounds ?? CGRect(origin: .zero, size: element.frame.size)
                        let origin = TextLayer.origin(box, bounds: bounds, inset: element.style.padding, align: element.style.textAlign)
                        let translation = textLayer == nil ? offset : .zero
                        var group = LoomFindGlyphGroup()
                        box.forEachFindGlyph(revealed: revealed, color: textLayer?.color ?? theme.color(element.effectiveForeground, default: "text"), budget: &budget) { glyph in
                            let rect = glyph.rect.offsetBy(dx: origin.x + translation.x, dy: origin.y + translation.y)
                            let visible: CGRect
                            if rect.width == 0 {
                                guard clip.contains(CGPoint(x: rect.minX, y: rect.midY)) else { return }
                                visible = rect
                            } else {
                                visible = rect.intersection(clip)
                                guard !visible.isEmpty, !visible.isNull else { return }
                            }
                            group.append(LoomFindGlyph(range: glyph.range, rect: visible, line: glyph.line))
                        }
                        group.forEachSegment { sourceRange, glyphs in
                            let id = LoomRenderedTextID(generation: state.generation, index: state.entries.count)
                            segments.append(LoomRenderedTextSegment(id: id, text: box.string.substring(with: sourceRange), sourceRange: sourceRange))
                            state.entries.append(LoomRenderedTextState.Entry(element: element, layer: layer, box: box, sourceRange: sourceRange,
                                glyphs: glyphs, flatGeneration: textLayer == nil ? flat?.generation : nil, revealed: revealed))
                        }
                    } else {
                        omissions.insert(.unsupportedContent)
                    }
                } else if !box.string.isEqual(to: "") {
                    omissions.insert(.unrealizedContent)
                }
            }
            if element.kind == .text, element.textLayout == nil, element.style.secretText.isEmpty {
                omissions.insert(.unrealizedContent)
            }
            for child in element.children where element.hostsChosenAlternative(child) {
                visit(child, flat: flat, offset: flat == nil ? .zero : offset)
            }
        }
        if !hidden { visit(root) }
        if budget < 0 { omissions.insert(.limitExceeded) }
        return LoomRenderedTextSnapshot(generation: state.generation, segments: segments, omissions: omissions)
    }

    public func isCurrent(_ snapshot: LoomRenderedTextSnapshot) -> Bool {
        precondition(Thread.isMainThread)
        return !hasPendingUpdate && renderedTextState?.generation == snapshot.generation
    }

    public func rects(for match: LoomRenderedTextMatch) -> [CGRect] {
        precondition(Thread.isMainThread)
        guard let entry = findEntry(match), let layer = entry.layer, let root = self.layer,
              let clip = findClip(in: layer, viewport: true) else { return [] }
        let presented = layer.presentation() ?? layer
        let destination = root.presentation() ?? root
        return clippedFindRects(match, entry: entry, clip: clip).compactMap {
            let rect = presented.convert($0, to: destination).intersection(bounds)
            return rect.isNull || rect.isEmpty ? nil : rect
        }
    }

    @discardableResult
    public func reveal(_ match: LoomRenderedTextMatch) -> Bool {
        precondition(Thread.isMainThread)
        guard let entry = findEntry(match), let layer = entry.layer else { return false }
        let rects = findRects(match, entry: entry)
        guard let first = rects.first else { return false }
        var verticalBounds = rects.dropFirst().reduce(first) { $0.union($1) }
        var ancestors: [Element] = []
        var parent = entry.element?.parent
        while let element = parent {
            if element.kind.isScroll { ancestors.append(element) }
            parent = element.parent
        }
        for scroll in ancestors {
            guard let scrollLayer = scroll.renderObject as? ScrollLayer else { return false }
            var target = layer.convert(scroll.kind == .scroll ? verticalBounds : first, to: scrollLayer.content)
            if scroll.kind == .scroll {
                let geometry = LoomRevealGeometry(viewport: scroll.frame.height, insetTop: scroll.contentInsetTop, insetBottom: scroll.contentInsetBottom, contentHeight: scroll.contentSize.height, scale: renderer.scale)
                if target.height > geometry.viewport - geometry.insetBottom {
                    verticalBounds = first
                    target = layer.convert(first, to: scrollLayer.content)
                }
                if let y = geometry.centeredOffset(rowY: target.minY, rowHeight: target.height) { self.scroll(scroll, toOffset: y, animated: false) }
            } else {
                let x = min(max(0, target.midX - scroll.frame.width / 2), max(0, scroll.contentSize.width - scroll.frame.width))
                self.scroll(scroll, byX: x - scroll.scrollOffset.x)
            }
        }
        return true
    }

    @discardableResult
    public func setFindHighlights(_ matches: [LoomRenderedTextMatch], selected: LoomRenderedTextMatch? = nil, color: CGColor, selectedColor: CGColor) -> Bool {
        precondition(Thread.isMainThread)
        guard let state = renderedTextState else { return matches.isEmpty && selected == nil }
        state.clearHighlights()
        guard matches.allSatisfy({ state.entry(for: $0) != nil }) else { return false }
        if let selected, !matches.contains(selected) { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var paths: [ObjectIdentifier: (CALayer, CGMutablePath, CGMutablePath)] = [:]
        var remaining = matches[...]
        while let first = remaining.first {
            guard let entry = findEntry(first), let layer = entry.layer, let root = self.layer else { return false }
            let group = remaining.prefix { $0.segmentID == first.segmentID }
            remaining = remaining.dropFirst(group.count)
            guard let clip = findClip(in: layer, viewport: true) else { continue }
            let presented = layer.presentation() ?? layer
            let destination = root.presentation() ?? root
            let key = ObjectIdentifier(layer)
            for match in group {
                let rects = clippedFindRects(match, entry: entry, clip: clip)
                guard rects.contains(where: { !presented.convert($0, to: destination).intersection(bounds).isEmpty }) else { continue }
                let pathsForLayer = paths[key] ?? (layer, CGMutablePath(), CGMutablePath())
                let path = match == selected ? pathsForLayer.2 : pathsForLayer.1
                for rect in rects { path.addRect(rect) }
                paths[key] = pathsForLayer
            }
        }
        for (_, (layer, normal, active)) in paths {
            for (path, fill) in [(normal, color), (active, selectedColor)] where !path.isEmpty {
                let overlay = CAShapeLayer()
                overlay.actions = ["path": NSNull(), "fillColor": NSNull(), "position": NSNull(), "bounds": NSNull()]
                overlay.path = path
                overlay.fillColor = fill
                layer.addSublayer(overlay)
                state.overlays.append(overlay)
            }
        }
        return true
    }

    public func clearFindHighlights() {
        precondition(Thread.isMainThread)
        renderedTextState?.clearHighlights()
    }

    func invalidateRenderedText() {
        accessibilityGroupContext = nil
        guard let state = renderedTextState else { return }
        state.invalidate()
        guard !state.notificationPending, onRenderedTextInvalidated != nil else { return }
        state.notificationPending = true
        DispatchQueue.main.async { [weak self, weak state] in
            guard let self, let state, self.renderedTextState === state else { return }
            state.notificationPending = false
            self.onRenderedTextInvalidated?()
        }
    }

    private func findEntry(_ match: LoomRenderedTextMatch) -> LoomRenderedTextState.Entry? {
        guard !hasPendingUpdate, !isHiddenOrHasHiddenAncestor, let entry = renderedTextState?.entry(for: match),
              let element = entry.element, let layer = entry.layer, let box = entry.box, element.textLayout as? TextBox === box else { return nil }
        if let text = layer as? TextLayer {
            guard text.owner === element, text.displayedBox === box, text.revealed == entry.revealed else { return nil }
        } else if let flat = layer as? FlatLayer {
            guard flat.generation == entry.flatGeneration, flat.displayedGeneration == flat.generation else { return nil }
        } else { return nil }
        return findClip(in: layer, viewport: false) == nil ? nil : entry
    }

    private func clippedFindRects(_ match: LoomRenderedTextMatch, entry: LoomRenderedTextState.Entry, clip: CGRect) -> [CGRect] {
        findRects(match, entry: entry).compactMap {
            let rect = $0.intersection(clip)
            return rect.isEmpty || rect.isNull ? nil : rect
        }
    }

    private func findRects(_ match: LoomRenderedTextMatch, entry: LoomRenderedTextState.Entry) -> [CGRect] {
        let range = NSRange(location: entry.sourceRange.location + match.range.location, length: match.range.length)
        let glyphs = entry.glyphs.visibleGlyphs(in: range)
            .sorted { $0.line == $1.line ? $0.rect.minX < $1.rect.minX : $0.line < $1.line }
        var result: [CGRect] = []
        var previousLine: Int?
        for glyph in glyphs {
            if previousLine == glyph.line, let last = result.last, glyph.rect.minX <= last.maxX + 0.5 {
                result[result.count - 1] = last.union(glyph.rect)
            } else { result.append(glyph.rect) }
            previousLine = glyph.line
        }
        return result
    }

    private func findClip(in source: CALayer, viewport: Bool) -> CGRect? {
        Self.findClip(in: source, root: layer, viewport: viewport)
    }

    private static func findClip(in source: CALayer, root: CALayer?, viewport: Bool) -> CGRect? {
        guard let root else { return nil }
        var clip = source is TextLayer ? source.bounds.insetBy(dx: -TextLayer.outset.width, dy: -TextLayer.outset.height) : source.bounds
        var current: CALayer? = source
        var scrollable = false
        while let ancestor = current {
            guard !ancestor.isHidden, ancestor.opacity > 0, ancestor.mask == nil,
                  (ancestor as? LoomLayer)?.shader == nil, (ancestor as? LoomLayer)?.hasFilters != true,
                  CATransform3DIsAffine(ancestor.transform), CATransform3DIsIdentity(ancestor.sublayerTransform) else { return nil }
            let scroll = ancestor is ScrollLayer
            if scroll { scrollable = true }
            if ancestor.masksToBounds && (viewport || (!scroll && !(ancestor === root && scrollable))) {
                guard ancestor.cornerRadius == 0 else { return nil }
                let from = viewport ? (ancestor.presentation() ?? ancestor) : ancestor
                let to = viewport ? (source.presentation() ?? source) : source
                let zero = from.convert(CGPoint.zero, to: to)
                let x = from.convert(CGPoint(x: 1, y: 0), to: to)
                let y = from.convert(CGPoint(x: 0, y: 1), to: to)
                guard abs(x.y - zero.y) < 0.0001, abs(y.x - zero.x) < 0.0001 else { return nil }
                clip = clip.intersection(from.convert(ancestor.bounds, to: to))
            }
            if ancestor === root { return clip }
            current = ancestor.superlayer
        }
        return nil
    }
}
