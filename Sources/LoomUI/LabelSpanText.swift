import Foundation
import LoomCore

extension LoomCoreTextBackend.Label.Span: LoomTextSpan {}

extension LoomCoreTextBackend.Label {
    public struct SpanText {
        private var buffer: LoomSpanBuffer<Span>

        public var spans: [Span] { buffer.spans }
        public var length: Int { buffer.length }
        public var string: String { buffer.string }
        public var label: LoomCoreTextBackend.Label { LoomCoreTextBackend.Label(spans: spans, color: nil) }

        public init(_ spans: [Span] = []) {
            buffer = LoomSpanBuffer(spans)
        }

        public init(_ text: String, font: LoomFont?, color: LoomColor?) {
            self.init([Span(text, font: font, color: color)])
        }

        @discardableResult
        public mutating func append(_ text: String, font: LoomFont?, color: LoomColor?) -> NSRange {
            let range = NSRange(location: length, length: text.utf16.count)
            append(SpanText(text, font: font, color: color))
            return range
        }

        public mutating func append(_ other: SpanText) {
            buffer.append(other.buffer)
        }

        public mutating func update(_ range: NSRange, _ change: (inout Span) -> Void) {
            buffer.update(range, change)
        }

        public mutating func updateAll(_ change: (inout Span) -> Void) {
            buffer.updateAll(change)
        }

        public func range(of text: String) -> NSRange {
            (string as NSString).range(of: text)
        }
    }
}
