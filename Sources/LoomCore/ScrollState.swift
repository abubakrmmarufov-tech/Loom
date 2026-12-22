import Foundation

public enum ScrollDirection {
    case top
    case bottom
    case none
}

public struct ScrollPosition: Equatable {
    public let rect: CGRect
    public let visibleRows: NSRange
    public let direction: ScrollDirection

    public init(_ rect: CGRect = .zero, _ direction: ScrollDirection = .none, _ visibleRows: NSRange = NSRange(location: NSNotFound, length: 0)) {
        self.rect = rect
        self.visibleRows = visibleRows
        self.direction = direction
    }
}

public enum TableSavingSide: Equatable {
    case lower
    case upper
    case aroundIndex(AnyHashable)
}

public struct TableScrollFocus: Equatable {
    public static func == (lhs: TableScrollFocus, rhs: TableScrollFocus) -> Bool {
        lhs.focus == rhs.focus
    }

    public let focus: Bool
    public let string: String?
    public let range: NSRange?
    public let innerId: AnyHashable?
    public let action: (() -> Void)?

    public var isWholeRow: Bool { innerId == nil && string == nil }

    public init(focus: Bool, string: String? = nil, range: NSRange? = nil, innerId: AnyHashable? = nil, action: (() -> Void)? = nil) {
        self.focus = focus
        self.action = action
        self.string = string
        self.range = range
        self.innerId = innerId
    }
}

public enum TableScrollState: Equatable {
    case top(id: AnyHashable, innerId: AnyHashable?, animated: Bool, focus: TableScrollFocus, inset: CGFloat)
    case bottom(id: AnyHashable, innerId: AnyHashable?, animated: Bool, focus: TableScrollFocus, inset: CGFloat)
    case center(id: AnyHashable, innerId: AnyHashable?, animated: Bool, focus: TableScrollFocus, inset: CGFloat)
    case saveVisible(TableSavingSide, Bool)
    case none(liveUpdate: Bool)
    case down(Bool)
    case up(Bool)

    public static var CenterEmpty: TableScrollState {
        .center(id: 0, innerId: nil, animated: true, focus: .init(focus: true), inset: 0)
    }

    public static func CenterActionEmpty(_ f: @escaping () -> Void) -> TableScrollState {
        .center(id: 0, innerId: nil, animated: true, focus: .init(focus: true, action: f), inset: 0)
    }
}

public extension TableScrollState {
    func swap(to stableId: AnyHashable, innerId: AnyHashable? = nil, focus update: (TableScrollFocus) -> TableScrollFocus = { $0 }) -> TableScrollState {
        switch self {
        case let .top(_, _, animated, focus, inset):
            return .top(id: stableId, innerId: innerId, animated: animated, focus: update(focus), inset: inset)
        case let .bottom(_, _, animated, focus, inset):
            return .bottom(id: stableId, innerId: innerId, animated: animated, focus: update(focus), inset: inset)
        case let .center(_, _, animated, focus, inset):
            return .center(id: stableId, innerId: innerId, animated: animated, focus: update(focus), inset: inset)
        default:
            return self
        }
    }

    var animated: Bool {
        switch self {
        case let .top(_, _, animated, _, _),
             let .bottom(_, _, animated, _, _),
             let .center(_, _, animated, _, _),
             let .saveVisible(_, animated),
             let .down(animated),
             let .up(animated):
            return animated
        case .none:
            return true
        }
    }
}

public class TableScrollListener: NSObject {
    public let handler: (ScrollPosition) -> Void
    public let dispatchWhenVisibleRangeUpdated: Bool

    public init(dispatchWhenVisibleRangeUpdated: Bool = true, _ handler: @escaping (ScrollPosition) -> Void) {
        self.dispatchWhenVisibleRangeUpdated = dispatchWhenVisibleRangeUpdated
        self.handler = handler
    }
}
