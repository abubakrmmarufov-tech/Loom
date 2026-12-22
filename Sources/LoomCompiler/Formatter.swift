import Foundation

public enum LoomFormatter {
    public static func format(_ source: String, indent: String = "    ") -> String {
        format(source, indent: indent, trackingLine: 1).text
    }

    package static func format(_ source: String, indent: String = "    ", trackingLine: Int) -> (text: String, line: Int) {
        var verbatim: [Range<Int>] = []
        var changes: [(offset: Int, delta: Int)] = []
        for token in LoomSyntax.lexed(source).tokens {
            switch token.kind {
            case .string:
                verbatim.append(token.loc.offset..<token.end)
            case .symbol("{"), .symbol("("), .symbol("["):
                changes.append((token.loc.offset, 1))
            case .symbol("}"), .symbol(")"), .symbol("]"):
                changes.append((token.loc.offset, -1))
            default:
                break
            }
        }
        var verbatimIndex = 0
        var changeIndex = 0
        var depth = 0

        var out: [(text: String, ending: String)] = []
        var location = 0
        let lines = source.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blank = 0
        var outputLine = trackingLine
        for (index, line) in lines.enumerated() {
            if index + 1 == trackingLine { outputLine = out.count + 1 }
            let hasEnding = index < lines.count - 1
            let hasCRLF = hasEnding && line.hasSuffix("\r")
            let ending = hasEnding ? (hasCRLF ? "\r\n" : "\n") : ""
            let raw = hasCRLF ? String(line.dropLast()) : line
            let length = raw.utf16.count
            let nextLocation = location + length + ending.utf16.count
            while verbatimIndex < verbatim.count, verbatim[verbatimIndex].upperBound <= location {
                verbatimIndex += 1
            }
            if verbatimIndex < verbatim.count, location > verbatim[verbatimIndex].lowerBound {
                blank = 0
                out.append((raw, ending))
                location = nextLocation
                continue
            }
            let lineEnd = location + length
            while verbatimIndex < verbatim.count, verbatim[verbatimIndex].upperBound <= lineEnd {
                verbatimIndex += 1
            }
            let opensMultilineString = verbatimIndex < verbatim.count && verbatim[verbatimIndex].lowerBound < lineEnd
            let trimmed = opensMultilineString ? String(raw.drop(while: \.isWhitespace)) : raw.trimmingCharacters(in: .whitespaces)
            let leading = length - raw.drop { $0 == " " || $0 == "\t" }.utf16.count
            let firstChar = location + leading
            while changeIndex < changes.count, changes[changeIndex].offset < firstChar {
                depth = max(0, depth + changes[changeIndex].delta)
                changeIndex += 1
            }
            var level = depth
            if let c = trimmed.first, c == "}" || c == ")" || c == "]" { level = max(0, level - 1) }
            if trimmed.hasPrefix("."), !trimmed.hasPrefix("...") { level += 1 }
            if trimmed.isEmpty {
                blank += 1
                if blank <= 1 { out.append(("", ending)) }
            } else {
                blank = 0
                out.append((String(repeating: indent, count: level) + trimmed, ending))
            }
            location = nextLocation
        }
        while out.last?.text == "" && out.count > 1 { out.removeLast() }
        guard let last = out.last else { return ("", 1) }
        let finalEnding = source.utf8.last == 10 ? last.ending : ""
        let text = out.dropLast().map { $0.text + $0.ending }.joined() + last.text + finalEnding
        return (text, outputLine)
    }
}
