import Foundation

private typealias GU = MetalGlassUniforms

public enum MetalGlassHalf {
    public static func round(_ x: Float) -> Float {
        guard x.isFinite, x != 0 else { return x }
        let a = abs(x)
        let quantum: Float = a < 6.103515625e-05 ? 5.960464477539063e-08 : Float(sign: .plus, exponent: a.exponent - 10, significand: 1)
        let r = (a / quantum).rounded(.toNearestOrEven) * quantum
        let v = r > 65504 ? Float.infinity : r
        return x < 0 ? -v : v
    }
}

public struct MetalGlassInputs: Hashable {
    public var numbers: [String: Double]
    public var colors: [String: [Double]]
    public var shadowOffset: [Double]?

    public init(numbers: [String: Double] = [:], colors: [String: [Double]] = [:], shadowOffset: [Double]? = nil) {
        self.numbers = numbers
        self.colors = colors
        self.shadowOffset = shadowOffset
    }

    public static let serverDefaults: [String: Double] = [
        "InnerRefractionAmount": -150, "InnerRefractionHeight": 60,
        "OuterRefractionAmount": 100, "OuterRefractionHeight": 50,
        "RefractionDistance0": -11, "RefractionDistance1": -3, "RefractionOpacity": 0.75,
        "BlurRadius": 30,
        "BlurOpacity0": 1, "BlurOpacity1": 0.1, "BlurOpacity2": 0.1, "BlurOpacity3": 0.4,
        "BlurDistance0": -450, "BlurDistance1": -3, "BlurDistance2": 0, "BlurDistance3": 0,
        "BleedAmount": 400, "BleedHeight": 500, "BleedBlurRadius": 100,
        "BleedDistance0": -400, "BleedDistance1": -42, "BleedOpacity": 0.2, "BleedDarkenBlend": 0,
        "BleedColorMatrixWhite": 1, "BleedColorMatrixBlack": 0, "BleedColorMatrixSaturation": 1,
        "FaceOpacity": 1,
        "FaceColorMatrixWhite": 1, "FaceColorMatrixBlack": 0, "FaceColorMatrixSaturation": 1,
        "FaceColorMatrixMaxLuma": 1, "FaceColorMatrixMaxLumaSDR": 1,
        "ShadowColorMatrixWhite": 1, "ShadowColorMatrixBlack": 0, "ShadowColorMatrixSaturation": 1,
        "ShadowAmount": 200, "ShadowHeight": 250, "ShadowRadius": 25, "ShadowBlurRadius": 25,
        "ShadowOpacity": 1, "ShadowDistanceOffset": -50, "ShadowVibrancyContribution": 1,
        "SDRShadowOpacity": 0,
        "RingShadowOffset": 0, "RingShadowStrokeWidth": 0, "RingShadowBlurRadius": 0,
        "RingShadowOpacity": 0, "RingShadowMask": 1,
        "KeyFillHighlightHeight": 0, "KeyFillHighlightAngle": 0, "KeyFillHighlightSpread": 0,
        "KeyFillHighlightAmount": 0, "KeyFillHighlightEffectOffset": 0, "KeyFillHighlightColorBias": 0,
        "BlurFillLightenOpacity": 0, "BlurFillDarkenOpacity": 0, "BlurFillNormalOpacity": 0,
        "BlurFillBlurRadius": 0,
        "AberrationAmount": 0, "AberrationHeight": 20, "AberrationOffset": 0, "AberrationAngle": 0,
        "SDRHoldingToneEnabled": 0, "SDRHoldingToneWhite": 0.97,
        "SDRGradientDistance0": -2.5, "SDRGradientDistance1": -1.5,
        "MaxHeadroom": 1.2, "Clamp": 0, "ClampPreserveHue": 0,
    ]

    public func has(_ key: String) -> Bool { numbers[key] != nil }

    public func num(_ key: String) -> Double {
        if let v = numbers[key] { return v }
        if key == "KeyFillHighlightSpreadSDR" { return num("KeyFillHighlightSpread") }
        return Self.serverDefaults[key] ?? 0
    }

    public func color(_ key: String) -> [Double]? { colors[key] }

    public subscript(key: String) -> Double {
        get { num(key) }
        set { numbers[key] = newValue }
    }
}

public struct MetalGlassElement: Hashable {
    public var frame: [Double]
    public var cornerRadius: Double
    public var continuous: Bool
    public var gradientOvalization: Double

    public init(frame: [Double], cornerRadius: Double, continuous: Bool = true, gradientOvalization: Double = 0.5) {
        self.frame = frame
        self.cornerRadius = cornerRadius
        self.continuous = continuous
        self.gradientOvalization = gradientOvalization
    }
}

public struct MetalGlassRim: Hashable {
    public var keyAngle: Double = 0
    public var fillAngle: Double = .pi
    public var keySpread: Double = 1.4944381720201447
    public var fillSpread: Double = 1.4944381720201447
    public var keyHeight: Double = 1
    public var fillHeight: Double = 1
    public var keyAmount: Double = 0.5
    public var fillAmount: Double = 0.5
    public var curvature: Double = 0.75
    public var diffuseAmountScale: Double = 0.15
    public var diffuseHeightScale: Double = 8
    public var diffuseSpreadScale: Double = 0.65
    public var keyColor: [Double] = [1, 1, 1, 1]
    public var fillColor: [Double] = [1, 1, 1, 1]
    public var opacity: Double = 1
    public var matrix: [Double] = [1.1202, -0.1894, -0.019, 0, 0.1471, -0.0563, 0.9871, -0.0191, 0, 0.1471,
                                   -0.0563, -0.1893, 1.1574, 0, 0.1471, 0, 0, 0, 1, 0]
    public var clamp: Double = 1
    public var backdropAware: Bool = false

    public init() {}
}

public struct MetalGlassTint: Hashable {
    public var matrix: [Double]
    public var clamp: Double
    public var distances: [Double]
    public var alphas: [Double]
    public var fillOffset: Double
    public var bezier: [Double] = [0.60938, 0.00663, 0.47124, 0.99115]

    public init(matrix: [Double], clamp: Double = 1.2, distances: [Double] = [-1, 0, 10], alphas: [Double] = [1, 1, 0], fillOffset: Double = -0.5) {
        self.matrix = matrix
        self.clamp = clamp
        self.distances = distances
        self.alphas = alphas
        self.fillOffset = fillOffset
    }
}

public struct MetalGlassForeground: Hashable {
    public var refractionAmount: Double = -150
    public var refractionHeight: Double = 100
    public var refractionOffset: Double = -10
    public var refractionAngle: Double = 0
    public var aberrationAmount: Double = -15
    public var aberrationHeight: Double = 20
    public var aberrationOffset: Double = 0
    public var aberrationAngle: Double = 0
    public var edgeStart: Double = -4.5
    public var edgeEnd: Double = -3
    public var edgeOpacityStart: Double = 0
    public var edgeOpacityEnd: Double = 1

    public init() {}

    public static var contentLensing: MetalGlassForeground {
        var f = MetalGlassForeground()
        f.refractionAmount = -16
        f.refractionHeight = 16
        f.refractionOffset = -3.3
        f.refractionAngle = 0
        f.aberrationAmount = -5
        f.aberrationHeight = 6.6
        f.aberrationOffset = 0
        f.aberrationAngle = Double.pi / 2
        f.edgeStart = 0
        f.edgeEnd = 0
        f.edgeOpacityStart = 0
        f.edgeOpacityEnd = 1
        return f
    }

    public static func contentOffscreen(glassPixels r: [Double]) -> [Int] {
        let x0 = Int(r[0].rounded(.down)) - 23, y0 = Int(r[1].rounded(.down)) - 23
        let w = Int(r[2].rounded(.up)) + 46, h = Int(r[3].rounded(.up)) + 46
        return [x0, y0, (w + 63) / 64 * 64, (h + 63) / 64 * 64]
    }

    public static var none: MetalGlassForeground {
        var f = MetalGlassForeground()
        f.refractionAmount = 0
        f.aberrationAmount = 0
        f.edgeStart = 0; f.edgeEnd = 0; f.edgeOpacityStart = 0; f.edgeOpacityEnd = 0
        return f
    }
}

public struct MetalGlassOptions: Hashable {
    public var captureFormat: String = "rgba16f"
    public var pyramid: String = "diamond13"
    public var captureKernel: String = "bilinear"
    public var captureSnap: String = "down"
    public var pyramidTexelScale: Double = 1
    public var pyramidImpl: String = "apple"
    public var pyramidApronK: Double = 3.0.squareRoot()
    public var pyramidEdgeMode: Int = 2
    public var pyramidExtraOutset: Double = 0
    public var pyramidYUp: Bool = true
    public var pyramidCaptureFormat: String = "auto"
    public var pyramidNoBaseMip: Int = -1
    public var pyramidLossy: Bool = true
    public var captureLossy: Bool = false
    public var compressionRule: Bool = true
    public var drawRim: Bool = true
    public var drawGlass: Bool = true
    public var headroom: Double = 1
    public var caYUp: Bool = true
    public var targetGamma: Double = 2.2

    public init() {}
}

public struct MetalGlassScene: Hashable {
    public var name: String
    public var canvas: [Double]
    public var scale: Double
    public var backdropScale: Double
    public var marginWidth: Double
    public var smoothness: Double
    public var elements: [MetalGlassElement]
    public var inputs: MetalGlassInputs
    public var rim: MetalGlassRim?
    public var tint: MetalGlassTint?
    public var foreground: MetalGlassForeground?
    public var contentFill: MetalGlassTint?
    public var renderOptions: MetalGlassOptions
    public var shapeTransform: [Double]?
    public var originPx: [Double] = [0, 0]

    public init(name: String, canvas: [Double] = [400, 300], scale: Double = 2, backdropScale: Double = 0.5,
                marginWidth: Double, smoothness: Double = 8, elements: [MetalGlassElement], inputs: MetalGlassInputs,
                rim: MetalGlassRim? = MetalGlassRim(), tint: MetalGlassTint? = nil, renderOptions: MetalGlassOptions = MetalGlassOptions()) {
        self.name = name
        self.canvas = canvas
        self.scale = scale
        self.backdropScale = backdropScale
        self.marginWidth = marginWidth
        self.smoothness = smoothness
        self.elements = elements
        self.inputs = inputs
        self.rim = rim
        self.tint = tint
        self.renderOptions = renderOptions
    }

    public var unionFrame: [Double] {
        var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
        for e in elements {
            x0 = min(x0, e.frame[0]); y0 = min(y0, e.frame[1])
            x1 = max(x1, e.frame[0] + e.frame[2]); y1 = max(y1, e.frame[1] + e.frame[3])
        }
        return [x0, y0, x1 - x0, y1 - y0]
    }

    public func offset(by dx: Double, _ dy: Double, canvas size: [Double]) -> MetalGlassScene {
        var s = self
        s.canvas = size
        s.elements = elements.map { e in
            var m = e
            m.frame = [e.frame[0] - dx, e.frame[1] - dy, e.frame[2], e.frame[3]]
            return m
        }
        if let X = shapeTransform, X.count == 4 { s.shapeTransform = [X[0] - dx, X[1] - dy, X[2], X[3]] }
        return s
    }
}

public struct MetalGlassRecipe: Equatable {
    public enum Style: String { case regular, clear }

    public var dark: Bool = false
    public var style: Style = .regular
    public var keyWindow: Bool = true
    public var subdued: Bool = false
    public var interacting: Bool = false
    public var tint: MetalGlassTint?
    public var smoothness: Double = 8

    public init(dark: Bool = false, style: Style = .regular, keyWindow: Bool = true, subdued: Bool = false, interacting: Bool = false,
                tint: MetalGlassTint? = nil, smoothness: Double = 8) {
        self.dark = dark
        self.style = style
        self.keyWindow = keyWindow
        self.subdued = subdued
        self.interacting = interacting
        self.tint = tint
        self.smoothness = smoothness
    }

    static func rimSpread(_ m: Double) -> Double { (80 + 10 * min(1, max(0, (m - 96) / 96))) * Double.pi / 180 }

    static func edgeHighlight(scale: Double) -> Double { (scale > 2 ? 1.6 : 1) / scale }

    static func backdropScale(interiorBlur r: Double, dark: Bool, clear: Bool, scale: Double) -> Double {
        let q = dark ? 0.9661 : 0.9181
        if clear || r < 2 * q { return 0.5 }
        if r >= 4 * q { return 0.25 }
        return scale >= 3 && r >= 3 * q ? 1.0 / 3 : 0.5
    }

    public static func systemBlueTint(dark: Bool, alpha: Double = 1) -> MetalGlassTint {
        if dark {
            return MetalGlassTint(matrix: [0.0434, 0.146, 0.0147, 0, -0.0306, 0.0142, 0.0477, 0.0048, 0, 0.5586,
                                           -0.008, -0.0268, -0.0027, 0, 1.0056, 0, 0, 0, alpha, 0], clamp: 1.2, fillOffset: 0)
        }
        if alpha < 1 {
            return MetalGlassTint(matrix: [0, 0, 0, 0, 0, 0.0548, 0.1845, 0.0186, 0, 0.3107, 0.085, 0.2861, 0.0289, 0, 0.6,
                                           0, 0, 0, alpha, 0], clamp: 1.2, fillOffset: -0.5)
        }
        return MetalGlassTint(matrix: [0, 0, 0, 0, 0, 0.0524, 0.1761, 0.0178, 0, 0.2871, 0.085, 0.2861, 0.0289, 0, 0.6,
                                       0, 0, 0, 1, 0], clamp: 1.2, fillOffset: -0.5)
    }

    public func inputs(m: Double, scale: Double = 2) -> MetalGlassInputs {
        var n: [String: Double] = [
            "BleedDistance0": 1, "BleedDistance1": 0, "BlurDistance1": -1, "BlurDistance2": 0, "BlurDistance3": 0,
            "BlurOpacity2": 0.5, "BlurOpacity3": 1, "BlurRadius": 5, "BlurFillBlurRadius": 8, "BlurFillNormalOpacity": 0.5,
            "ClampPreserveHue": 0, "FaceOpacity": 1, "KeyFillHighlightAngle": Double.pi / 2,
            "KeyFillHighlightEffectOffset": -0.5, "KeyFillHighlightHeight": 0.5, "KeyFillHighlightAmount": 0.4,
            "KeyFillHighlightColorBias": -0.25, "MaxHeadroom": 9999, "RefractionDistance0": -1, "RefractionDistance1": 0,
            "RefractionOpacity": 0.6, "RingShadowBlurRadius": 5, "RingShadowMask": 1, "RingShadowOffset": 8,
            "RingShadowOpacity": 0.06, "RingShadowStrokeWidth": 4, "SDRGradientDistance0": 0, "SDRGradientDistance1": 0,
            "SDRHoldingToneEnabled": 0, "SDRHoldingToneWhite": 1, "SDRShadowOpacity": 0, "ShadowAmount": 0,
            "ShadowBlurRadius": 0, "ShadowColorMatrixBlack": 0, "ShadowColorMatrixSaturation": 1, "ShadowColorMatrixWhite": 1,
            "ShadowDistanceOffset": 0, "ShadowHeight": 0, "ShadowVibrancyContribution": 0,
        ]
        var colors: [String: [Double]] = ["ShadowColorMatrixFillColor": [0, 0, 0, 0.3]]
        let t = min(1, max(0, (m - 64) / 96))
        n["BleedAmount"] = 0.35 * m
        n["BleedHeight"] = 0.35 * m
        n["BlurDistance0"] = -m / 2
        n["BlurOpacity0"] = 0.8 * t
        n["BlurOpacity1"] = 0.4 * t
        n["InnerRefractionAmount"] = -min(60, m / 2)
        n["InnerRefractionHeight"] = min(20, m / 4)
        n["OuterRefractionAmount"] = max(16, m / 4)
        n["OuterRefractionHeight"] = max(16, m / 5)
        n["ShadowRadius"] = 4 + 20 * t
        if dark {
            n["BleedColorMatrixBlack"] = 0.125; n["BleedColorMatrixSaturation"] = 1; n["BleedColorMatrixWhite"] = 0.5
            n["BleedDarkenBlend"] = 0
            n["BleedOpacity"] = 0.8 * t
            n["BlurFillDarkenOpacity"] = 0.9; n["BlurFillLightenOpacity"] = 0
            n["Clamp"] = 1.30831
            n["FaceColorMatrixBlack"] = 0.125; n["FaceColorMatrixSaturation"] = 1.3; n["FaceColorMatrixWhite"] = 1.125
            let ml = max(0.35, 0.6 - 0.6 * t)
            n["FaceColorMatrixMaxLuma"] = ml; n["FaceColorMatrixMaxLumaSDR"] = ml
            colors["FaceColorMatrixFillColor"] = [0, 0, 0, 0]
            n["KeyFillHighlightSpread"] = 1.309; n["KeyFillHighlightSpreadSDR"] = 1.309
            n["ShadowOpacity"] = 0.04 + 0.56 * t
        } else {
            n["BleedColorMatrixBlack"] = 0.9; n["BleedColorMatrixSaturation"] = 1.2; n["BleedColorMatrixWhite"] = 1
            n["BleedDarkenBlend"] = 1
            n["BleedOpacity"] = 0.5 * t
            n["BlurFillDarkenOpacity"] = 0; n["BlurFillLightenOpacity"] = 0.9
            n["Clamp"] = 1.06961
            n["FaceColorMatrixBlack"] = 0.4; n["FaceColorMatrixSaturation"] = 1.2; n["FaceColorMatrixWhite"] = 1.03
            n["FaceColorMatrixMaxLuma"] = 1; n["FaceColorMatrixMaxLumaSDR"] = 0.94
            colors["FaceColorMatrixFillColor"] = [1, 1, 1, 0.2]
            n["KeyFillHighlightSpread"] = 1.67552; n["KeyFillHighlightSpreadSDR"] = 1.85005
            n["ShadowOpacity"] = 0.04 + 0.36 * t
        }
        n["BleedBlurRadius"] = (n["BleedOpacity"] ?? 0) > 0 ? min(160, 0.35 * m) : 0

        if style == .clear {
            for k in ["BleedAmount", "BleedHeight", "BleedBlurRadius", "BleedOpacity", "BlurFillBlurRadius",
                      "BlurFillLightenOpacity", "BlurFillDarkenOpacity", "BlurFillNormalOpacity", "RefractionOpacity",
                      "RingShadowBlurRadius", "RingShadowMask", "RingShadowOffset", "RingShadowOpacity",
                      "RingShadowStrokeWidth", "ShadowOpacity", "ShadowRadius"] { n[k] = 0 }
            n["BleedColorMatrixBlack"] = 0.75; n["BleedColorMatrixSaturation"] = 1.2; n["BleedColorMatrixWhite"] = 1
            n["BleedDarkenBlend"] = 1
            n["BlurOpacity0"] = 1; n["BlurOpacity1"] = 0.5; n["BlurRadius"] = 0.75
            n["Clamp"] = 1.19175
            n["FaceColorMatrixBlack"] = 0.125; n["FaceColorMatrixSaturation"] = 1.06; n["FaceColorMatrixWhite"] = 1.08
            n["FaceColorMatrixMaxLuma"] = 1; n["FaceColorMatrixMaxLumaSDR"] = 1
            colors["FaceColorMatrixFillColor"] = [1, 1, 1, 0]
            n["KeyFillHighlightSpread"] = 1.309; n["KeyFillHighlightSpreadSDR"] = 1.309
            n["InnerRefractionAmount"] = -min(60, 0.65 * m); n["InnerRefractionHeight"] = min(20, 0.36 * m)
            n["OuterRefractionAmount"] = m / 5; n["OuterRefractionHeight"] = m / 8
            n["ShadowAmount"] = min(75, 0.625 * m); n["ShadowHeight"] = 0.4 * m; n["ShadowColorMatrixSaturation"] = 1.2
            colors["ShadowColorMatrixFillColor"] = [0, 0, 0, 0.1]
        }
        if !keyWindow || subdued {
            for k in ["BleedBlurRadius", "BleedOpacity", "BlurDistance0", "BlurDistance1", "OuterRefractionAmount",
                      "OuterRefractionHeight", "RefractionOpacity", "RingShadowOpacity", "ShadowOpacity", "ShadowRadius"] { n[k] = 0 }
            n["SDRGradientDistance0"] = 1; n["SDRGradientDistance1"] = 1
            if style == .clear {
                n["BlurOpacity1"] = 1; n["BlurOpacity2"] = 1
                n["BlurRadius"] = 5 + 5 * min(1, max(0, (m - 48) / 72))
                n["Clamp"] = 1
                n["FaceColorMatrixBlack"] = dark ? 0.05 : 0.2; n["FaceColorMatrixSaturation"] = 1
                n["FaceColorMatrixWhite"] = dark ? 0.8 : 0.95
                colors["FaceColorMatrixFillColor"] = [1, 1, 1, dark ? 0.05 : 0.1]
            } else {
                n["BlurOpacity0"] = 0.4 + 0.4 * t; n["BlurOpacity1"] = 0.4 + 0.4 * t; n["BlurOpacity2"] = 1
                n["KeyFillHighlightAmount"] = 0.5; n["KeyFillHighlightColorBias"] = -0.1875
                n["KeyFillHighlightSpread"] = 2.0944; n["KeyFillHighlightSpreadSDR"] = 2.0944
                if dark { n["FaceColorMatrixBlack"] = 0.08 } else { n["FaceColorMatrixWhite"] = 0.96; n["Clamp"] = 1 }
            }
        }
        let edge = Self.edgeHighlight(scale: scale)
        n["KeyFillHighlightHeight"] = edge; n["KeyFillHighlightEffectOffset"] = -edge
        if scale > 2 { n["KeyFillHighlightColorBias"] = (n["KeyFillHighlightColorBias"] ?? 0) * 1.2 }
        return MetalGlassInputs(numbers: n, colors: colors, shadowOffset: [0, 8])
    }

    public func scene(name: String = "recipe", canvas: [Double] = [400, 300], scale: Double = 2,
                      elements frames: [(frame: [Double], cornerRadius: Double)], layerScale: Double = 1) -> MetalGlassScene {
        let m = (frames.map { min($0.frame[2], $0.frame[3]) }.min() ?? 100 * layerScale) / layerScale
        let i = inputs(m: m, scale: scale)
        let flat = style == .clear || !keyWindow || subdued
        let ov = (flat || m <= 64) ? 0 : 0.5
        let elements = frames.map { MetalGlassElement(frame: $0.frame, cornerRadius: $0.cornerRadius, continuous: true, gradientOvalization: ov) }
        let margin: Double = (subdued && style == .regular) ? 16 : flat ? Self.edgeHighlight(scale: scale) : (i.num("BleedOpacity") > 0 ? i.num("BleedAmount") : max(16, m / 4))
        var rim = MetalGlassRim()
        rim.keySpread = Self.rimSpread(m)
        rim.fillSpread = rim.keySpread
        if style == .clear {
            rim.matrix = [1.3192, -0.0478, -0.0047, 0, 0.2, -0.0142, 1.286, -0.0048, 0, 0.2, -0.0142, -0.0476, 1.329, 0, 0.2, 0, 0, 0, 1, 0]
        }
        if !keyWindow || subdued { rim.opacity = 0 }
        let fillBias = dark ? 0.9375 : -0.25
        let fill = MetalGlassTint(matrix: [0.3125, 0, 0, 0, fillBias, 0, 0.3125, 0, 0, fillBias, 0, 0, 0.3125, 0, fillBias,
                                           0, 0, 0, interacting ? 0.1 : 0, 0], clamp: 0, distances: [-1, 0, 10], alphas: [1, 1, 1], fillOffset: 0)
        var s = MetalGlassScene(name: name, canvas: canvas, scale: scale,
                                backdropScale: Self.backdropScale(interiorBlur: i.num("BlurOpacity0") * i.num("BlurRadius"), dark: dark, clear: style == .clear, scale: scale), marginWidth: margin,
                                smoothness: smoothness, elements: elements, inputs: i, rim: rim, tint: tint)
        if let t = s.tint, t.fillOffset < 0 { s.tint?.fillOffset = -Self.edgeHighlight(scale: scale) }
        s.contentFill = interacting ? fill : nil
        return s
    }
}

public enum MetalGlassUniforms {
    public static let displacement_mat = 0
    public static let inner_refraction_amount = 4
    public static let inner_refraction_inv_height = 5
    public static let outer_refraction_amount = 6
    public static let outer_refraction_inv_height = 7
    public static let refraction_threshold0 = 8
    public static let refraction_threshold1 = 9
    public static let blur_radius = 10
    public static let edge_bleed_blur_radius = 11
    public static let edge_bleed_amount = 12
    public static let edge_bleed_inv_height = 13
    public static let shadow_amount = 14
    public static let shadow_inv_height = 15
    public static let shadow_offset = 16
    public static let shadow_blur_radius = 18
    public static let shadow_inv_radius = 19
    public static let face_cm0 = 20
    public static let bleed_cm0 = 32
    public static let shadow_cm0 = 44
    public static let shadow_contribution = 56
    public static let shadow_face_opacity = 57
    public static let blur_alpha0 = 58
    public static let blur_dist0 = 62
    public static let edge_bleed_dist0 = 66
    public static let edge_bleed_dist1 = 67
    public static let edge_bleed_opacity = 68
    public static let face_opacity = 69
    public static let bleed_darken = 70
    public static let shadow_dist_offset = 72
    public static let shadow_opacity = 73
    public static let refraction_opacity = 74
    public static let holding_tone_opacity = 75
    public static let sdr_shadow_dist0 = 76
    public static let sdr_shadow_inv = 77
    public static let ring_shadow_offset = 78
    public static let ring_shadow_stroke_width = 80
    public static let ring_shadow_radius = 81
    public static let ring_shadow_opacity = 82
    public static let ring_shadow_mask = 83
    public static let key_fill_highlight_dir = 84
    public static let key_fill_highlight_height = 86
    public static let key_fill_highlight_spread = 87
    public static let key_fill_highlight_amount = 88
    public static let key_fill_highlight_effect_offset = 89
    public static let key_fill_highlight_color_bias = 90
    public static let blur_fill_blur_radius = 91
    public static let blur_fill_lighten_opacity = 92
    public static let blur_fill_darken_opacity = 93
    public static let blur_fill_normal_opacity = 94
    public static let aberration_amount = 95
    public static let aberration_dir = 96
    public static let inv_aberration_height = 98
    public static let aberration_offset = 99
    public static let sdr_white_value = 100
    public static let clamp_limit = 101
    public static let face_color_matrix_max_luma_complement = 102
    public static let preserve_hue = 103
    public static let blur_fill_enabled = 104
    public static let stroke_mode = 105
    public static let highlight_extension = 106
    public static let wants_highlight_bias_correction = 107
    public static let sdf_arg = 108
    public static let sdf_tr = 112
    public static let sdf_arg2 = 116
    public static let flag_c = 120
    public static let flag_r = 121
    public static let flag_e = 122
    public static let edr_scale = 123
    public static let shape_center = 124
    public static let capture_origin = 126
    public static let points_to_texels = 128
    public static let device_scale = 129
    public static let element_count = 130
    public static let smoothness = 131
    public static let canvas_size = 132
    public static let origin_px = 134
    public static let elements = 136
    public static let elementStride = 12
    public static let maxElements = 16
    public static let shape_xform = elements + elementStride * maxElements
    public static let count = shape_xform + 4

    public static let fields: [(String, Int)] = [
            ("displacement_mat", displacement_mat), ("inner_refraction_amount", inner_refraction_amount),
            ("inner_refraction_inv_height", inner_refraction_inv_height), ("outer_refraction_amount", outer_refraction_amount),
            ("outer_refraction_inv_height", outer_refraction_inv_height), ("refraction_threshold0", refraction_threshold0),
            ("refraction_threshold1", refraction_threshold1), ("blur_radius", blur_radius),
            ("edge_bleed_blur_radius", edge_bleed_blur_radius), ("edge_bleed_amount", edge_bleed_amount),
            ("edge_bleed_inv_height", edge_bleed_inv_height), ("shadow_amount", shadow_amount),
            ("shadow_inv_height", shadow_inv_height), ("shadow_offset", shadow_offset),
            ("shadow_blur_radius", shadow_blur_radius), ("shadow_inv_radius", shadow_inv_radius),
            ("face_cm0", face_cm0), ("bleed_cm0", bleed_cm0), ("shadow_cm0", shadow_cm0),
            ("shadow_contribution", shadow_contribution), ("shadow_face_opacity", shadow_face_opacity),
            ("blur_alpha0", blur_alpha0), ("blur_dist0", blur_dist0), ("edge_bleed_dist0", edge_bleed_dist0),
            ("edge_bleed_dist1", edge_bleed_dist1), ("edge_bleed_opacity", edge_bleed_opacity),
            ("face_opacity", face_opacity), ("bleed_darken", bleed_darken), ("shadow_dist_offset", shadow_dist_offset),
            ("shadow_opacity", shadow_opacity), ("refraction_opacity", refraction_opacity),
            ("holding_tone_opacity", holding_tone_opacity), ("sdr_shadow_dist0", sdr_shadow_dist0),
            ("sdr_shadow_inv", sdr_shadow_inv), ("ring_shadow_offset", ring_shadow_offset),
            ("ring_shadow_stroke_width", ring_shadow_stroke_width), ("ring_shadow_radius", ring_shadow_radius),
            ("ring_shadow_opacity", ring_shadow_opacity), ("ring_shadow_mask", ring_shadow_mask),
            ("key_fill_highlight_dir", key_fill_highlight_dir), ("key_fill_highlight_height", key_fill_highlight_height),
            ("key_fill_highlight_spread", key_fill_highlight_spread), ("key_fill_highlight_amount", key_fill_highlight_amount),
            ("key_fill_highlight_effect_offset", key_fill_highlight_effect_offset),
            ("key_fill_highlight_color_bias", key_fill_highlight_color_bias), ("blur_fill_blur_radius", blur_fill_blur_radius),
            ("blur_fill_lighten_opacity", blur_fill_lighten_opacity), ("blur_fill_darken_opacity", blur_fill_darken_opacity),
            ("blur_fill_normal_opacity", blur_fill_normal_opacity), ("aberration_amount", aberration_amount),
            ("aberration_dir", aberration_dir), ("inv_aberration_height", inv_aberration_height),
            ("aberration_offset", aberration_offset), ("sdr_white_value", sdr_white_value), ("clamp_limit", clamp_limit),
            ("face_color_matrix_max_luma_complement", face_color_matrix_max_luma_complement),
            ("preserve_hue", preserve_hue), ("blur_fill_enabled", blur_fill_enabled), ("stroke_mode", stroke_mode),
            ("highlight_extension", highlight_extension), ("wants_highlight_bias_correction", wants_highlight_bias_correction),
            ("sdf_arg", sdf_arg), ("sdf_tr", sdf_tr), ("sdf_arg2", sdf_arg2), ("flag_c", flag_c), ("flag_r", flag_r),
            ("flag_e", flag_e), ("edr_scale", edr_scale), ("shape_center", shape_center), ("capture_origin", capture_origin),
            ("points_to_texels", points_to_texels), ("device_scale", device_scale), ("element_count", element_count),
            ("smoothness", smoothness), ("canvas_size", canvas_size), ("origin_px", origin_px), ("elements", elements),
            ("element_stride", elementStride), ("shape_xform", shape_xform),
        ]

    public static var metalDefines: String {
        fields.map { "#define U_\($0.0) \($0.1)" }.joined(separator: "\n")
    }
}

public struct MetalGlassCapture: Hashable {
    public var originPoints: [Double]
    public var width: Int
    public var height: Int
    public var texelsPerPoint: Double

    public init(originPoints: [Double], width: Int, height: Int, texelsPerPoint: Double) {
        self.originPoints = originPoints
        self.width = width
        self.height = height
        self.texelsPerPoint = texelsPerPoint
    }

    public init(scene: MetalGlassScene) {
        let u = scene.unionFrame
        let m = scene.marginWidth
        let s = scene.backdropScale * scene.scale
        texelsPerPoint = s
        let snap = scene.renderOptions.captureSnap
        let align: Double = snap.hasPrefix("down") ? (Double(snap.dropFirst(4)) ?? 1) : 1
        func lo(_ v: Double) -> Double { snap == "none" ? v : (snap == "nearest" ? v.rounded() : (v / align).rounded(.down) * align) }
        func hi(_ v: Double) -> Double { snap == "none" ? v.rounded(.up) : (snap == "nearest" ? v.rounded() : v.rounded(.up)) }
        let x0 = lo((u[0] - m) * s), y0 = lo((u[1] - m) * s)
        let x1 = hi((u[0] + u[2] + m) * s), y1 = hi((u[1] + u[3] + m) * s)
        originPoints = [x0 / s, y0 / s]
        width = max(1, Int((x1 - x0).rounded(.up)))
        height = max(1, Int((y1 - y0).rounded(.up)))
    }
}

public struct MetalGlassVariant: Equatable {
    public var c: Bool
    public var r: Bool
    public var e: Bool

    public var name: String {
        switch (c, r, e) {
        case (false, false, false): return "minimal"
        case (true, false, false): return "c"
        case (false, true, false): return "r"
        case (false, false, true): return "e"
        case (true, false, true): return "ce"
        case (true, true, false): return "cr"
        case (false, true, true): return "re"
        case (true, true, true): return "all"
        }
    }
}

public struct MetalGlassColorMatrix: Equatable {
    public var rows: [[Double]]

    public init(rows: [[Double]]) { self.rows = rows }

    public static let identity = MetalGlassColorMatrix(rows: [[1, 0, 0, 0, 0], [0, 1, 0, 0, 0], [0, 0, 1, 0, 0]])

    public static let luma: [Double] = [0.2126, 0.7152, 0.0722]

    static let rgbToYcc: [[Double]] = [[0.2126, 0.7152, 0.0722, 0, 0], [-0.1146, -0.3854, 0.5, 0, 0.5],
                                       [0.5, -0.4542, -0.0458, 0, 0.5], [0, 0, 0, 1, 0]]
    static let yccToRgb: [[Double]] = [[1, 0, 1.5748, 0, -0.7874], [1, -0.187324, -0.468124, 0, 0.327724],
                                       [1, 1.8556, 0, 0, -0.9278], [0, 0, 0, 1, 0]]

    static func concat(_ a: [[Double]], _ b: [[Double]]) -> [[Double]] {
        var o = [[Double]](repeating: [Double](repeating: 0, count: 5), count: 4)
        for i in 0..<4 {
            for j in 0..<5 {
                var v = 0.0
                for k in 0..<4 { v += a[i][k] * b[k][j] }
                if j == 4 { v += a[i][4] }
                o[i][j] = v
            }
        }
        return o
    }

    public static func yccComposite(white: Double, black: Double, saturation: Double, fill: [Double]?) -> MetalGlassColorMatrix {
        let s = saturation
        let levels: [[Double]] = [[white - black, 0, 0, 0, black], [0, 1, 0, 0, 0], [0, 0, 1, 0, 0], [0, 0, 0, 1, 0]]
        let sat: [[Double]] = [[1, 0, 0, 0, 0], [0, s, 0, 0, 0.5 - 0.5 * s], [0, 0, s, 0, 0.5 - 0.5 * s], [0, 0, 0, 1, 0]]
        var t = concat(yccToRgb, concat(sat, concat(levels, rgbToYcc)))
        if let f = fill, f.count >= 4 {
            let a = f[3]
            for i in 0..<4 { for j in 0..<5 { t[i][j] *= (1 - a) } }
            for i in 0..<3 { t[i][4] += f[i] * a }
            t[3][3] += a
        }
        return MetalGlassColorMatrix(rows: Array(t[0..<3]))
    }

    public var shaderRows: [[Double]] { rows.map { [$0[0], $0[1], $0[2], $0[4]] } }
}

public enum MetalGlassPacker {
    static func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }

    public static func shadowVibrancyContribution(_ i: MetalGlassInputs) -> Double {
        i.num("ShadowOpacity") <= 0 ? 0 : i.num("ShadowVibrancyContribution")
    }

    public static func blurFillOpacities(_ i: MetalGlassInputs) -> (lighten: Double, darken: Double, normal: Double) {
        var l = clamp01(i.num("BlurFillLightenOpacity"))
        var d = clamp01(i.num("BlurFillDarkenOpacity"))
        let s = l + d
        if s > 1 { l /= s; d /= s }
        return (l, d, clamp01(i.num("BlurFillNormalOpacity")))
    }

    public static func flags(_ i: MetalGlassInputs) -> MetalGlassVariant {
        let e = i.num("BleedOpacity") != 0 || i.num("AberrationAmount") != 0 || shadowVibrancyContribution(i) != 0
        let ops = [i.num("BlurOpacity0"), i.num("BlurOpacity1"), i.num("BlurOpacity2"), i.num("BlurOpacity3")]
        let r = i.num("InnerRefractionAmount") != 0 || i.num("OuterRefractionAmount") != 0
            || (i.num("BlurRadius") != 0 && !(ops[0] == ops[1] && ops[1] == ops[2] && ops[2] == ops[3]))
        let f = blurFillOpacities(i)
        let fillEnabled = f.lighten > 0 || f.darken > 0 || f.normal > 0
        let c = i.num("RingShadowOpacity") != 0 || fillEnabled || i.num("KeyFillHighlightHeight") != 0
        return MetalGlassVariant(c: c, r: r, e: e)
    }

    public static func hdrFactor(_ i: MetalGlassInputs, headroom: Double) -> Double {
        let mh = i.num("MaxHeadroom")
        guard mh > 1.0000001 else { return 1 }
        let h = min(headroom, mh)
        return (h < 1 ? 0 : h - 1) / (mh - 1)
    }

    public static func sdfArgs(_ e: MetalGlassElement) -> (arg: [Float], tr: [Float], arg2: [Float]) {
        let hw = e.frame[2] / 2, hh = e.frame[3] / 2
        let r = min(max(0.01, e.cornerRadius), min(hw, hh))
        let rr = e.continuous ? -r : r
        func sm(_ h: Double) -> Double { rr < 0 ? clamp01((-1.528665 - h / rr) * -1.8915572) : 1 }
        return ([Float(hw), Float(hh), 4, Float(e.gradientOvalization)], [1, 0, 0, 1],
                [Float(sm(hw)), Float(sm(hh)), Float(r), 0])
    }

    static func shadowFillAlpha(_ i: MetalGlassInputs, hdr: Double) -> Double {
        let a = i.color("ShadowColorMatrixFillColor")?[3] ?? 0
        let sdr = i.num("SDRShadowOpacity")
        return sdr > 0 ? a + sdr * (1 - hdr) : a
    }

    public static func pack(scene: MetalGlassScene, capture: MetalGlassCapture) -> [Float] {
        let i = scene.inputs
        var u = [Float](repeating: 0, count: GU.count)
        func set(_ k: Int, _ v: Double) { u[k] = Float(v) }
        let S = capture.texelsPerPoint
        let K = S * 1.6
        let hdr = hdrFactor(i, headroom: scene.renderOptions.headroom)

        set(GU.displacement_mat + 0, S / Double(capture.width))
        set(GU.displacement_mat + 1, 0)
        set(GU.displacement_mat + 2, 0)
        set(GU.displacement_mat + 3, S / Double(capture.height))
        set(GU.inner_refraction_amount, i.num("InnerRefractionAmount"))
        set(GU.inner_refraction_inv_height, 1 / i.num("InnerRefractionHeight"))
        set(GU.outer_refraction_amount, i.num("OuterRefractionAmount"))
        set(GU.outer_refraction_inv_height, 1 / i.num("OuterRefractionHeight"))
        set(GU.refraction_threshold0, i.num("RefractionDistance0"))
        set(GU.refraction_threshold1, i.num("RefractionDistance1"))
        set(GU.blur_radius, i.num("BlurRadius") * K)
        let bleedBlur = i.num("BleedOpacity") > 0 ? 0.5 * i.num("BleedBlurRadius") : 0
        set(GU.edge_bleed_blur_radius, bleedBlur * K)
        set(GU.edge_bleed_amount, i.num("BleedAmount"))
        set(GU.edge_bleed_inv_height, 1 / i.num("BleedHeight"))
        set(GU.shadow_amount, i.num("ShadowAmount"))
        set(GU.shadow_inv_height, 1 / i.num("ShadowHeight"))
        let so = i.shadowOffset ?? [0, 10]
        set(GU.shadow_offset + 0, -so[0])
        set(GU.shadow_offset + 1, -so[1])
        let svc = shadowVibrancyContribution(i)
        let shadowBlur = (i.num("ShadowOpacity") * svc) > 0 ? 0.5 * i.num("ShadowBlurRadius") : 0
        set(GU.shadow_blur_radius, shadowBlur * K)
        set(GU.shadow_inv_radius, 1 / i.num("ShadowRadius"))

        func cm(_ prefix: String, at base: Int, fill: Bool) {
            let m = MetalGlassColorMatrix.yccComposite(white: i.num(prefix + "White"), black: i.num(prefix + "Black"),
                                                       saturation: i.num(prefix + "Saturation"),
                                                       fill: fill ? i.color(prefix + "FillColor") : nil)
            for (r, row) in m.shaderRows.enumerated() {
                for c in 0..<4 { set(base + r * 4 + c, row[c]) }
            }
        }
        cm("FaceColorMatrix", at: GU.face_cm0, fill: true)
        cm("BleedColorMatrix", at: GU.bleed_cm0, fill: true)
        do {
            var f = i.color("ShadowColorMatrixFillColor") ?? [0, 0, 0, 0]
            f[3] = shadowFillAlpha(i, hdr: hdr)
            let m = MetalGlassColorMatrix.yccComposite(white: i.num("ShadowColorMatrixWhite"), black: i.num("ShadowColorMatrixBlack"),
                                                       saturation: i.num("ShadowColorMatrixSaturation"), fill: f)
            for (r, row) in m.shaderRows.enumerated() { for c in 0..<4 { set(GU.shadow_cm0 + r * 4 + c, row[c]) } }
        }
        set(GU.shadow_contribution, svc)
        set(GU.shadow_face_opacity, shadowFillAlpha(i, hdr: hdr))
        let op = (0..<4).map { i.num("BlurOpacity\($0)") }
        set(GU.blur_alpha0 + 0, op[0])
        set(GU.blur_alpha0 + 1, op[0] - op[1])
        set(GU.blur_alpha0 + 2, op[1] - op[2])
        set(GU.blur_alpha0 + 3, op[2] - op[3])
        for k in 0..<4 { set(GU.blur_dist0 + k, i.num("BlurDistance\(k)")) }
        set(GU.edge_bleed_dist0, i.num("BleedDistance0"))
        set(GU.edge_bleed_dist1, i.num("BleedDistance1"))
        set(GU.edge_bleed_opacity, clamp01(i.num("BleedOpacity")))
        set(GU.face_opacity, clamp01(i.num("FaceOpacity")))
        let darken = i.num("BleedDarkenBlend") != 0
        set(GU.bleed_darken + 0, darken ? 1 : -1)
        set(GU.bleed_darken + 1, darken ? 0 : 1)
        set(GU.shadow_dist_offset, i.num("ShadowDistanceOffset"))
        set(GU.shadow_opacity, clamp01(i.num("ShadowOpacity")))
        set(GU.refraction_opacity, i.num("RefractionOpacity"))
        set(GU.holding_tone_opacity, i.num("SDRHoldingToneEnabled") != 0 ? 1 - hdr : 0)
        let g0 = i.num("SDRGradientDistance0"), g1 = i.num("SDRGradientDistance1")
        set(GU.sdr_shadow_dist0, g0)
        set(GU.sdr_shadow_inv, abs(g1 - g0) < 1e-4 ? 10000 : 1 / (g1 - g0))
        set(GU.ring_shadow_offset + 0, 0)
        set(GU.ring_shadow_offset + 1, -i.num("RingShadowOffset"))
        set(GU.ring_shadow_stroke_width, i.num("RingShadowStrokeWidth"))
        set(GU.ring_shadow_radius, i.num("RingShadowBlurRadius"))
        set(GU.ring_shadow_opacity, clamp01(i.num("RingShadowOpacity")))
        set(GU.ring_shadow_mask, i.num("RingShadowMask"))
        let th = i.num("KeyFillHighlightAngle")
        set(GU.key_fill_highlight_dir + 0, sin(th))
        set(GU.key_fill_highlight_dir + 1, -cos(th))
        set(GU.key_fill_highlight_height, i.num("KeyFillHighlightHeight"))
        let spread = i.num("KeyFillHighlightSpreadSDR") + (i.num("KeyFillHighlightSpread") - i.num("KeyFillHighlightSpreadSDR")) * hdr
        set(GU.key_fill_highlight_spread, cos(spread))
        let amt = i.num("KeyFillHighlightAmount")
        set(GU.key_fill_highlight_amount, amt != 0 ? 1 / amt - 2 : 0)
        let eo = i.num("KeyFillHighlightEffectOffset")
        set(GU.key_fill_highlight_effect_offset, eo)
        let bias = i.num("KeyFillHighlightColorBias")
        set(GU.key_fill_highlight_color_bias, bias)
        let f = blurFillOpacities(i)
        let fillEnabled = f.lighten > 0 || f.darken > 0 || f.normal > 0
        set(GU.blur_fill_blur_radius, fillEnabled ? i.num("BlurFillBlurRadius") * K : 0)
        set(GU.blur_fill_lighten_opacity, f.lighten)
        set(GU.blur_fill_darken_opacity, f.darken)
        set(GU.blur_fill_normal_opacity, f.normal)
        set(GU.aberration_amount, i.num("AberrationAmount"))
        let phi = i.num("AberrationAngle")
        set(GU.aberration_dir + 0, cos(phi))
        set(GU.aberration_dir + 1, sin(phi))
        set(GU.inv_aberration_height, 1 / i.num("AberrationHeight"))
        set(GU.aberration_offset, i.num("AberrationOffset"))
        set(GU.sdr_white_value, i.num("SDRHoldingToneWhite"))
        let clampIn = i.num("Clamp")
        set(GU.clamp_limit, clampIn > 0 ? pow(clampIn, 1 / scene.renderOptions.targetGamma) : 0)
        let maxLuma = i.num("FaceColorMatrixMaxLumaSDR") + (i.num("FaceColorMatrixMaxLuma") - i.num("FaceColorMatrixMaxLumaSDR")) * hdr
        set(GU.face_color_matrix_max_luma_complement, 1 - clamp01(maxLuma))
        set(GU.preserve_hue, i.num("ClampPreserveHue") != 0 ? 1 : 0)
        set(GU.blur_fill_enabled, fillEnabled ? 1 : 0)
        let h = i.num("KeyFillHighlightHeight")
        set(GU.stroke_mode, (eo < 0 && abs(h + eo) < 0.001) ? 1 : 0)
        set(GU.highlight_extension, eo < 0 ? 1 : 0)
        set(GU.wants_highlight_bias_correction, bias != 0 ? 1 : 0)

        let fl = flags(i)
        set(GU.flag_c, fl.c ? 1 : 0)
        set(GU.flag_r, fl.r ? 1 : 0)
        set(GU.flag_e, fl.e ? 1 : 0)
        set(GU.edr_scale, 1)

        let e0 = scene.elements[0]
        let s0 = sdfArgs(e0)
        for k in 0..<4 {
            u[GU.sdf_arg + k] = s0.arg[k]
            u[GU.sdf_tr + k] = s0.tr[k]
            u[GU.sdf_arg2 + k] = s0.arg2[k]
        }
        set(GU.shape_center + 0, e0.frame[0] + e0.frame[2] / 2)
        set(GU.shape_center + 1, e0.frame[1] + e0.frame[3] / 2)
        set(GU.capture_origin + 0, capture.originPoints[0])
        set(GU.capture_origin + 1, capture.originPoints[1])
        set(GU.points_to_texels, S)
        set(GU.device_scale, scene.scale)
        let n = min(GU.maxElements, scene.elements.count)
        if let X = scene.shapeTransform, X.count == 4, X[2] > 0, X[3] > 0, X[2] != 1 || X[3] != 1 {
            for k in 0..<4 { set(GU.shape_xform + k, X[k]) }
        }
        set(GU.element_count, Double(n))
        set(GU.smoothness, scene.smoothness)
        for (i, e) in scene.elements.prefix(n).enumerated() {
            let a = sdfArgs(e)
            let b = GU.elements + i * GU.elementStride
            set(b + 0, e.frame[0] + e.frame[2] / 2)
            set(b + 1, e.frame[1] + e.frame[3] / 2)
            for k in 0..<4 {
                u[b + 4 + k] = a.arg[k]
                u[b + 8 + k] = a.arg2[k]
            }
        }
        set(GU.canvas_size + 0, scene.canvas[0])
        set(GU.canvas_size + 1, scene.canvas[1])
        set(GU.origin_px + 0, scene.originPx[0])
        set(GU.origin_px + 1, scene.originPx[1])
        for k in Array(GU.face_cm0..<(GU.shadow_cm0 + 12)) + Array(GU.blur_alpha0..<(GU.aberration_dir + 2)) {
            u[k] = MetalGlassHalf.round(u[k])
        }
        return u
    }
}

public enum MetalGlassTintPacker {
    public static func pack(_ t: MetalGlassTint, gamma: Double = 1, offscreen8: Bool = false) -> [Float] {
        var v = [Float](repeating: 0, count: 36)
        for k in 0..<min(20, t.matrix.count) { v[k] = Float(t.matrix[k]) }
        v[20] = Float(t.clamp > 0 ? pow(t.clamp, 1 / gamma) : 0)
        for k in 0..<3 {
            v[22 + k] = Float(t.distances[min(k, t.distances.count - 1)])
            v[25 + k] = Float(t.alphas[min(k, t.alphas.count - 1)])
        }
        v[28] = Float(t.fillOffset)
        for k in 0..<4 { v[29 + k] = Float(t.bezier[k]) }
        v[33] = offscreen8 ? 1 : 0
        if offscreen8 { for k in 0...20 { v[k] = MetalGlassHalf.round(v[k]) } }
        return v
    }
}

public enum MetalGlassForegroundPacker {
    public static func pack(_ f: MetalGlassForeground, scale: Double, width: Int, height: Int) -> [Float] {
        var v = [Float](repeating: 0, count: 22)
        v[0] = Float(scale / Double(width)); v[3] = Float(scale / Double(height))
        v[4] = Float(f.refractionAmount); v[5] = Float(1 / f.refractionHeight); v[6] = Float(f.refractionOffset)
        v[7] = Float(f.aberrationAmount); v[8] = Float(1 / f.aberrationHeight); v[9] = Float(f.aberrationOffset)
        v[10] = Float(cos(f.aberrationAngle)); v[11] = Float(sin(f.aberrationAngle))
        v[12] = Float(f.edgeStart); v[13] = Float(f.edgeEnd)
        v[14] = Float(min(1, max(0, f.edgeOpacityStart))); v[15] = Float(min(1, max(0, f.edgeOpacityEnd)))
        v[16] = Float(cos(f.refractionAngle)); v[17] = Float(sin(f.refractionAngle))
        return v
    }
}

public enum MetalGlassRimPacker {
    public static func pack(_ r: MetalGlassRim, effectOffset: Double = 0, gamma: Double = 1) -> [Float] {
        var v = [Float](repeating: 0, count: 52)
        for k in 0..<min(20, r.matrix.count) { v[k] = Float(r.matrix[k]) }
        v[20] = Float(r.clamp > 0 ? pow(r.clamp, 1 / gamma) : 0)
        v[21] = 0
        let kH = r.keyHeight, kS = r.keySpread, kA = r.keyAngle
        let fH = r.fillHeight, fS = r.fillSpread, fA = r.fillAngle
        let dHS = r.diffuseHeightScale, dSS = r.diffuseSpreadScale, dAS = r.diffuseAmountScale
        let P0 = [kH, cos(kS), 1 / r.keyAmount - 2, sin(kA)]
        let P1 = [-cos(kA), fH, cos(fS), 1 / r.fillAmount - 2]
        let P2 = [sin(fA), -cos(fA), r.curvature, effectOffset]
        let P3 = [dHS * kH, cos(dSS * kS), 1 / (dAS * r.keyAmount) - 2, dHS * fH]
        let P4 = [cos(dSS * fS), 1 / (dAS * r.fillAmount) - 2, 1, 0]
        for (k, x) in (P0 + P1 + P2 + P3 + P4).enumerated() { v[22 + k] = Float(x) }
        for k in 0..<4 {
            v[42 + k] = Float(k < 3 ? r.keyColor[k] * r.keyColor[3] : r.keyColor[3])
            v[46 + k] = Float(k < 3 ? r.fillColor[k] * r.fillColor[3] : r.fillColor[3])
        }
        v[50] = Float(r.opacity)
        return v
    }
}

public enum MetalGlassSDF {
    public static func roundedRect(_ p: (x: Double, y: Double), center: (x: Double, y: Double), half: (w: Double, h: Double), radius: Double) -> Double {
        let r = max(0, min(radius, min(half.w, half.h)))
        let qx = abs(p.x - center.x) - (half.w - r)
        let qy = abs(p.y - center.y) - (half.h - r)
        let ox = max(qx, 0), oy = max(qy, 0)
        return (ox * ox + oy * oy).squareRoot() + min(max(qx, qy), 0) - r
    }

    public static func smoothUnion(_ a: (d: Double, nx: Double, ny: Double), _ b: (d: Double, nx: Double, ny: Double), smoothness k0: Double) -> (d: Double, nx: Double, ny: Double) {
        let k = k0 * min(1, max(0, 0.5 - 0.5 * (a.nx * b.nx + a.ny * b.ny)))
        if k <= 0 { return a.d <= b.d ? a : b }
        let t = min(1, max(0, (b.d - a.d) * 0.5 / k + 0.5))
        let d = b.d + (a.d - b.d) * t - k * t * (1 - t)
        return (d, b.nx + (a.nx - b.nx) * t, b.ny + (a.ny - b.ny) * t)
    }

    public static func distance(_ p: (x: Double, y: Double), elements: [MetalGlassElement], smoothness: Double) -> Double {
        func one(_ e: MetalGlassElement) -> (d: Double, nx: Double, ny: Double) {
            let c = (x: e.frame[0] + e.frame[2] / 2, y: e.frame[1] + e.frame[3] / 2)
            let d = roundedRect(p, center: c, half: (e.frame[2] / 2, e.frame[3] / 2), radius: e.cornerRadius)
            let eps = 0.01
            let dx = roundedRect((p.x + eps, p.y), center: c, half: (e.frame[2] / 2, e.frame[3] / 2), radius: e.cornerRadius) - d
            let dy = roundedRect((p.x, p.y + eps), center: c, half: (e.frame[2] / 2, e.frame[3] / 2), radius: e.cornerRadius) - d
            let l = max(1e-9, (dx * dx + dy * dy).squareRoot())
            return (d, dx / l, dy / l)
        }
        guard let first = elements.first else { return .infinity }
        var a = one(first)
        for e in elements.dropFirst() { a = smoothUnion(a, one(e), smoothness: smoothness) }
        return a.d
    }
}

public struct MetalGlassPyramidPlan: Equatable {
    public var c: Double
    public var cpx: Double
    public var downsampleCapture: Bool
    public var yUp: Bool
    public var windowTexels: [Int]
    public var capOrigin: [Int]
    public var capSize: [Int]
    public var l0Origin: [Int]
    public var dst0: [Int]
    public var noBaseMip: Bool
    public var mips: Int
    public var nTop: Int
    public var radiusL0: Double
    public var apron: Double
    public var grid: Int
    public var captureHalf: Bool
    public var extent: [Double] = [0, 0]

    public var skipsPyramid: Bool { radiusL0 <= 0 }
    public var pyramidBounds: [Int] { extent.map { Int(ceil($0 / Double(grid) - 1e-6)) * grid } }
    public static func lossyBounds(_ b: [Int]) -> Bool { b[0] % 16 == 0 && b[1] % 4 == 0 }
    public var captureLossyByRule: Bool { !captureHalf && MetalGlassPyramidPlan.lossyBounds(capSize) }
    public var pyramidLossyByRule: Bool { MetalGlassPyramidPlan.lossyBounds(noBaseMip ? pyramidBounds.map { $0 / 2 } : pyramidBounds) }

    public var texCoordBase: [Int] { [l0Origin[0] - capOrigin[0], l0Origin[1] - capOrigin[1]] }
    public var capOriginCanvas: [Int] { yUp ? [capOrigin[0], windowTexels[1] - capOrigin[1] - capSize[1]] : capOrigin }
    public var l0OriginCanvas: [Int] { yUp ? [l0Origin[0], windowTexels[1] - l0Origin[1] - dst0[1]] : l0Origin }
    public var texCoordBaseCanvas: [Int] { [l0OriginCanvas[0] - capOriginCanvas[0], l0OriginCanvas[1] - capOriginCanvas[1]] }

    public var storedSize: [Int] { noBaseMip ? [dst0[0] / 2, dst0[1] / 2] : dst0 }

    public var geometry: MetalGlassCapture {
        if skipsPyramid {
            return MetalGlassCapture(originPoints: [Double(capOriginCanvas[0]) / c, Double(capOriginCanvas[1]) / c],
                                     width: capSize[0], height: capSize[1], texelsPerPoint: c)
        }
        return MetalGlassCapture(originPoints: [Double(l0OriginCanvas[0]) / c, Double(l0OriginCanvas[1]) / c],
                                 width: storedSize[0], height: storedSize[1],
                                 texelsPerPoint: noBaseMip ? c / 2 : c)
    }

    public static func maxBlurRadiusPoints(_ i: MetalGlassInputs) -> Double {
        var r = i.num("BlurRadius")
        if i.num("BleedOpacity") > 0 { r = max(r, 0.5 * i.num("BleedBlurRadius")) }
        if i.num("ShadowOpacity") * MetalGlassPacker.shadowVibrancyContribution(i) > 0 { r = max(r, 0.5 * i.num("ShadowBlurRadius")) }
        let f = MetalGlassPacker.blurFillOpacities(i)
        if f.lighten > 0 || f.darken > 0 || f.normal > 0 { r = max(r, i.num("BlurFillBlurRadius")) }
        return max(0, r)
    }

    public init(scene: MetalGlassScene) {
        let opts = scene.renderOptions
        let i = scene.inputs
        let c = scene.scale * scene.backdropScale
        self.c = c
        cpx = 1 / scene.backdropScale
        downsampleCapture = cpx > 2 + 1e-9
        let eps = 1e-6
        yUp = opts.pyramidYUp
        var u = scene.unionFrame
        if yUp { u[1] = scene.canvas[1] - u[1] - u[3] }
        let m = scene.marginWidth + opts.pyramidExtraOutset
        let lo = [u[0] - m, u[1] - m], hi = [u[0] + u[2] + m, u[1] + u[3] + m]
        let win = [0, 1].map { Int(floor(scene.canvas[$0] * c + eps)) }
        windowTexels = win
        let u0 = [0, 1].map { max(0, Int(ceil((lo[$0] - 2) * c - eps))) }
        let u1 = [0, 1].map { min(win[$0], Int(floor((hi[$0] + 2) * c + eps))) }
        capOrigin = u0
        capSize = [0, 1].map { max(1, u1[$0] - u0[$0]) }
        let ops = (0..<4).map { i.num("BlurOpacity\($0)") }
        let shadowVibrancy = i.num("ShadowOpacity") * MetalGlassPacker.shadowVibrancyContribution(i) > 0
        noBaseMip = opts.pyramidNoBaseMip >= 0 ? opts.pyramidNoBaseMip == 1
            : (!shadowVibrancy && 1.6 * c * i.num("BlurRadius") * (ops.min() ?? 0) >= 2)
        switch opts.pyramidCaptureFormat {
        case "8": captureHalf = false
        case "16f": captureHalf = true
        default: captureHalf = downsampleCapture && !noBaseMip && i.num("MaxHeadroom") < 9999
        }
        let radiusL0 = 1.6 * c * MetalGlassPyramidPlan.maxBlurRadiusPoints(i)
        self.radiusL0 = radiusL0
        let nTop = radiusL0 > 2 ? max(1, Int(ceil(log2(radiusL0) - 1e-9))) : 1
        self.nTop = nTop
        mips = max(1, nTop + 1 - (noBaseMip ? 1 : 0))
        let grid = max(1, Int((min(pow(2, Double(nTop + 1)), 64) / pow(2, floor(log2(cpx) + 1e-9))).rounded()))
        self.grid = grid
        let apron = opts.pyramidApronK * radiusL0
        self.apron = apron
        let o = [0, 1].map { Int(floor((Double(u0[$0]) - apron) / Double(grid) + eps)) * grid }
        l0Origin = o
        let q = 64 * (noBaseMip ? 2 : 1)
        dst0 = [0, 1].map { k -> Int in
            let ext = Double(u1[k]) + apron - Double(o[k])
            return max(q, Int(ceil(ext / Double(q) - eps)) * q)
        }
        extent = [0, 1].map { Double(u1[$0]) + apron - Double(o[$0]) }
    }
}

public enum MetalGlassLens {
    static let numbers: [String: Double] = [
        "BleedAmount": 0, "BleedBlurRadius": 0, "BleedColorMatrixBlack": 0, "BleedColorMatrixSaturation": 1, "BleedColorMatrixWhite": 1,
        "BleedDarkenBlend": 1, "BleedDistance0": 1, "BleedDistance1": 0, "BleedHeight": 0, "BleedOpacity": 0, "BlurDistance0": -10,
        "BlurDistance1": 0, "BlurDistance2": 0, "BlurDistance3": 0, "BlurFillBlurRadius": 0, "BlurFillDarkenOpacity": 0,
        "BlurFillLightenOpacity": 0, "BlurFillNormalOpacity": 0, "BlurOpacity0": 0, "BlurOpacity1": 0, "BlurOpacity2": 0, "BlurOpacity3": 0,
        "BlurRadius": 0, "FaceColorMatrixBlack": 0, "FaceColorMatrixMaxLuma": 1, "FaceColorMatrixMaxLumaSDR": 1, "FaceColorMatrixSaturation": 1,
        "FaceColorMatrixWhite": 1, "FaceOpacity": 1, "InnerRefractionAmount": -6.6, "InnerRefractionHeight": 4.4, "KeyFillHighlightAmount": 0.5,
        "KeyFillHighlightAngle": Double.pi / 2, "KeyFillHighlightColorBias": -0.3, "KeyFillHighlightEffectOffset": -1, "KeyFillHighlightHeight": 1,
        "KeyFillHighlightSpread": Double.pi / 2, "KeyFillHighlightSpreadSDR": 2.0943951023931953, "MaxHeadroom": 9999, "OuterRefractionAmount": 0,
        "OuterRefractionHeight": 0, "RefractionDistance0": -1, "RefractionDistance1": 0, "RefractionOpacity": 0, "RingShadowBlurRadius": 3,
        "RingShadowMask": 0, "RingShadowOffset": 8, "RingShadowOpacity": 0.10000000149011612, "RingShadowStrokeWidth": 4, "SDRGradientDistance0": 0,
        "SDRGradientDistance1": 0, "SDRHoldingToneEnabled": 0, "SDRHoldingToneWhite": 1, "SDRShadowOpacity": 0, "ShadowAmount": 11,
        "ShadowBlurRadius": 0, "ShadowColorMatrixBlack": 0, "ShadowColorMatrixSaturation": 1, "ShadowColorMatrixWhite": 1, "ShadowDistanceOffset": 0,
        "ShadowHeight": 0, "ShadowOpacity": 0.0010000000474974513, "ShadowRadius": 8, "ShadowVibrancyContribution": 0,
    ]

    public static func scene(frame: [Double], canvas: [Double], scale: Double) -> MetalGlassScene {
        let h = frame[3], r = h / 2
        var inputs = MetalGlassInputs(numbers: numbers, colors: ["BleedColorMatrixFillColor": [0, 0, 0, 0], "FaceColorMatrixFillColor": [1, 1, 1, 0],
                                                                 "ShadowColorMatrixFillColor": [0, 0, 0, 1]], shadowOffset: [0, 7])
        inputs.numbers["InnerRefractionAmount"] = -0.15 * h
        inputs.numbers["InnerRefractionHeight"] = 0.10 * h
        inputs.numbers["ShadowAmount"] = 0.25 * h
        var rim = MetalGlassRim()
        rim.keySpread = 1.3962634015954636
        rim.fillSpread = 1.3962634015954636
        var s = MetalGlassScene(name: "lens", canvas: canvas, scale: scale, backdropScale: 1, marginWidth: 1, smoothness: 8,
                                elements: [MetalGlassElement(frame: frame, cornerRadius: r, continuous: true, gradientOvalization: 0)],
                                inputs: inputs, rim: rim)
        var f = MetalGlassForeground()
        f.refractionAmount = 0
        f.refractionHeight = 1e-3
        f.refractionOffset = 0
        f.aberrationAmount = -h / 19
        f.aberrationAngle = -0.2617993877991494
        f.aberrationHeight = 1e-3
        f.aberrationOffset = r / 0.9
        f.edgeStart = -0.4 * r
        f.edgeEnd = 0
        f.edgeOpacityStart = 1
        f.edgeOpacityEnd = 0
        s.foreground = f
        return s
    }
}
