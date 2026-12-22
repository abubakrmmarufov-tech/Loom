import Foundation

public struct LoomMarkdown {
    public var string: String
    public var bold: [NSRange]
    public var links: [(range: NSRange, target: String)]

    public static let linksOnly = "links"

    public static func needsParsing(_ text: String, bold: Bool = true) -> Bool {
        mayHoldMarkers(text, rich: false, bold: bold) && (text.utf8.contains(UInt8(ascii: "[")) || (bold && text.contains("**")))
    }

    static func mayHoldMarkers(_ text: String, rich: Bool, bold: Bool = true) -> Bool {
        var second: UInt8 = 0, first: UInt8 = 0
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "["): return true
            case UInt8(ascii: "*"): if rich || bold { return true }
            case UInt8(ascii: "`"), UInt8(ascii: "~"), UInt8(ascii: "|"), UInt8(ascii: "\\"): if rich { return true }
            case 0xAF: if rich, second == 0xE1, first == 0xBF { return true }
            default: break
            }
            second = first
            first = byte
        }
        return false
    }

    private static func parseBold(_ text: String, links: [(range: NSRange, target: String)] = []) -> LoomMarkdown {
        let source = text as NSString
        var output = ""
        var bold: [NSRange] = []
        var cursor = 0
        var offset = 0
        var inside = false
        var markers: [NSRange] = []
        while cursor < source.length {
            let marker = source.range(of: "**", range: NSRange(location: cursor, length: source.length - cursor))
            guard marker.location != NSNotFound else { break }
            let length = marker.location - cursor
            if length > 0 {
                output.append(source.substring(with: NSRange(location: cursor, length: length)))
                if inside {
                    if let last = bold.last, last.upperBound == offset {
                        bold[bold.count - 1].length += length
                    } else {
                        bold.append(NSRange(location: offset, length: length))
                    }
                }
                offset += length
            }
            if !links.isEmpty { markers.append(marker) }
            cursor = marker.upperBound
            inside.toggle()
        }
        if cursor < source.length { output.append(source.substring(from: cursor)) }
        var index = 0
        var removed = 0
        func position(_ boundary: Int) -> Int {
            while index < markers.count, markers[index].upperBound <= boundary {
                removed += markers[index].length
                index += 1
            }
            let partial = index < markers.count ? max(0, boundary - markers[index].location) : 0
            return boundary - removed - partial
        }
        var adjusted: [(range: NSRange, target: String)] = []
        for link in links {
            let start = position(link.range.location)
            let end = position(link.range.upperBound)
            appendLink(link.target, range: NSRange(location: start, length: end - start), to: &adjusted)
        }
        return LoomMarkdown(string: output, bold: bold, links: adjusted)
    }

    public static func parse(_ text: String, bold detectBold: Bool = true) -> LoomMarkdown {
        guard needsParsing(text, bold: detectBold) else { return LoomMarkdown(string: text, bold: [], links: []) }
        if !text.utf8.contains(UInt8(ascii: "[")) { return parseBold(text) }
        var out = ""
        var links: [(range: NSRange, target: String)] = []
        var offset = 0
        forEachLinkRun(text) { label, target in
            let length = label.utf16.count
            if let target { appendLink(target, range: NSRange(location: offset, length: length), to: &links) }
            out.append(label)
            offset += length
        }
        return detectBold ? parseBold(out, links: links) : LoomMarkdown(string: out, bold: [], links: links)
    }

    public static func forEachLinkRun(_ text: String, keepUnmatchedBrackets: Bool = true, _ append: (String, String?) -> Void) {
        let marker = keepUnmatchedBrackets ? "](" : "["
        if (text as NSString).range(of: marker, options: .literal).location == NSNotFound {
            if !text.isEmpty { append(text, nil) }
            return
        }
        let bytes = Array(text.utf8)
        func piece(_ range: Range<Int>) -> String {
            String(decoding: bytes[range], as: UTF8.self)
        }
        func plain(_ range: Range<Int>) {
            var start = range.lowerBound
            if !keepUnmatchedBrackets {
                for i in range where bytes[i] == UInt8(ascii: "[") {
                    if start < i { append(piece(start..<i), nil) }
                    start = i + 1
                }
            }
            if start < range.upperBound {
                append(start == 0 && range.upperBound == bytes.count ? text : piece(start..<range.upperBound), nil)
            }
        }
        var start = 0
        for link in links(in: bytes) {
            plain(start..<link.open)
            append(unescape(piece(link.open + 1 ..< link.close)), unescape(piece(link.close + 2 ..< link.end)))
            start = link.end + 1
        }
        plain(start..<bytes.count)
    }

    static func links<Unit: BinaryInteger>(in units: [Unit]) -> [(open: Int, close: Int, end: Int)] {
        func isEscaped(_ i: Int) -> Bool {
            escapedTerminator(in: units, at: i)
        }
        var links: [(open: Int, close: Int, end: Int)] = []
        var start = 0
        var opens: [Int] = []
        var targets = LinkTargets()
        for i in units.indices where i >= start {
            if units[i] == 91, !isEscaped(i) {
                opens.append(i)
                continue
            }
            guard units[i] == 93, !isEscaped(i), let open = opens.popLast() else { continue }
            guard i + 1 < units.count, units[i + 1] == 40 else { continue }
            guard let first = (i + 2..<units.count).first(where: { units[$0] == 41 && !isEscaped($0) }) else { break }
            let end = targets.end(in: units, open: i + 1, firstClose: first)
            links.append((open, i, end))
            opens.removeAll(keepingCapacity: true)
            start = end + 1
        }
        return links
    }

    package static func appendLink(_ target: String, range: NSRange, to links: inout [(range: NSRange, target: String)]) {
        guard range.length > 0 else { return }
        if let last = links.last, last.range.upperBound == range.location, LoomText.identical(last.target, target) {
            links[links.count - 1].range.length += range.length
        } else {
            links.append((range, target))
        }
    }

    static func unescape(_ x: String) -> String {
        var result = ""
        var escape = false
        for character in x {
            if escape {
                if !(character.isASCII && (character.isPunctuation || character.isSymbol)) { result.append("\\") }
                result.append(character)
                escape = false
            }
            else if character == "\\" { escape = true }
            else { result.append(character) }
        }
        if escape { result.append("\\") }
        return result
    }
}

private func escapedTerminator<Unit: BinaryInteger>(in units: [Unit], at index: Int) -> Bool {
    var slashes = 0
    var cursor = index
    while cursor > 0, units[cursor - 1] == 92 {
        slashes += 1
        cursor -= 1
    }
    return slashes % 2 == 1
}

struct LinkTargets {
    private var pairs: [Int: Int]?

    mutating func end<Unit: BinaryInteger>(in units: [Unit], open: Int, firstClose: Int) -> Int {
        guard units[(open + 1)..<firstClose].contains(40) else { return firstClose }
        if pairs == nil { pairs = Self.pairs(in: units) }
        return pairs?[open] ?? firstClose
    }

    private static func pairs<Unit: BinaryInteger>(in units: [Unit]) -> [Int: Int] {
        var pairs: [Int: Int] = [:]
        var opens: [Int] = []
        for i in units.indices {
            switch units[i] {
            case 9, 10, 13, 32: opens.removeAll(keepingCapacity: true)
            case 40 where !escapedTerminator(in: units, at: i): opens.append(i)
            case 41 where !escapedTerminator(in: units, at: i):
                if let open = opens.popLast() { pairs[open] = i }
            default: break
            }
        }
        return pairs
    }
}

public final class LoomMarkdownTemplate {
    private let prefix = "LMMDVALUE" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private var values: [(String, String)] = []
    private var remainingUnits = 400_000

    public init() {}

    public func insert(_ value: String) -> String {
        guard values.count < 256, remainingUnits > 0 else { return "" }
        let text = String(decoding: value.utf16.prefix(remainingUnits), as: UTF16.self)
        remainingUnits -= text.utf16.count
        let marker = prefix + "N\(values.count)END"
        values.append((marker, text))
        return marker
    }

    public func plainRuns(_ template: String, emphasizeLinks: Bool = false) -> Value {
        let parsed = LoomMarkdown.parse(template)
        let source = parsed.string as NSString
        var emphasis = parsed.bold
        if emphasizeLinks {
            emphasis.append(contentsOf: parsed.links.map(\.range))
            emphasis.sort { $0.location < $1.location }
        }
        var runs: [Value] = []
        var remaining = 400_000
        func append(_ range: NSRange, bold: Bool) {
            guard range.length > 0, remaining > 0 else { return }
            let text = NSMutableString(string: source.substring(with: range))
            substitute(in: text, limit: remaining) { text.replaceCharacters(in: $0, with: $1) }
            let bounded = String(decoding: (text as String).utf16.prefix(remaining), as: UTF16.self)
            remaining -= bounded.utf16.count
            runs.append(.record(["text": .string(bounded), "bold": .bool(bold)]))
        }
        var cursor = 0
        for range in emphasis {
            if cursor < range.location {
                append(NSRange(location: cursor, length: range.location - cursor), bold: false)
                cursor = range.location
            }
            if cursor < range.upperBound {
                append(NSRange(location: cursor, length: range.upperBound - cursor), bold: true)
                cursor = range.upperBound
            }
        }
        append(NSRange(location: cursor, length: source.length - cursor), bold: false)
        return .list(runs)
    }

    public func substituted(_ text: String) -> String {
        let result = NSMutableString(string: text)
        substitute(in: result, limit: 400_000) { result.replaceCharacters(in: $0, with: $1) }
        return result as String
    }

    private func substitute(in text: NSString, limit: Int, replace: (NSRange, String) -> Void) {
        for (marker, value) in values {
            var end = text.length
            while end > 0 {
                let range = text.range(of: marker, options: .backwards, range: NSRange(location: 0, length: end))
                guard range.location != NSNotFound else { break }
                let available = max(0, limit - text.length + range.length)
                replace(range, String(decoding: value.utf16.prefix(available), as: UTF16.self))
                end = range.location
            }
        }
    }
}
