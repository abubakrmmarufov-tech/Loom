import Foundation

public enum NodeKind: UInt8, CaseIterable {
    case vstack, hstack, zstack, text, image, spacer, divider, button, toggle, textField, slider, progress, scroll, list, grid, conditional, forEach, rect, circle, group, wrap, spinner, stepSlider, media, scene3D, particles, segments, fits, bind
    case svg
    case hscroll
    case radialProgress, infiniteProgress
    case hlist
    case voiceBlob
    case pieChart
    case searchField
    case tokenField
    case fireTimer
    case timePicker
    case waveform
    case colorPicker
    case codeField
    case chart, chartPreview, chartLegend
    case storyRing
    case keyEntry
    case glassWave

    public static func named(_ name: String) -> NodeKind? {
        switch name {
        case "VStack": return .vstack
        case "HStack": return .hstack
        case "ZStack", "Physics": return .zstack
        case "Text": return .text
        case "Image": return .image
        case "Spacer": return .spacer
        case "Divider": return .divider
        case "Button": return .button
        case "Toggle": return .toggle
        case "TextField": return .textField
        case "Slider": return .slider
        case "Progress", "ProgressBar": return .progress
        case "ScrollView", "Scroll": return .scroll
        case "Pager": return .hscroll
        case "List", "LazyVStack", "LazyGrid", "LazyVGrid": return .list
        case "HList", "LazyHStack": return .hlist
        case "Grid": return .grid
        case "Rect", "Rectangle", "Path", "MetalView", "Tilemap", "Sprite": return .rect
        case "Circle": return .circle
        case "Group": return .group
        case "Wrap", "Flow": return .wrap
        case "Spinner": return .spinner
        case "StepSlider": return .stepSlider
        case "Media": return .media
        case "Scene3D": return .scene3D
        case "Particles": return .particles
        case "Segments", "SegmentedControl": return .segments
        case "ViewThatFits": return .fits
        case "Svg", "SVG": return .svg
        case "RadialProgress": return .radialProgress
        case "InfiniteProgress", "ArcProgress": return .infiniteProgress
        case "VoiceBlob": return .voiceBlob
        case "PieChart": return .pieChart
        case "SearchField": return .searchField
        case "TokenField": return .tokenField
        case "FireTimer": return .fireTimer
        case "TimePicker": return .timePicker
        case "Waveform": return .waveform
        case "ColorPicker": return .colorPicker
        case "CodeField": return .codeField
        case "Chart": return .chart
        case "ChartPreview": return .chartPreview
        case "ChartLegend": return .chartLegend
        case "StoryRing": return .storyRing
        case "GlassWave": return .glassWave
        case "KeyEntry": return .keyEntry
        default: return nil
        }
    }

    public var isFieldInput: Bool { self == .searchField || self == .tokenField || self == .timePicker || self == .codeField || self == .keyEntry }

    public var isTransparent: Bool { self == .conditional || self == .forEach || self == .group || self == .bind }

    public var isScroll: Bool { self == .scroll || self == .hscroll }
}

public enum PropKey: UInt16, CaseIterable {
    case text, spacing, align, padding, paddingH, paddingV, paddingTop, paddingBottom, paddingLeading, paddingTrailing
    case width, height, minWidth, maxWidth, minHeight, maxHeight, grow
    case background, foreground, cornerRadius, borderColor, borderWidth, opacity, shadow
    case font, fontSize, fontWeight, lineLimit, textAlign
    case image, value, minValue, maxValue, placeholder, columns
    case onTap, onChange, binding, condition, items, key
    case hidden, clip, animation, offsetX, offsetY, scale, rotation, id, accessibilityLabel, tint, transition, aspect, monospaced, strikethrough, underline, selectable, priority, disabled, pressColor, justify, onMenu, tapOnPress, secure, limit
    case steps, markers
    case markdown, onLink
    case accessibilityRole, accessibilityValue, accessibilityHelp
    case keyframes, matchedGeometry, onDrag
    case gradient, shadowStyle, blur, rotation3D, mask, pathData
    case pressScale
    case particles, replicate, transform, anchor, blend, backdrop, stroke, dash, lineCap, lineJoin, fillRule, speed, timeOffset, beginTime, scrub, maskContent
    case compact
    case pixelCenter
    case margin, marginH, marginV, marginTop, marginBottom, marginLeading, marginTrailing, lineHeight, lineHeightPoints, corners, borderSides, alignSelf
    case svg, rasterize
    case onMove
    case hoverColor, pressOpacity, onLongPress
    case progress, lineWidth, twist, clockwise, cancelIcon, iconOffset, inset
    case spans
    case contentMode, crossfade
    case step, accessibilityAction, onAccessibilityAction
    case counter, counterCount, counterKerned, counterReversed
    case shader
    case sticky
    case reveal, onReveal
    case truncation
    case checkmark
    case cutout, badge, animated, force
    case smoothFonts
    case scaleX, scaleY, colorAnimation, contentTransition
    case hardEdges
    case placeholderLines
    case physics, body
    case offTint, disabledTint
    case rich
    case onSwipe
    case blobs
    case joint
    case onHover
    case allow
    case scene3d, node3d
    case preventsCapture
    case panel3d
    case prefix
    case onRemove
    case hold
    case linear
    case playback
    case onScrub
    case fontDesign
    case roll
    case zIndex
    case suffix
    case moveDisabled
    case hoverImage, pressImage, hoverTint, pressTint, cursor
    case backface
    case cube
    case onDrop, onDropHover, dropKinds
    case ceilShares
    case vertical
    case tooltip
    case peaks, bars
    case pager, position, onPage
    case rowSpacing, minCellWidth, cellHeight, section
    case glassGroup
    case onDoubleTap
    case aboveNatives
    case knob, origin
    case onFocus, loading
    case chartType, series, axisX, chartRange, chartVisible, chartOptions, onZoom, onZoomOut
    case storyRing
    case strikeStyle
    case firstLineIndent
    case loadMore
    case accessibilitySelected
    case game
    case sound, audio
    case accessibilityUnclippedFrame
    case onAccessibilityPress
    case overlapping
    case elastic
    case hitThrough
    case stripWheel
    case scrollBinding, geometryBinding, menuPoint, tapPoint
    case onMagnify, onRotate, onPress
    case onScroll
    case scrollIndicators, belowNatives
    case yieldsToControls, takesFocus
    case controlled
    case secretField
    case blocksPaging
    case swallowsScroll
    case secretText
    case contentInsets, scrollerInsets
    case onLook
    case bendsBottom

    case alphaMorphology

    case pointerTransform

    case sampling
    case pixelSnap
    case dragThreshold
    case focusable
    case onAccessibilityAdjust

    case fontFeatures

    case layoutDirection, flipsForRightToLeft

    case busy

    case fit

    case glassSize

    case alignsOverflow

    case onTextAction

    case snapshotSource
    case alongPath
    case longPressDelay

    case onAppear, onDisappear

    case embedState

    case symbol
    case kerning
    case glyphRange

    case flightSource, flightTarget, onFlight

    case changeOf, onChangeOf

    case hitShape
    case glassWave
    case holdsFirst
    case grayscale, renderingMode
    case greyTint
    case windowPointerPress
    case caretColor
    case secretFormat
    case morphRadius
    case ripple

    case hoverPoint
    case rowHeight
    case contentType

    static let byName: [String: PropKey] = {
        var r: [String: PropKey] = [:]
        for k in PropKey.allCases where !k.isSlotTarget && k != .menuPoint && k != .tapPoint && k != .hoverPoint && k != .rowHeight && k != .changeOf && k != .onChangeOf && k != .greyTint && k != .secretFormat { r[String(describing: k)] = k }
        r["alignment"] = .align
        r["color"] = .foreground
        r["fill"] = .background
        r["radius"] = .cornerRadius
        r["corner"] = .cornerRadius
        r["action"] = .onTap
        r["isOn"] = .binding
        r["lines"] = .lineLimit
        r["lineBreak"] = .truncation
        r["weight"] = .fontWeight
        r["size"] = .fontSize
        r["design"] = .fontDesign
        r["features"] = .fontFeatures
        r["direction"] = .layoutDirection
        r["label"] = .accessibilityLabel
        r["matched"] = .matchedGeometry
        r["min"] = .minValue
        r["max"] = .maxValue
        r["titles"] = .steps
        r["selected"] = .value
        r["level"] = .value
        r["frameWidth"] = .width
        r["frameHeight"] = .height
        r["help"] = .tooltip
        return r
    }()

    public static func named(_ name: String) -> PropKey? { byName[name] }

    static let valueTagBits: UInt8 = 2
    static let valueTagMask: UInt8 = (1 << valueTagBits) - 1
    static let encodableCount = 1 << (16 - Int(valueTagBits))

    public static var aliases: [String: PropKey] { byName.filter { $0.key != String(describing: $0.value) } }

    public var isInternal: Bool { self == .changeOf || self == .onChangeOf || self == .binding || self == .condition || self == .items || self == .key || isSlotTarget || self == .menuPoint || self == .tapPoint || self == .hoverPoint }

    public var isSlotTarget: Bool { self == .scrollBinding || self == .geometryBinding }

    public var affectsLayout: Bool {
        switch self {
        case .sampling, .alphaMorphology, .elastic, .hitThrough, .stripWheel, .secretField, .blocksPaging, .swallowsScroll, .controlled, .scrollBinding, .geometryBinding, .menuPoint, .tapPoint, .accessibilityUnclippedFrame, .accessibilitySelected, .reveal, .onReveal, .sticky, .contentMode, .crossfade, .step, .accessibilityAction, .onAccessibilityAction, .corners, .borderSides, .particles, .replicate, .transform, .anchor, .blend, .backdrop, .stroke, .dash, .lineCap, .lineJoin, .fillRule, .speed, .timeOffset, .beginTime, .scrub, .shader, .disabled, .gradient, .shadowStyle, .blur, .rotation3D, .mask, .pathData, .rasterize, .pressColor, .pressScale, .hoverColor, .ripple, .pressOpacity, .onLongPress, .onMenu, .tapOnPress, .onLink, .onTextAction, .limit, .hold, .background, .foreground, .borderColor, .borderWidth, .opacity, .shadow, .cornerRadius, .onTap, .onChange, .binding, .clip, .animation, .offsetX, .offsetY, .scale, .rotation, .id, .accessibilityLabel, .accessibilityRole, .accessibilityValue, .accessibilityHelp, .keyframes, .matchedGeometry, .onDrag, .onMove, .tint, .transition, .strikethrough, .underline, .selectable, .value, .minValue, .maxValue, .scaleX, .scaleY, .colorAnimation, .contentTransition, .physics, .body, .onSwipe, .blobs, .joint, .onHover, .allow, .scene3d, .node3d, .preventsCapture, .panel3d, .onRemove, .linear, .playback, .onScrub, .roll, .zIndex, .moveDisabled, .hoverImage, .pressImage, .hoverTint, .pressTint, .cursor, .backface, .cube, .onDrop, .onDropHover, .dropKinds, .tooltip, .peaks, .bars, .position, .onPage, .section, .glassGroup, .onDoubleTap, .onMagnify, .onRotate, .onPress, .onScroll, .onLook, .scrollIndicators, .belowNatives, .yieldsToControls, .takesFocus, .dragThreshold, .focusable, .onAccessibilityAdjust, .aboveNatives, .knob, .origin, .onFocus, .loading, .chartType, .axisX, .chartRange, .chartVisible, .onZoom, .onZoomOut, .loadMore, .game, .sound, .audio, .flipsForRightToLeft, .busy, .snapshotSource, .hoverPoint:
            return false
        case .longPressDelay:
            return false
        case .onAppear, .onDisappear:
            return false
        case .flightSource, .flightTarget, .onFlight:
            return false
        case .symbol:
            return false
        case .changeOf, .onChangeOf:
            return false
        case .hitShape, .holdsFirst, .grayscale, .renderingMode, .greyTint, .windowPointerPress, .caretColor, .morphRadius:
            return false
        case .secretFormat:
            return true
        default:
            return true
        }
    }
}

public enum PropValue: Hashable {
    case constant(Value)
    case expr(Int32)
    case binding(Int32)
    case action(Int32)
}

public struct Prop: Hashable {
    public var value: PropValue
    public var key: PropKey
    public init(_ key: PropKey, _ value: PropValue) { self.key = key; self.value = value }
}

public struct NodeChildren: RandomAccessCollection, MutableCollection, RangeReplaceableCollection, Hashable, ExpressibleByArrayLiteral, CustomStringConvertible {
    private var list: [Int32]
    private var base: Int32
    private var run: UInt16

    public init() {
        list = []
        base = 0
        run = 0
    }

    public init(_ array: [Int32]) {
        list = []
        base = 0
        run = 0
        guard let first = array.first else { return }
        if array.count <= Int(UInt16.max), Int(first) + array.count - 1 <= Int(Int32.max), NodeChildren.isRun(array, from: first) {
            base = first
            run = UInt16(array.count)
        } else {
            list = array
        }
    }

    init(run first: Int32, count: Int) {
        list = []
        base = first
        run = UInt16(count)
    }

    public init<S: Sequence>(_ elements: S) where S.Element == Int32 {
        self.init(Array(elements))
    }

    public init(arrayLiteral elements: Int32...) {
        self.init(elements)
    }

    private static func isRun(_ array: [Int32], from first: Int32) -> Bool {
        var next = first
        for c in array {
            if c != next { return false }
            next &+= 1
        }
        return true
    }

    public typealias Index = Int
    public typealias Indices = Range<Int>

    @inline(__always)
    public var startIndex: Int { 0 }

    @inline(__always)
    public var endIndex: Int { list.isEmpty ? Int(run) : list.count }

    @inline(__always)
    public var count: Int { list.isEmpty ? Int(run) : list.count }

    @inline(__always)
    public var isEmpty: Bool { list.isEmpty && run == 0 }

    @inline(__always)
    public func index(after i: Int) -> Int { i + 1 }

    @inline(__always)
    public func index(before i: Int) -> Int { i - 1 }

    public subscript(position: Int) -> Int32 {
        @inline(__always) get {
            if list.isEmpty {
                precondition(position >= 0 && position < Int(run), "Index out of range")
                return base + Int32(position)
            }
            return list[position]
        }
        set {
            materialize()
            list[position] = newValue
        }
    }

    public var array: [Int32] {
        list.isEmpty ? (0..<Int(run)).map { base + Int32($0) } : list
    }

    private mutating func materialize() {
        guard list.isEmpty, run > 0 else { return }
        list = array
        base = 0
        run = 0
    }

    public mutating func append(_ newElement: Int32) {
        if list.isEmpty {
            if run == 0 {
                base = newElement
                run = 1
                return
            }
            if run < UInt16.max, base &+ Int32(run) == newElement, base < Int32.max - Int32(run) {
                run += 1
                return
            }
            materialize()
        }
        list.append(newElement)
    }

    public mutating func replaceSubrange<C: Collection>(_ subrange: Range<Int>, with newElements: C) where C.Element == Int32 {
        var a = array
        a.replaceSubrange(subrange, with: newElements)
        self = NodeChildren(a)
    }

    public mutating func reserveCapacity(_ n: Int) {}

    public static func == (a: NodeChildren, b: NodeChildren) -> Bool {
        if a.list.isEmpty && b.list.isEmpty { return a.run == b.run && (a.run == 0 || a.base == b.base) }
        return a.elementsEqual(b)
    }

    public func hash(into h: inout Hasher) {
        h.combine(count)
        for c in self { h.combine(c) }
    }

    public var description: String { array.description }
}

public struct Node: Hashable {
    public var props: [Prop]
    public var children: NodeChildren
    public var kind: NodeKind
    public var locals: UInt8
    public init(kind: NodeKind, props: [Prop] = [], children: [Int32] = [], locals: UInt8 = 0) {
        self.kind = kind
        self.props = props
        self.children = NodeChildren(children)
        self.locals = locals
    }

    public init(kind: NodeKind, props: [Prop] = [], children: NodeChildren, locals: UInt8 = 0) {
        self.kind = kind
        self.props = props
        self.children = children
        self.locals = locals
    }

    public func prop(_ key: PropKey) -> PropValue? {
        for p in props where p.key == key { return p.value }
        return nil
    }
}

public struct StateSlot: Hashable {
    public var name: String
    public var initial: Value
    public init(name: String, initial: Value) { self.name = name; self.initial = initial }
}

public struct LoomAwaitBranch: Hashable {
    public let function: Int32
    public let args: [Int32]

    public init(function: Int32, args: [Int32]) {
        self.function = function
        self.args = args
    }
}

public enum ActionOp: Hashable {
    case set(slot: Int32, expr: Int32)
    case append(slot: Int32, expr: Int32)
    case remove(slot: Int32, index: Int32)
    case toggle(slot: Int32)
    case emit(name: String, args: [Int32])
    case setField(slot: Int32, index: Int32, field: String, expr: Int32)
    case animate(duration: Int32, ops: [ActionOp])
    case timer(kind: LoomTimerKind, key: Int32?, delay: Int32, target: LoomTimerTarget, ops: [ActionOp])
    case cancelTimer(expr: Int32)
    case ifElse(cond: Int32, then: [ActionOp], otherwise: [ActionOp])
    case host(function: Int32, args: [Int32])
    case bind(expr: Int32)
    case setLocal(index: Int32, expr: Int32)
    case setIndex(slot: Int32, index: Int32, expr: Int32)
    indirect case awaitHost(function: Int32, args: [Int32], timeout: Int32, resultLocal: Int32, resume: Int32, catchLocal: Int32, onError: Int32)
    case awaitGroup(race: Bool, branches: [LoomAwaitBranch], timeout: Int32, resultLocal: Int32, resume: Int32, catchLocal: Int32, onError: Int32)
    case jump(action: Int32)
}

public struct Handler: Hashable {
    public var name: String
    public var parameters: Int
    public var action: Int32
    public init(name: String, parameters: Int, action: Int32) {
        self.name = name
        self.parameters = parameters
        self.action = action
    }
}

public struct Source: Hashable {
    public var slot: Int32
    public var function: Int32
    public var args: [Int32]
    public init(slot: Int32, function: Int32, args: [Int32]) {
        self.slot = slot
        self.function = function
        self.args = args
    }
}

public struct Action: Hashable {
    public var ops: [ActionOp] { didSet { isAsync = exclusive || Action.containsV7(ops) } }
    public var exclusive: Bool { didSet { isAsync = exclusive || Action.containsV7(ops) } }
    public private(set) var isAsync: Bool
    public var usesV7: Bool { isAsync }

    public init(ops: [ActionOp], exclusive: Bool = false) {
        self.ops = ops
        self.exclusive = exclusive
        self.isAsync = exclusive || Action.containsV7(ops)
    }

    init(ops: [ActionOp], exclusive: Bool, usesV7: Bool) {
        self.ops = ops
        self.exclusive = exclusive
        self.isAsync = usesV7
    }

    private static func containsV7(_ ops: [ActionOp]) -> Bool {
        for op in ops {
            switch op {
            case .awaitHost, .awaitGroup, .jump: return true
            case let .animate(_, inner): if containsV7(inner) { return true }
            case let .ifElse(_, t, o): if containsV7(t) || containsV7(o) { return true }
            case let .timer(_, _, _, _, inner): if containsV7(inner) { return true }
            default: break
            }
        }
        return false
    }
}

struct LoomSlotIndex: Hashable {
    static let linearLimit = 12
    let names: [String: Int]?

    init(_ state: [StateSlot]) {
        guard state.count > LoomSlotIndex.linearLimit else {
            names = nil
            return
        }
        var d: [String: Int] = [:]
        d.reserveCapacity(state.count)
        for (i, s) in state.enumerated() where d[s.name] == nil { d[s.name] = i }
        names = d
    }

    static func == (a: LoomSlotIndex, b: LoomSlotIndex) -> Bool { true }
    func hash(into h: inout Hasher) {}
}

final class LoomDocumentFacts {
    private let lock = NSLock()
    private var tooltips: Set<Int32>?
    private var tooltipsKnown = false
    private var scans = 0

    func tooltipNodes(_ find: () -> Set<Int32>?) -> Set<Int32>? {
        lock.lock()
        defer { lock.unlock() }
        if tooltipsKnown { return tooltips }
        scans += 1
        tooltips = find()
        tooltipsKnown = true
        return tooltips
    }

    var tooltipScans: Int {
        lock.lock()
        defer { lock.unlock() }
        return scans
    }

    private var appearances: Bool?
    private var appearanceScanCount = 0

    var appearanceScans: Int {
        lock.lock()
        defer { lock.unlock() }
        return appearanceScanCount
    }

    private var targets: Bool?

    func flightTargets(_ find: () -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let targets { return targets }
        let found = find()
        targets = found
        return found
    }

    private var memos: [String: Any] = [:]

    func memo<T>(_ key: String, _ make: () -> T) -> T {
        lock.lock()
        if let known = memos[key] as? T {
            lock.unlock()
            return known
        }
        lock.unlock()
        let made = make()
        lock.lock()
        memos[key] = made
        lock.unlock()
        return made
    }

    func appearanceHandlers(_ find: () -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let appearances { return appearances }
        appearanceScanCount += 1
        let found = find()
        appearances = found
        return found
    }
}

struct LoomDocumentFactsBox: Hashable {
    let facts = LoomDocumentFacts()

    static func == (a: LoomDocumentFactsBox, b: LoomDocumentFactsBox) -> Bool { true }
    func hash(into h: inout Hasher) {}
}

public struct Document: Hashable {
    public static let magic: [UInt8] = Array("LOOM".utf8)
    public static let formatVersion: UInt16 = 10

    public var title: String
    public var state: [StateSlot] { didSet { slotIndex = LoomSlotIndex(state) } }
    private var slotIndex: LoomSlotIndex
    public var exprs: [Expr] { didSet { facts = LoomDocumentFactsBox() } }
    public var actions: [Action] { didSet { hasAsyncActions = actions.contains(where: \.isAsync) } }
    private(set) var hasAsyncActions: Bool
    public var nodes: [Node] { didSet { facts = LoomDocumentFactsBox() } }
    public var root: Int32 { didSet { facts = LoomDocumentFactsBox() } }
    private var facts = LoomDocumentFactsBox()
    public var functions: [String]
    public var handlers: [Handler]
    public var sources: [Source]
    public var meta: LoomRecord
    public var vectors: [LoomVector]
    private var symbolSlot = LoomDebugSymbolSlot()
    public var symbols: LoomDebugSymbols? {
        get { symbolSlot.symbols }
        set { symbolSlot.symbols = newValue }
    }

    public init(title: String = "", state: [StateSlot] = [], exprs: [Expr] = [], actions: [Action] = [], nodes: [Node] = [], root: Int32 = 0, functions: [String] = [], handlers: [Handler] = [], sources: [Source] = [], meta: LoomRecord = LoomRecord(), vectors: [LoomVector] = []) {
        self.vectors = vectors
        self.sources = sources
        self.meta = meta
        self.functions = functions
        self.handlers = handlers
        self.title = title
        self.state = state
        self.slotIndex = LoomSlotIndex(state)
        self.exprs = exprs
        Expr.link(&self.exprs)
        self.actions = actions
        self.hasAsyncActions = actions.contains(where: \.isAsync)
        self.nodes = nodes
        self.root = root
    }

    var cacheIdentity: LoomDocumentFacts { facts.facts }

    package var identityToken: AnyObject { facts.facts }

    package func memoized<T>(_ key: String, _ make: () -> T) -> T {
        facts.facts.memo(key, make)
    }

    package var tooltipNodes: Set<Int32>? {
        facts.facts.tooltipNodes { findTooltipNodes() }
    }

    package var tooltipNodeScans: Int { facts.facts.tooltipScans }

    package var hasAppearanceHandlers: Bool {
        facts.facts.appearanceHandlers { nodes.contains { node in node.props.contains { $0.key == .onAppear || $0.key == .onDisappear } } }
    }

    package var appearanceHandlerScans: Int { facts.facts.appearanceScans }

    package var hasFlightTargets: Bool {
        facts.facts.flightTargets { nodes.contains { node in node.props.contains { $0.key == .flightTarget } } }
    }

    private func findTooltipNodes() -> Set<Int32>? {
        guard nodes.contains(where: { $0.prop(.tooltip) != nil }) else { return nil }
        var visited = Set<Int32>()
        var found = Set<Int32>()
        func visit(_ index: Int32) {
            guard index >= 0, Int(index) < nodes.count, visited.insert(index).inserted else { return }
            let node = nodes[Int(index)]
            for child in node.children { visit(child) }
            if node.prop(.tooltip) != nil || node.children.contains(where: { found.contains($0) }) {
                found.insert(index)
            }
        }
        visit(root)
        return found.isEmpty ? nil : found
    }

    public func slot(named name: String) -> Int? {
        if let names = slotIndex.names { return names[name] }
        return state.firstIndex { $0.name == name }
    }

    public var secretSlots: Set<Int> {
        var out = Set<Int>()
        for n in nodes where n.kind == .textField {
            var slot: Int32?
            var secure = false
            for p in n.props {
                switch (p.key, p.value) {
                case let (.binding, .binding(s)): slot = s
                case let (.secure, .constant(v)): secure = secure || v.isTruthy
                case (.secure, _): secure = true
                default: break
                }
            }
            if secure, let s = slot, s >= 0, Int(s) < state.count { out.insert(Int(s)) }
        }
        return out
    }
}

extension Document {
    public var hasKeyFields: Bool { nodes.contains { $0.kind == .timePicker || $0.kind == .codeField || $0.kind == .keyEntry } }

    public var keyedListSlots: [LoomKeyedListSlot] {
        guard !nodes.isEmpty, root >= 0, Int(root) < nodes.count else { return [] }
        struct Candidate {
            var extractor: ListKeyExtractor
            var hasLazy: Bool
            var conflicted: Bool
        }
        var candidates: [ListTarget: Candidate] = [:]
        var order: [ListTarget] = []

        func parseTarget(_ node: Node) -> ListTarget? {
            guard case let .expr(x)? = node.prop(.items), x >= 0, Int(x) < exprs.count else { return nil }
            return ListTarget.from(expr: exprs[Int(x)], slotLimit: state.count)
        }

        func visit(_ id: Int32, inLazy: Bool, depth: Int) {
            guard depth < 128, id >= 0, Int(id) < nodes.count else { return }
            let node = nodes[Int(id)]
            if node.kind == .forEach {
                if let target = parseTarget(node) {
                    if let extractor = ListKeyExtractor.pure(node: node, exprs: exprs) {
                        if var existing = candidates[target] {
                            if existing.extractor != extractor {
                                existing.conflicted = true
                            }
                            if inLazy { existing.hasLazy = true }
                            candidates[target] = existing
                        } else {
                            order.append(target)
                            candidates[target] = Candidate(extractor: extractor, hasLazy: inLazy, conflicted: false)
                        }
                    } else {
                        if var existing = candidates[target] {
                            existing.conflicted = true
                            candidates[target] = existing
                        } else {
                            order.append(target)
                            candidates[target] = Candidate(extractor: .identity, hasLazy: false, conflicted: true)
                        }
                    }
                }
                for c in node.children { visit(c, inLazy: false, depth: depth + 1) }
                return
            }
            let childLazy: Bool
            if node.kind == .list || node.kind == .hlist {
                childLazy = true
            } else if node.kind.isTransparent {
                childLazy = inLazy
            } else {
                childLazy = false
            }
            for c in node.children { visit(c, inLazy: childLazy, depth: depth + 1) }
        }

        visit(root, inLazy: false, depth: 0)
        var out: [LoomKeyedListSlot] = []
        for target in order {
            guard let c = candidates[target], !c.conflicted, c.hasLazy else { continue }
            out.append(LoomKeyedListSlot(slot: target.slot, slotName: state[target.slot].name, field: target.field, keyPath: c.extractor.keyPath, isLazy: true, extractor: c.extractor))
        }
        return out
    }
}
