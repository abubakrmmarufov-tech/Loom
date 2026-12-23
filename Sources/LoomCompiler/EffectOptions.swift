import LoomCore

extension Codegen {
    static let effectOptions: [String: Set<String>] = {
        let animation: Set<String> = ["value", "duration", "curve", "delay", "spring", "response", "bounce", "mass", "stiffness", "damping", "springDuration", "appear"]
        let surface: Set<String> = ["value", "material", "radius", "cornerRadius", "tint", "tintAlpha", "customTint", "appearance", "interactive", "border", "shadow", "look", "style", "clip", "image", "forceBlur", "fadesOut",
                                    "reuse", "ancestorPress", "contentLensing", "blur", "saturation", "brightness", "blending", "followsWindow", "edge", "edgeSize", "fade"]
        return [
            "shadow": ["color", "radius", "x", "y", "opacity", "path"],
            "rotation3D": ["value", "angle", "axis", "perspective"],
            "animation": animation,
            "colorAnimation": animation,
            "keyframes": LoomKeyframes.options,
            "gradient": ["type", "colors", "stops", "locations", "angle", "start", "end", "startAngle", "center", "space", "band", "duration", "at", "within", "outside", "static", "vertical", "phase", "rotation",
                         "pattern", "patternSize", "intensity", "invert", "canvas", "overlay", "samples", "sampleAt"],
            "glass": surface,
            "backdrop": surface,
        ]
    }()

    static func similarModifiers(_ name: String) -> String {
        let lowered = name.lowercased()
        let near = LoomSyntax.modifiers.filter { candidate in
            guard PropKey.named(candidate) != nil || frameModifiers.contains(candidate) else { return false }
            let other = candidate.lowercased()
            return other.hasPrefix(lowered) || (other.count > 3 && lowered.hasSuffix(other)) || editDistance(lowered, other) <= max(1, lowered.count / 4)
        }
        return near.isEmpty ? "" : " (did you mean \(near.sorted().prefix(3).map { "." + $0 }.joined(separator: ", "))?)"
    }

    static let cameraOptions: [String: Set<String>] = [
        "perspective": ["fov", "position", "target"],
        "ortho": ["size", "position", "target"],
    ]

    mutating func reportUnknownCameraOptions(_ camera: ExprAST, loc: Location, scope: Scope) {
        guard collectsWarnings, case let .record(fields) = camera, case let .literal(.string(kind))? = fields.first(where: { $0.0 == "case" })?.1, let known = Codegen.cameraOptions[kind] else { return }
        let options = fields.filter { $0.0 != "case" && !$0.0.hasPrefix("_") }.map { Arg(label: $0.0, value: .expr($0.1)) }
        reportUnknownOptions(options, of: "the camera .\(kind)", known: known, docs: "scene3d", loc: loc, scope: scope)
    }

    mutating func reportUnknownOptions(_ args: [Arg], of name: String, known: Set<String>, docs: String, loc: Location, scope: Scope) {
        for a in args {
            guard let label = a.label, !known.contains(label) else { continue }
            let near = known.map { (name: $0, distance: Codegen.editDistance(label.lowercased(), $0.lowercased())) }
                .filter { $0.distance <= max(2, label.count / 3) && $0.distance < label.count }
                .min { ($0.distance, $0.name) < ($1.distance, $1.name) }
            let help = near.map { "did you mean \($0.name):?" } ?? "`loomc docs \(docs)` lists the options"
            reportLostInput("\(name) has no \(label):, so this argument does nothing (\(help))", at: a.loc ?? loc, scope: scope)
        }
    }
}
