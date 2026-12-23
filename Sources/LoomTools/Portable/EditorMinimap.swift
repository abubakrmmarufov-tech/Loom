import Foundation

enum EditorMinimap {
    static let defaultWidth: CGFloat = 68
    private static let maximumLines = 2400
    private static let maximumCopiedLineUnits = 4096
    private static let rowStep = 3
    private static let rasterScale = 2

    enum Role: Equatable {
        case normal, keyword, view, string, comment
    }

    struct Raster {
        private let text: String
        private let width: Int
        let lineCount: Int
        let logicalHeight: Int
        let pixelWidth: Int
        let pixelHeight: Int
        let scaleX = CGFloat(EditorMinimap.rasterScale)
        var scaleY: CGFloat { CGFloat(pixelHeight) / CGFloat(logicalHeight) }

        init(text: String, boundsWidth: CGFloat) {
            self.text = text
            let width = max(48, Int(boundsWidth > 0 ? boundsWidth : EditorMinimap.defaultWidth))
            self.width = width
            var count = 1
            for unit in text.utf16 where unit == 10 {
                count += 1
                if count == EditorMinimap.maximumLines { break }
            }
            lineCount = count
            let height = EditorMinimap.contentHeight(lines: count)
            logicalHeight = height
            pixelWidth = width * EditorMinimap.rasterScale
            pixelHeight = min(height * EditorMinimap.rasterScale, 4800)
        }

        func forEachRow(_ body: (CGRect, Role) -> Void) {
            let utf16 = text.utf16
            let maxCols = CGFloat(width - 14)
            var start = utf16.startIndex
            for row in 0..<lineCount {
                let separator = utf16[start...].firstIndex(of: 10)
                let end = separator ?? utf16.endIndex
                let units = utf16[start..<end]
                start = separator.map { utf16.index(after: $0) } ?? end
                let hasCRLF = separator != nil && units.last == 13
                let lineEnd = hasCRLF ? units.index(before: end) : end
                let line = units.count <= EditorMinimap.maximumCopiedLineUnits
                    ? String(decoding: units[..<lineEnd], as: UTF16.self)[...]
                    : text[units.startIndex..<lineEnd]
                let trimmed = line.drop { $0 == " " || $0 == "\t" }
                guard !trimmed.isEmpty else { continue }
                let indent = min(maxCols - 4, CGFloat(line[..<trimmed.startIndex].utf8.count) * 0.65)
                let span = min(maxCols - indent, max(3, CGFloat(trimmed.count) * 0.65))
                let rect = CGRect(x: 7 + indent, y: EditorMinimap.rowY(row), width: span, height: 1.5)
                body(rect, role(for: trimmed))
            }
        }

        private func role(for text: Substring) -> Role {
            if text.hasPrefix("//") { return .comment }
            if text.first?.isUppercase == true { return .view }
            if text.hasPrefix("state ") || text.hasPrefix("component ") || text.hasPrefix("func ") || text.hasPrefix("import ") || text.hasPrefix("on ") || text.hasPrefix("if ") || text.hasPrefix("for ") {
                return .keyword
            }
            if text.contains("\"") { return .string }
            return .normal
        }
    }

    struct Layout {
        private let bounds: CGSize
        let scaleY: CGFloat
        let contentHeight: CGFloat

        init(renderedLines: Int, bounds: CGSize) {
            self.bounds = bounds
            let total = CGFloat(EditorMinimap.contentHeight(lines: renderedLines))
            let available = max(1, bounds.height)
            contentHeight = min(total, available)
            scaleY = total <= available ? 1 : available / total
        }

        func diagnosticRect(line: Int) -> CGRect? {
            guard line > 0 else { return nil }
            let y = min(bounds.height - 3, EditorMinimap.rowY(line - 1) * scaleY)
            return CGRect(x: 2, y: y, width: bounds.width - 4, height: 2)
        }

        func sliderRect(documentHeight: CGFloat, visible: CGRect) -> CGRect {
            let docHeight = max(1, documentHeight)
            let topFraction = min(1, max(0, visible.minY / docHeight))
            let heightFraction = min(1, max(0.04, visible.height / docHeight))
            let y = topFraction * contentHeight
            let height = max(18, min(contentHeight - y, heightFraction * contentHeight))
            return CGRect(x: 2, y: y, width: bounds.width - 4, height: height)
        }

        func scrollOffset(pointY: CGFloat, documentHeight: CGFloat, visibleHeight: CGFloat) -> CGFloat {
            let fraction = min(1, max(0, pointY / max(1, contentHeight)))
            let maxOffset = max(0, documentHeight - visibleHeight)
            return max(0, min(maxOffset, fraction * documentHeight - visibleHeight * 0.5))
        }
    }

    private static func contentHeight(lines: Int) -> Int {
        max(1, lines * rowStep + 12)
    }

    private static func rowY(_ index: Int) -> CGFloat {
        CGFloat(6 + index * rowStep)
    }
}
