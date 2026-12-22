import AppKit
import LoomCore

public struct LoomTextFindProjection {
    public var localize: ((String, [Value]) -> String?)?
    public var evaluate: ((String, [Value]) -> Value?)?
    public var image: ((String) -> CGImage?)?

    public init(localize: ((String, [Value]) -> String?)? = nil, evaluate: ((String, [Value]) -> Value?)? = nil, image: ((String) -> CGImage?)? = nil) {
        self.localize = localize
        self.evaluate = evaluate
        self.image = image
    }
}

public struct LoomTextFindLocation: Hashable {
    fileprivate let list: ObjectIdentifier
    fileprivate let key: Value
    fileprivate let path: [Int]
    fileprivate let range: NSRange
    fileprivate let text: String
}

public struct LoomLazyTextMatch: Hashable {
    fileprivate let search: UUID
    fileprivate let index: Int
}

public final class LoomLazyTextSearch {
    public enum Status: Equatable {
        case searching
        case complete
        case incomplete
        case invalidated
        case cancelled
    }

    public private(set) var status: Status = .searching
    public private(set) var matches: [LoomLazyTextMatch] = []
    public private(set) var processedRows = 0
    public var isCurrent: Bool {
        precondition(Thread.isMainThread)
        return validate()
    }
    public let totalRows: Int

    private struct Result {
        let key: Value
        let row: Int
        let path: [Int]
        let range: NSRange
        let text: String
    }

    private let id = UUID()
    private weak var view: LoomView?
    private weak var list: Element?
    private weak var runtime: LoomRuntime?
    private let state: [Value]
    private let stateNames: [String]
    private let width: CGFloat
    private let themeIdentity: Int
    private let displayOrder: [Int]?
    private let visibilityGeneration: UInt64
    private let viewSize: CGSize
    private let query: String
    private let projection: LoomTextFindProjection
    private var results: [Result] = []
    private var omitted = false
    private var retainsSelection = true
    private var remainingGlyphs = 1_048_576
    private let maximumResults = 16_384

    fileprivate init(view: LoomView, list: Element, query: String, projection: LoomTextFindProjection) {
        self.view = view
        self.list = list
        self.runtime = view.runtime
        self.stateNames = view.runtime.textProjectionSlots(for: list).map { view.runtime.document.state[$0].name }
        self.state = stateNames.map { view.runtime.value(of: $0) ?? .null }
        self.width = list.layoutParent!.frame.width - list.layoutParent!.style.padding.horizontal
        self.themeIdentity = view.theme.identity
        self.displayOrder = list.displayOrder
        self.visibilityGeneration = view.textVisibilityGeneration
        self.viewSize = view.bounds.size
        self.totalRows = list.rowCount
        self.query = query
        self.projection = projection
        view.activeTextSearches += 1
        if query.isEmpty { status = .complete }
    }

    public func location(of match: LoomLazyTextMatch) -> LoomTextFindLocation? {
        precondition(Thread.isMainThread)
        guard match.search == id, results.indices.contains(match.index), let list else { return nil }
        let result = results[match.index]
        return LoomTextFindLocation(list: ObjectIdentifier(list), key: result.key, path: result.path, range: result.range, text: result.text)
    }

    public func match(at location: LoomTextFindLocation) -> LoomLazyTextMatch? {
        precondition(Thread.isMainThread)
        guard validate(), let list, ObjectIdentifier(list) == location.list,
              let index = results.firstIndex(where: { $0.key == location.key && $0.path == location.path && $0.range == location.range && $0.text == location.text }) else { return nil }
        return matches[index]
    }

    public func cancel() {
        precondition(Thread.isMainThread)
        status = .cancelled
        releaseSelection()
        results.removeAll()
        matches.removeAll()
    }

    public func advance(maximumRows: Int = 8) {
        precondition(Thread.isMainThread)
        guard status == .searching, validate(), let view, let list, let runtime else { return }
        let end = min(totalRows, processedRows + min(max(1, maximumRows), 64))
        let first = processedRows
        let deadline = CACurrentMediaTime() + 0.008
        let batch = LoomRuntime.TextProjectionBatch(runtime)
        while processedRows < end {
            if processedRows > first, CACurrentMediaTime() >= deadline { return }
            let index = processedRows
            processedRows += 1
            guard remainingGlyphs > 0, results.count < maximumResults else { omitted = true; status = .incomplete; return }
            let environment = LoomFindProjectionEnvironment(functions: runtime.document.functions, projection: projection, live: runtime.environment)
            guard let projected = runtime.projectLazyRow(list, index: index, environment: environment, maximumElements: 2048, batch: batch), !environment.unsupported else {
                omitted = true
                continue
            }
            let root = projected.runtime.root!
            guard supports(root) else { omitted = true; continue }
            var projectionTheme = view.theme
            projectionTheme.images = projection.image
            projectionTheme.prefetchImages = nil
            projectionTheme.wallpaperProvider = nil
            projectionTheme.hostTextContentFilter = nil
            let textSystem = TextSystem(theme: projectionTheme)
            textSystem.sharedBoxes = nil
            textSystem.scale = view.renderer.scale
            let layout = LayoutEngine(measurer: textSystem)
            let size = layout.size(root, CGSize(width: width, height: .infinity))
            guard size.width.isFinite, size.height.isFinite, size.height > 0, size.height <= 32_768 else { omitted = true; continue }
            layout.place(root, CGRect(x: 0, y: 0, width: width, height: size.height))
            let layer = CALayer()
            layer.bounds = CGRect(x: 0, y: 0, width: width, height: size.height)
            let renderer = Renderer(theme: projectionTheme, root: layer)
            renderer.scale = view.renderer.scale
            renderer.textSystem = textSystem
            renderer.flattenRows = false
            renderer.flattenDrawnBoxes = false
            renderer.createMargin = 32_768
            renderer.keepMargin = 32_768
            renderer.render(root, removed: [], animation: 0)
            if let live = list.lazyRows?[index] {
                copyReveals(from: live, to: projected.row)
            }
            let snapshotState = LoomRenderedTextState()
            let snapshot = LoomView.collectRenderedText(root, rootLayer: layer, state: snapshotState, budget: &remainingGlyphs, hidden: false, theme: view.theme)
            omitted = omitted || !snapshot.isComplete
            for match in snapshot.matches(query) {
                guard results.count < maximumResults else { omitted = true; break }
                let entry = snapshotState.entries[match.segmentID.index]
                guard let element = entry.element, let path = path(of: element, within: projected.row) else { omitted = true; continue }
                let range = NSRange(location: entry.sourceRange.location + match.range.location, length: match.range.length)
                guard let box = entry.box else { continue }
                results.append(Result(key: projected.row.key, row: index, path: path, range: range, text: box.string.substring(with: range)))
                matches.append(LoomLazyTextMatch(search: id, index: results.count - 1))
            }
            renderer.detach(root)
            if !validate() { return }
        }
        if processedRows == totalRows { status = omitted ? .incomplete : .complete }
    }

    @discardableResult
    public func reveal(_ match: LoomLazyTextMatch) -> LoomRenderedTextMatch? {
        precondition(Thread.isMainThread)
        guard validate(), match.search == id, results.indices.contains(match.index), let view, let list, let runtime else { return nil }
        let result = results[match.index]
        guard let index = runtime.lazyIndex(of: result.key, in: list, hint: result.row),
              let row = runtime.realize(list, row: index) else { return nil }
        view.updateNow()
        guard validate(), let top = row.layoutChildren.first else { return nil }
        var scroll = list.layoutParent
        while let ancestor = scroll, ancestor.kind != .scroll { scroll = ancestor.layoutParent }
        guard let scroll else { return nil }
        let frame = view.frameInRoot(top)
        let scrollFrame = view.frameInRoot(scroll)
        view.scroll(scroll, toOffset: frame.minY - scrollFrame.minY + scroll.scrollOffset.y - scroll.frame.height / 2, animated: false)
        view.updateNow()
        guard let element = element(at: result.path, within: row, realizing: true), let box = element.textLayout as? TextBox,
              result.range.upperBound <= box.string.length, box.string.substring(with: result.range) == result.text else { return nil }
        var ancestor = element.parent
        while let parent = ancestor {
            if parent.kind == .hscroll {
                let target = view.frameInRoot(element)
                let viewport = view.frameInRoot(parent)
                view.scroll(parent, byX: target.midX - viewport.midX)
                view.updateNow()
            }
            ancestor = parent.parent
        }
        let snapshot = view.renderedTextSnapshot()
        guard let rendered = renderedMatch(match, in: snapshot), view.reveal(rendered) else { return nil }
        return renderedMatch(match, in: view.renderedTextSnapshot())
    }

    public func renderedMatch(_ match: LoomLazyTextMatch, in snapshot: LoomRenderedTextSnapshot) -> LoomRenderedTextMatch? {
        precondition(Thread.isMainThread)
        guard validate(), match.search == id, results.indices.contains(match.index), let view, let list,
              view.isCurrent(snapshot), let state = view.renderedTextState else { return nil }
        let result = results[match.index]
        guard let row = list.lazyRows?[result.row], row.key == result.key,
              let element = element(at: result.path, within: row) else { return nil }
        for (index, entry) in state.entries.enumerated() where entry.element === element {
            if NSIntersectionRange(entry.sourceRange, result.range) == result.range,
               entry.box?.string.substring(with: result.range) == result.text {
                return LoomRenderedTextMatch(segmentID: LoomRenderedTextID(generation: snapshot.generation, index: index), range: NSRange(location: result.range.location - entry.sourceRange.location, length: result.range.length))
            }
        }
        return nil
    }

    private func releaseSelection() {
        guard retainsSelection else { return }
        retainsSelection = false
        view?.activeTextSearches -= 1
    }

    deinit {
        if retainsSelection {
            if Thread.isMainThread { view?.activeTextSearches -= 1 }
            else { DispatchQueue.main.async { [weak view] in view?.activeTextSearches -= 1 } }
        }
    }

    private func validate() -> Bool {
        guard status != .cancelled, status != .invalidated else { return false }
        guard let view, let list, let runtime, view.runtime === runtime, !view.hasPendingUpdate,
              !view.isHiddenOrHasHiddenAncestor, view.interactionHidden.isEmpty,
              view.theme.identity == themeIdentity,
              view.textVisibilityGeneration == visibilityGeneration, view.bounds.size == viewSize,
              !list.isInactiveAlternative, list.rowCount == totalRows, list.displayOrder == displayOrder, let parent = list.layoutParent,
              parent.frame.width - parent.style.padding.horizontal == width,
              stateNames.map({ runtime.value(of: $0) ?? .null }) == state else {
            status = .invalidated
            releaseSelection()
            matches.removeAll()
            results.removeAll()
            return false
        }
        var ancestor: Element? = list
        while let element = ancestor {
            guard !element.style.hidden, element.style.opacity > 0, !element.isPager else {
                status = .invalidated
                releaseSelection()
                matches.removeAll()
                results.removeAll()
                return false
            }
            if element === runtime.root { return true }
            ancestor = element.parent
        }
        status = .invalidated
        releaseSelection()
        matches.removeAll()
        results.removeAll()
        return false
    }

    private func supports(_ root: Element) -> Bool {
        var count = 0
        func visit(_ element: Element) -> Bool {
            count += 1
            guard count <= 2048 else { return false }
            switch element.kind {
            case .list, .hlist:
                break
            case .hscroll where !element.style.pager:
                break
            case .group, .bind, .conditional, .forEach, .vstack, .hstack, .zstack, .spacer, .rect, .circle, .divider, .text, .button, .svg, .slider, .radialProgress:
                break
            case .image, .media:
                guard let width = element.style.width, let height = element.style.height, width.isFinite, height.isFinite else { return false }
            default: return false
            }
            let style = element.style
            guard style.secretText.isEmpty, style.counter.isEmpty, style.roll == .null, !style.hasNonShapeEffects,
                  style.keyframes == nil, !style.aboveNatives, !style.belowNatives else { return false }
            if element.kind == .text, !style.spans.isNull {
                let spans = LoomSpans.parse(style.spans)
                guard spans.runs.allSatisfy({ $0.image == nil || projection.image?($0.image!) != nil }), LoomHostText.id(style.spans) == nil else { return false }
            }
            return element.children.allSatisfy(visit)
        }
        return visit(root)
    }

    private func copyReveals(from live: Element, to projected: Element) {
        if let source = live.renderObject as? TextLayer, let target = projected.renderObject as? TextLayer,
           source.revealed, source.keepsReveal(target.box) {
            target.revealForTextProjection()
        }
        guard live.children.count == projected.children.count else { return }
        for (source, target) in zip(live.children, projected.children) where source.node == target.node { copyReveals(from: source, to: target) }
    }

    private func path(of element: Element, within root: Element) -> [Int]? {
        if element === root { return [] }
        guard let parent = element.parent, let index = parent.children.firstIndex(where: { $0 === element }), let path = path(of: parent, within: root) else { return nil }
        return path + [index]
    }

    private func element(at path: [Int], within root: Element, realizing: Bool = false) -> Element? {
        var current = root
        for index in path {
            if current.isLazy {
                if current.lazyRows?[index] == nil, realizing {
                    _ = runtime?.realize(current, row: index)
                    view?.updateNow()
                }
                guard let row = current.lazyRows?[index] else { return nil }
                current = row
            } else {
                guard current.children.indices.contains(index) else { return nil }
                current = current.children[index]
            }
        }
        return current
    }
}

private final class LoomFindProjectionEnvironment: LoomEnvironment {
    let functions: [String]
    let projection: LoomTextFindProjection
    let loomLocale: Locale
    let loomTimeZone: TimeZone
    var unsupported = false

    init(functions: [String], projection: LoomTextFindProjection, live: LoomEnvironment?) {
        self.functions = functions
        self.projection = projection
        loomLocale = live?.loomLocale ?? LoomEnvironmentDefaults.locale
        loomTimeZone = live?.loomTimeZone ?? LoomEnvironmentDefaults.timeZone
    }

    func localized(_ key: String) -> String {
        guard let result = projection.localize?(key, []) else { unsupported = true; return key }
        return result
    }

    func formatted(_ key: String, _ args: [Value]) -> String? {
        guard let result = projection.localize?(key, args) else { unsupported = true; return nil }
        return result
    }

    func imageSize(_ name: String) -> CGSize? {
        unsupported = true
        return nil
    }

    func host(_ index: Int32, _ args: [Value]) -> Value {
        guard functions.indices.contains(Int(index)), let result = projection.evaluate?(functions[Int(index)], args) else { unsupported = true; return .null }
        return result
    }
}

extension LoomView {
    public func makeTextSearch(in list: Element, query: String, projection: LoomTextFindProjection = LoomTextFindProjection()) -> LoomLazyTextSearch? {
        precondition(Thread.isMainThread)
        guard trust == .app, !hasPendingUpdate, !isHiddenOrHasHiddenAncestor, interactionHidden.isEmpty,
              list.isLazy, !list.isInactiveAlternative, list.layoutParent?.kind == .list, !list.isLazyGrid,
              !runtime.hasLazyRowResources else { return nil }
        var ancestor: Element? = list
        while let element = ancestor {
            let style = element.style
            guard !style.hidden, style.opacity > 0, !element.isPager, !style.hasNonShapeEffects, (!style.clip || element.kind.isScroll),
                  style.scale == 1, style.scaleX == 1, style.scaleY == 1, style.rotation == 0 else { return nil }
            if element === runtime.root { return LoomLazyTextSearch(view: self, list: list, query: query, projection: projection) }
            ancestor = element.parent
        }
        return nil
    }
}
