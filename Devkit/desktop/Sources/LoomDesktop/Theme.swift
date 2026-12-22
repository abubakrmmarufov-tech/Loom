import Foundation
import LoomCore

struct Ink: Hashable {
    var r, g, b, a: Double

    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    init(rgb: UInt32, _ alpha: Double = 1) {
        self.init(Double(rgb >> 16 & 0xff) / 255, Double(rgb >> 8 & 0xff) / 255, Double(rgb & 0xff) / 255, alpha)
    }

    init(rgba: UInt32) { self.init(rgb: rgba >> 8, Double(rgba & 0xff) / 255) }

    static let clear = Ink(0, 0, 0, 0)

    var packed: UInt32 {
        func byte(_ v: Double) -> UInt32 { UInt32((max(0, min(1, v)) * 255).rounded()) }
        return byte(r) << 24 | byte(g) << 16 | byte(b) << 8 | byte(a)
    }

    func faded(_ k: Double) -> Ink { Ink(r, g, b, a * k) }
    func opaque(_ alpha: Double) -> Ink { Ink(r, g, b, alpha) }

    func mixed(_ o: Ink, _ t: Double) -> Ink { Ink(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t, a + (o.a - a) * t) }

    var hsb: (h: Double, s: Double, b: Double) {
        let high = max(r, g, b), low = min(r, g, b), delta = high - low
        guard delta > 0 else { return (0, 0, high) }
        let hue = high == r ? (g - b) / delta : high == g ? (b - r) / delta + 2 : (r - g) / delta + 4
        return ((hue / 6 + 1).truncatingRemainder(dividingBy: 1), delta / high, high)
    }

    init(h: Double, s: Double, v: Double, a: Double) {
        let turn = (h - h.rounded(.down)) * 6
        let f = turn - turn.rounded(.down)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch Int(turn) % 6 {
        case 0: self.init(v, t, p, a)
        case 1: self.init(q, v, p, a)
        case 2: self.init(p, v, t, a)
        case 3: self.init(p, q, v, a)
        case 4: self.init(t, p, v, a)
        default: self.init(v, p, q, a)
        }
    }

    func shaded(_ k: Double) -> Ink {
        let c = hsb
        return Ink(h: c.h, s: c.s, v: min(1, c.b * k), a: a)
    }

    func mixedHSB(_ o: Ink, _ t: Double) -> Ink {
        let x = hsb, y = o.hsb
        var hue = y.h - x.h
        if hue > 0.5 { hue -= 1 }
        if hue < -0.5 { hue += 1 }
        return Ink(h: x.h + hue * t + 1, s: x.s + (y.s - x.s) * t, v: x.b + (y.b - x.b) * t, a: a + (o.a - a) * t)
    }
}

struct Face: Hashable {
    var family: String
    var size: Double
    var weight: Double
    var tabular = false
}

struct Palette {
    private struct Entry: Decodable {
        struct Font: Decodable {
            let size: Double
            let weight: String

            init(from decoder: Decoder) throws {
                var values = try decoder.unkeyedContainer()
                size = try values.decode(Double.self)
                weight = try values.decode(String.self)
            }
        }

        let colors: [String: String]
        let fonts: [String: Font]
        let isDark: Bool
    }

    private struct Slot: Decodable {
        let entry: Entry?

        init(from decoder: Decoder) throws {
            entry = try? decoder.container(keyedBy: Key.self).contains(Key(stringValue: "colors")) == true ? Entry(from: decoder) : nil
        }

        struct Key: CodingKey {
            let stringValue: String
            let intValue: Int? = nil

            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue _: Int) { nil }
        }
    }

    private(set) var colors: [String: Ink]
    private(set) var fonts: [String: (size: Double, weight: String)]
    let isDark: Bool

    private static let base: [String: (UInt32, UInt32)] = [
        "text": (0x000000, 0xffffff), "secondary": (0x8e8e93, 0x8e8e93), "muted": (0x6e6e73, 0x98989d), "accent": (0x2481cc, 0x3e88f7), "accentText": (0xffffff, 0xffffff),
        "background": (0xefeff3, 0x1c1c1e), "groupedBackground": (0xefeff3, 0x1c1c1e), "surface": (0xf4f4f5, 0x2c2c2e), "card": (0xffffff, 0x242426), "separator": (0xe3e3e8, 0x3a3a3c),
        "red": (0xff3b30, 0xff453a), "green": (0x34c759, 0x30d158), "orange": (0xff9500, 0xff9f0a), "blue": (0x007aff, 0x0a84ff), "yellow": (0xffcc00, 0xffd60a),
        "purple": (0xaf52de, 0xbf5af2), "pink": (0xff2d55, 0xff375f), "gray": (0x8e8e93, 0x8e8e93), "teal": (0x30b0c7, 0x40c8e0), "indigo": (0x5856d6, 0x5e5ce6),
        "white": (0xffffff, 0xffffff), "black": (0x000000, 0x000000), "track": (0xe5e5ea, 0x3a3a3c), "highlight": (0xf0f0f3, 0x323236), "grayIcon": (0x9e9ea3, 0x7d7d82),
        "systemBlue": (0x007aff, 0x0a84ff), "systemTeal": (0x30b0c7, 0x40c8e0), "systemOrange": (0xff9500, 0xff9f0a), "systemYellow": (0xffcc00, 0xffd60a),
        "storyUnreadStart": (0x34c76f, 0x34c76f), "storyUnreadEnd": (0x3da1fd, 0x3da1fd), "storyRead": (0xd8d8e1, 0x55555a),
    ]

    private static let derived: [(String, String)] = [
        ("chatName", "text"), ("chatListHover", "highlight"), ("sidebar", "background"), ("sidebarSelected", "clear"), ("sidebarIcon", "text"), ("sidebarText", "text"),
        ("sidebarIconSelected", "accent"), ("sidebarTextSelected", "accent"), ("sidebarBadge", "accent"), ("sidebarBadgeMuted", "grayIcon"),
        ("searchField", "surface"), ("searchFieldFocused", "surface"), ("searchFieldBorder", "separator"), ("onlineDot", "accent"), ("accentIcon", "accent"), ("delivery", "accentIcon"), ("draftLabel", "red"),
        ("chatListService", "secondary"), ("chatListPreview", "secondary"), ("chatListDate", "secondary"), ("chatListArchiveName", "text"), ("sectionBar", "surface"), ("sectionBarText", "secondary"),
        ("accentFill", "accent"), ("panelBackground", "card"), ("boxTitle", "text"), ("rowText", "text"), ("controlOff", "grayIcon"), ("toggleOff", "track"),
        ("buttonHover", "highlight"), ("buttonRipple", "highlight"), ("dangerHover", "highlight"), ("divider", "background"), ("shadowLine", "separator"),
        ("tooltip", "background"), ("tooltipText", "text"), ("tooltipBorder", "separator"), ("toast", "background"), ("toastText", "text"),
        ("filledButton", "accent"), ("accentHighlight", "accent"), ("filledButtonHover", "accentHighlight"), ("filledButtonText", "accentText"),
    ]

    init(file: URL?, name: String) throws {
        let entries = try file.map { try JSONDecoder().decode([String: Slot].self, from: Data(contentsOf: $0)).compactMapValues(\.entry) } ?? [:]
        let entry = entries[name]
        if entry == nil, let file { throw Failure("no theme \(name) in \(file.path); available: \(entries.keys.sorted().joined(separator: ", "))") }
        let dark = entry?.isDark ?? (name == "Night" || name == "dark")
        isDark = dark
        colors = Self.base.mapValues { Ink(rgb: dark ? $0.1 : $0.0) }
        colors["clear"] = .clear
        colors["overlay"] = Ink(rgb: 0, dark ? 0.6 : 0.4)
        fonts = ["largeTitle": (26, "bold"), "title": (20, "semibold"), "title2": (17, "semibold"), "headline": (15, "semibold"), "body": (13, "regular"),
                 "callout": (12, "regular"), "subheadline": (12, "regular"), "caption": (11, "regular"), "footnote": (10, "regular")]
        for (key, text) in entry?.colors ?? [:] {
            guard text.hasPrefix("#"), let value = UInt32(text.dropFirst(), radix: 16) else { throw Failure("bad color \(text) for \(key)") }
            colors[key] = text.count > 7 ? Ink(rgba: value) : Ink(rgb: value)
        }
        for (key, font) in entry?.fonts ?? [:] { fonts[key] = (font.size, font.weight) }
        for (key, source) in Self.derived where colors[key] == nil { colors[key] = colors[source] }
    }

    mutating func apply(tokens layers: [Value?]) {
        let base = self
        for case let .record(tokens)? in layers {
            for (name, value) in tokens {
                if let ref = value.asString.flatMap({ ColorRef(string: $0) }), let ink = base.resolve(ref) { colors[name] = ink }
            }
        }
    }

    func ink(_ ref: ColorRef?, _ fallback: String) -> Ink { ref.flatMap(resolve) ?? colors[fallback] ?? Ink(0, 0, 0) }
    func ink(_ ref: ColorRef?) -> Ink? { ref.flatMap(resolve) }

    private func resolve(_ ref: ColorRef) -> Ink? {
        switch ref {
        case let .token(name):
            if let known = colors[name] { return known }
            if name.hasSuffix(".darker") { return colors[String(name.dropLast(7))]?.shaded(0.85) }
            if name.hasSuffix(".lighter") { return colors[String(name.dropLast(8))]?.shaded(1.15) }
            Log.missing("color", name)
            return nil
        case let .rgba(v): return Ink(rgba: v)
        case let .themed(light, dark): return resolve(isDark ? dark : light)
        case let .alpha(base, k): return resolve(base)?.faded(k)
        case let .fixed(base, k): return resolve(base)?.opaque(k)
        case let .shade(base, k): return resolve(base)?.shaded(k)
        case let .mix(a, b, t), let .mixColors(a, b, t):
            guard let x = resolve(a), let y = resolve(b) else { return nil }
            return x.mixed(y, t)
        case let .mixHSB(a, b, t):
            guard let x = resolve(a), let y = resolve(b) else { return nil }
            return x.mixedHSB(y, t)
        }
    }

    static let system = ".SystemUIFont"

    #if os(macOS) || os(Linux)
    private static let medium = 501.0
    #else
    private static let medium = 500.0
    #endif

    #if os(macOS)
    static let monospaced = "Menlo"
    static let serif = "Times New Roman"
    static let rounded = ".AppleSystemUIFontRounded"
    #elseif os(Windows)
    static let monospaced = "Consolas"
    static let serif = "Georgia"
    static let rounded = system
    #else
    static let monospaced = "DejaVu Sans Mono"
    static let serif = "DejaVu Serif"
    static let rounded = system
    #endif

    static func weight(_ name: String) -> Double {
        switch name {
        case "ultraLight": return 100
        case "thin": return 200
        case "light": return 300
        case "medium": return medium
        case "semibold": return 600
        case "bold": return 700
        case "heavy": return 800
        case "black": return 900
        default: return 400
        }
    }

    func face(_ spec: FontSpec) -> Face {
        let base = fonts[spec.style ?? "body"] ?? fonts["body"] ?? (13, "regular")
        var face = Face(family: Self.system, size: max(1, min(200, spec.size.map { Double($0) } ?? base.size)), weight: Self.weight(spec.weight ?? base.weight))
        face.tabular = spec.digits == true || spec.features?.contains("tnum") == true
        if spec.monospaced == true || spec.designName == "monospaced" {
            face.family = Self.monospaced
        } else if spec.designName == "serif" {
            face.family = Self.serif
        } else if spec.designName == "rounded" {
            face.family = Self.rounded
        }
        return face
    }
}

enum Log {
    static var verbose = false
    private static var seen = Set<String>()

    static func missing(_ kind: String, _ name: String) {
        if verbose { note("missing \(kind): \(name)") }
    }

    static func note(_ text: String) {
        guard verbose, seen.insert(text).inserted else { return }
        warn(text)
    }

    static func warn(_ text: String) { FileHandle.standardError.write(Data(("LoomDesktop: " + text + "\n").utf8)) }
}
