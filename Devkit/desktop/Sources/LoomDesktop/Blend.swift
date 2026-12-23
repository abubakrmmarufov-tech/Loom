import CLoomHost

struct Blend: Equatable {
    static let modes = ["multiply", "screen", "overlay", "darken", "lighten", "colorDodge", "colorBurn", "softLight", "hardLight", "difference", "exclusion", "hue",
                        "saturation", "color", "luminosity", "linearBurn", "linearDodge", "subtract", "divide"]
    private static let suffix = "BlendMode"

    let mode: UInt32
    let linear: Bool

    init?(_ name: String) {
        let animation = ["plusL": "linearDodge", "plusD": "linearBurn"][name] ?? (name.hasSuffix(Self.suffix) ? String(name.dropLast(Self.suffix.count)) : nil)
        guard let index = Self.modes.firstIndex(of: animation ?? name) else { return nil }
        mode = UInt32(index + 1)
        linear = animation == nil
    }

    static func cuts(_ name: String) -> Bool { name == "sourceOut" || name == "destinationOut" }

    func apply() { loom_blend(mode, linear) }
}
