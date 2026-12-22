package enum LoomScrollPlane {
    case media
    case overlay
    case raised
    case above

    package enum Move: Equatable {
        case below(Int)
        case top
    }

    package static func move(_ plane: LoomScrollPlane, in planes: [LoomScrollPlane]) -> Move? {
        guard let index = planes.firstIndex(of: plane) else { return nil }
        guard let ceiling = planes.firstIndex(where: { $0 == .above || (plane == .raised && $0 == .overlay) }) else {
            return index == planes.count - 1 ? nil : .top
        }
        return index == ceiling - 1 ? nil : .below(ceiling)
    }
}
