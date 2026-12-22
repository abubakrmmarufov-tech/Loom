import Foundation
import LoomCore

extension LoomDocs {
    public static let referencePages = ["state", "language", "layout", "lists", "overlays", "input", "accessibility", "controls", "views", "text", "theme", "surface", "animation", "stdlib"]
    public static let symbolPages = referencePages + ["specialised", "screens", "physics", "scene3d", "glyphs3d", "game", "audio", "shaders", "metrics", "effect-metrics", "hosting", "hosting-surfaces", "hosting-editor", "hosting-windows"]

    public static var languageReference: String {
        referencePages.compactMap { page($0) }.joined(separator: "\n\n")
    }

    public struct Section: Equatable {
        public var topic: String
        public var level: Int
        public var heading: String
        public var names: [String]
        public var lines: [String]

        public var text: String { (["\(String(repeating: "#", count: level)) \(heading)", ""] + lines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    public static func sections(_ topic: String, markdown: String? = nil) -> [Section] {
        guard let source = markdown ?? page(topic) else { return [] }
        var out: [Section] = []
        var fence = false
        for line in LoomDocText.markdownLines(source) {
            if line.hasPrefix("```") { fence.toggle() }
            if !fence, let level = headingLevel(line), level >= 2 {
                let heading = String(line.dropFirst(level + 1)).trimmingCharacters(in: .whitespaces)
                out.append(Section(topic: topic, level: level, heading: heading, names: headingNames(heading), lines: []))
                continue
            }
            if !out.isEmpty { out[out.count - 1].lines.append(line) }
        }
        return out
    }

    public static func headingNames(_ heading: String) -> [String] {
        heading.components(separatedBy: ", ").compactMap { part in
            let name = part.trimmingCharacters(in: CharacterSet(charactersIn: " `."))
            let ident = String(name.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." })
            let rest = name.dropFirst(ident.count)
            guard !ident.isEmpty, rest.isEmpty || rest.hasPrefix(" (") else { return nil }
            return ident
        }
    }

    public static let topicLimit = 12000

    public static func bounded(_ topic: String, _ text: String, part: Int = 1) -> String {
        LoomDocIndex.contents(text, title: topic, part: part, limit: topicLimit) { "`loom docs \(topic) \($0)`" }
    }

    public static func lookup(_ query: String, limit: Int = 4000) -> String? {
        lookup(query, limit: limit, generatedTopic: { text($0) })
    }

    package static func lookup(_ query: String, limit: Int = 4000, generatedTopic: (String) -> String?) -> String? {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return nil }
        if words.count == 1, let text = page(first) ?? hostPage(first) { return text }
        if first == "search", words.count > 1 {
            let text = words.dropFirst().joined(separator: " ")
            return rankedSearch(text) ?? noMatches(text)
        }
        if first == "grep", words.count > 1 {
            let text = words.dropFirst().joined(separator: " ")
            return grep(text, limit: limit, maxHits: 40, explainMiss: true)
        }
        let part = words.count == 2 ? Int(words[1]) : nil
        if words.count == 1 || part != nil {
            if let part {
                let text = generatedTopics.contains(first) ? generatedTopic(first) : page(first) ?? hostPage(first)
                if let text { return bounded(first, text, part: part) }
            }
            if first.contains("/") || first.contains("."), let text = read(first, part: part ?? 1) { return text }
        }
        if pages.contains(first), words.count > 1 { return section(first, words.dropFirst().joined(separator: " "), limit: limit) }
        if words.count > 1, let markdown = hostPage(first) { return section(first, words.dropFirst().joined(separator: " "), markdown: markdown, limit: limit) }
        return symbol(query.trimmingCharacters(in: .whitespaces), limit: limit)
    }

    public static func symbol(_ raw: String, limit: Int = 4000) -> String? {
        var name = raw
        if name.hasPrefix(".") { name.removeFirst() }
        if let paren = name.firstIndex(of: "(") { name = String(name[..<paren]) }
        guard !name.isEmpty else { return nil }
        let all = (pages.filter { symbolPages.contains($0) }).flatMap { sections($0) }.filter { $0.level == 3 }
        var found = all.filter { $0.names.contains(name) }
        if found.isEmpty { found = all.filter { $0.names.contains { $0.caseInsensitiveCompare(name) == .orderedSame } } }
        if found.isEmpty, let key = PropKey.aliases[name] { found = all.filter { $0.names.contains(String(describing: key)) } }
        if found.isEmpty, let row = unavailable(name) { return row }
        if found.isEmpty, !(LoomDocCatalog.stdlibEntries + LoomDocCatalog.keywordEntries + LoomDocCatalog.timerEntries).contains(where: { $0.name == name }) {
            let defined = definitions(name)
            if !defined.isEmpty { return clip(defined.joined(separator: "\n\n"), limit) }
        }
        if found.isEmpty {
            found = all.filter { section in
                let head = section.lines.joined(separator: " ").prefix(400)
                return head.contains("`\(name)`") || head.contains("`\(name)(") || head.contains("`.\(name)(")
            }
        }
        if found.isEmpty {
            let catalog = (LoomDocCatalog.stdlibEntries + LoomDocCatalog.keywordEntries + LoomDocCatalog.timerEntries).filter { $0.name == name }.map { entry in
                ["`\(entry.signature)`", entry.summary, entry.example.map { "Example: `\($0)`" }].compactMap { $0 }.joined(separator: "\n\n")
            }
            let entries = catalog + DocsStdlib.lines(name)
            return entries.isEmpty ? nil : clip(entries.joined(separator: "\n\n"), limit)
        }
        return clip(found.map { "\($0.topic) topic\n\n\($0.text)" }.joined(separator: "\n\n"), limit)
    }

    static let secondaryPages: Set<String> = ["recipes", "screen-recipes", "agents", "shaders", "specialised", "physics", "scene3d", "glyphs3d", "game", "audio"]

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    public static func definitions(_ term: String, maxHits: Int = 4) -> [String] {
        let lowered = term.lowercased()
        let isWord = !lowered.isEmpty && lowered.allSatisfy { $0.isLetter || $0.isNumber }
        let forms: Set<String> = isWord ? [lowered, lowered.hasSuffix("s") ? String(lowered.dropLast()) : lowered + "s"] : []
        let required = isWord && lowered.hasSuffix("s") ? String(lowered.dropLast()) : lowered
        let filterASCII = required.utf8.count > 1 && term.utf8.allSatisfy { $0 < 128 }
        let code = ["`\(term)(", "`\(term)`", "`\(term) ", "`.\(term)(", "`.\(term)`"]
        func hasCode(_ text: Substring) -> Bool { code.contains { text.contains($0) } }
        var hits: [(score: Int, order: Int, text: String)] = []
        for topic in pages {
            let penalty = secondaryPages.contains(topic) ? 40 : 0
            for section in sections(topic) {
                let place = "\(topic) topic, \(section.heading)"
                let bareHeading = section.heading.replacingOccurrences(of: "`", with: "").lowercased()
                if bareHeading == lowered || (!forms.isEmpty && words(section.heading).contains(where: forms.contains)) {
                    hits.append((100 - penalty, hits.count, "\(place)\n\n\(clip(section.text, 1500))"))
                    continue
                }
                var fence = false
                var tableHeader: String?
                var best: (score: Int, text: String)?
                for line in section.lines {
                    if line.hasPrefix("```") { fence.toggle() }
                    guard !fence else { continue }
                    if !line.hasPrefix("|") {
                        tableHeader = nil
                    } else if tableHeader == nil {
                        tableHeader = line
                        continue
                    }
                    if filterASCII, line.utf8.allSatisfy({ $0 < 128 }), !line.lowercased().contains(required) { continue }
                    var score = 0
                    var text = line
                    let lead = line.trimmingCharacters(in: .whitespaces).drop { $0 == "-" || $0 == " " }
                    if let header = tableHeader {
                        guard line.hasPrefix("| ") else { continue }
                        let first = (line.split(separator: "|", omittingEmptySubsequences: true).first ?? "").drop { $0 == " " }
                        if code.contains(where: { first.hasPrefix($0) }) { score = 85 } else if hasCode(first) { score = 72 } else if !forms.isEmpty, words(String(first)).contains(where: forms.contains) { score = 70 }
                        text = [header, "|---|---|", line].joined(separator: "\n")
                    } else if lead.hasPrefix("**"), let close = lead.dropFirst(2).range(of: "**") {
                        let bold = lead.dropFirst(2)[..<close.lowerBound]
                        if hasCode(bold) { score = 90 } else if !forms.isEmpty, words(String(bold)).contains(where: forms.contains) { score = 85 } else if hasCode(lead) { score = 78 }
                    } else if hasCode(lead.prefix(term.count + 2)) {
                        score = 75
                    } else if penalty == 0, hasCode(lead) {
                        score = 50
                    }
                    score -= penalty
                    if score >= 50, score > (best?.score ?? 0) { best = (score, text.trimmingCharacters(in: .whitespaces)) }
                }
                if let best { hits.append((best.score, hits.count, "\(place)\n\n\(best.text)")) }
            }
        }
        return hits.sorted { ($0.score, -$0.order) > ($1.score, -$1.order) }.prefix(maxHits).map(\.text)
    }

    public static func section(_ topic: String, _ query: String, markdown: String? = nil, limit: Int = 4000) -> String? {
        let all = sections(topic, markdown: markdown)
        let q = query.lowercased()
        var found = all.filter { $0.names.contains(query) || $0.heading.lowercased() == q }
        if found.isEmpty { found = all.filter { $0.heading.lowercased().contains(q) } }
        guard !found.isEmpty else { return nil }
        return clip(found.map { s -> String in
            let deeper = all.drop { $0 != s }.dropFirst().prefix { $0.level > s.level }
            return ([s.text] + deeper.map(\.text)).joined(separator: "\n\n")
        }.joined(separator: "\n\n"), limit)
    }

    public static let unavailableHeading = "What a document cannot see or do"
    public static let swiftUIFormHeading = "SwiftUI names with a Loom form"

    public static func unavailable(_ name: String) -> String? {
        swiftUIRow(name, heading: swiftUIFormHeading, title: "`\(name)` in Loom") ?? swiftUIRow(name, heading: unavailableHeading, title: "Loom has no `\(name)`")
    }

    static func swiftUIRow(_ name: String, heading: String, title: String) -> String? {
        guard let section = sections("start").first(where: { $0.heading == heading }) else { return nil }
        let rows = section.lines.filter { $0.hasPrefix("| ") }
        guard let header = rows.first else { return nil }
        let matched = rows.dropFirst().filter { row in
            let first = row.split(separator: "|", omittingEmptySubsequences: true).first.map(String.init) ?? ""
            return first.contains("`\(name)`") || first.contains("`\(name)(")
        }
        guard !matched.isEmpty else { return nil }
        return (["start topic, \(heading): \(title)", "", header, "|---|---|"] + matched).joined(separator: "\n")
    }

    static var searchTopics: [(topic: String, text: String)] {
        let host = hostTopics.compactMap { topic in hostPage(topic).map { (topic, $0) } }
        return pages.map { ($0, page($0) ?? "") } + [("libraries", text("libraries") ?? "")] + host
    }

    static func terms(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    public static func search(_ text: String, limit: Int = 4000, maxHits: Int = 40) -> String? {
        grep(text, limit: limit, maxHits: maxHits, explainMiss: false)
    }

    private static func grep(_ text: String, limit: Int, maxHits: Int, explainMiss: Bool) -> String? {
        let words = terms(text)
        guard let needle = words.first else { return nil }
        var hits: [String] = []
        var total = 0
        let topics = searchTopics
        for (topic, body) in topics {
            var heading = ""
            var fence = false
            for line in LoomDocText.markdownLines(body) {
                if line.hasPrefix("```") { fence.toggle() }
                if !fence, let level = headingLevel(line) { heading = String(line.dropFirst(level + 1)) }
                let lowered = line.lowercased()
                guard words.allSatisfy({ lowered.contains($0) }) else { continue }
                total += 1
                guard hits.count < maxHits else { continue }
                hits.append("\(topic) › \(heading): \(excerpt(line, needle))")
            }
        }
        if total == 0, words.count > 1 {
            for (topic, body) in topics {
                for section in sections(topic, markdown: body) {
                    let lowered = section.text.lowercased()
                    guard words.allSatisfy({ lowered.contains($0) }) else { continue }
                    total += 1
                    guard hits.count < maxHits else { continue }
                    hits.append("\(topic) › \(section.heading): every word is in this section, not on one line; read it with `loomc docs \(topic) \(section.heading)`")
                }
            }
        }
        guard total > 0 else { return explainMiss ? noMatches(words, in: topics) : nil }
        if total > hits.count { hits.append("… \(total - hits.count) more; add a word or read a topic") }
        return clip(hits.joined(separator: "\n"), limit)
    }

    public static func noMatches(_ text: String) -> String {
        noMatches(terms(text), in: searchTopics)
    }

    private static func noMatches(_ words: [String], in sources: @autoclosure () -> [(topic: String, text: String)]) -> String {
        var lines = ["No line or section of the docs mentions \(words.count == 1 ? "" : "all of ")\(words.joined(separator: ", "))."]
        if words.count > 1 {
            var counts = Array(repeating: 0, count: words.count)
            for (_, body) in sources() {
                for line in LoomDocText.markdownLines(body.lowercased()) {
                    for i in words.indices where line.contains(words[i]) { counts[i] += 1 }
                }
            }
            for (word, count) in zip(words, counts) {
                lines.append("- \(word): \(count == 0 ? "no lines" : "\(count) lines; `loomc docs search \(word)`")")
            }
        }
        lines.append("Try fewer or other words in English, a view or modifier name (`loomc docs ScrollView`), or a topic: \(topics.joined(separator: ", ")).")
        return lines.joined(separator: "\n")
    }

    static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...4).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    static func excerpt(_ line: String, _ needle: String, width: Int = 150) -> String {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count > width, let r = trimmed.lowercased().range(of: needle) else { return trimmed }
        let at = trimmed.lowercased().distance(from: trimmed.lowercased().startIndex, to: r.lowerBound)
        let start = max(0, min(at - width / 3, trimmed.count - width))
        let s = trimmed.index(trimmed.startIndex, offsetBy: start)
        let e = trimmed.index(s, offsetBy: min(width, trimmed.distance(from: s, to: trimmed.endIndex)))
        return (start > 0 ? "…" : "") + trimmed[s..<e] + (e < trimmed.endIndex ? "…" : "")
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        guard limit > 0 else { return "" }
        guard text.utf8.count > limit else { return text }
        let notice = "\n\n… cut at \(limit) bytes; read the whole topic with `loomc docs <topic>`"
        let suffix = notice.utf8.count < limit ? notice : ""
        var remaining = limit - suffix.utf8.count
        var cut = text.prefix { character in
            remaining -= character.utf8.count
            return remaining >= 0
        }
        if let newline = cut.lastIndex(where: \.isNewline) { cut = cut[..<newline] }
        return cut + suffix
    }
}

enum DocsStdlib {
    static func lines(_ name: String) -> [String] {
        guard let text = LoomDocs.page("stdlib") else { return [] }
        let pattern = "`\(name)("
        let alt = "`\(name)`"
        return text.components(separatedBy: "\n").filter { $0.contains(pattern) || $0.contains(alt) }.map { "stdlib topic: " + $0.trimmingCharacters(in: .whitespaces) }
    }
}
