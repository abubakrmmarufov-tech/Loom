import Foundation

enum WindowsFormat {
    static func wide(_ value: String, limit: Int) -> [UInt8]? {
        guard value.utf8.count <= limit * 2, !value.utf8.contains(0), value.utf16.count < limit / 2 else { return nil }
        var bytes: [UInt8] = []
        for unit in value.utf16 {
            bytes.append(UInt8(truncatingIfNeeded: unit))
            bytes.append(UInt8(unit >> 8))
        }
        return bytes + [0, 0]
    }

    static func string(_ bytes: [UInt8]) -> String? {
        guard bytes.count.isMultiple(of: 2) else { return nil }
        for i in stride(from: 0, to: bytes.count, by: 2) where bytes[i] == 0 && bytes[i + 1] == 0 {
            let units = stride(from: 0, to: i, by: 2).map {
                UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8
            }
            let string = String(decoding: units, as: UTF16.self)
            return string.utf16.elementsEqual(units) ? string : nil
        }
        return nil
    }

    static func text(_ string: String) -> [UInt8]? {
        guard string.utf8.count <= Format.text.limit * 2 else { return nil }
        let normalized = string.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n", options: .literal)
            .replacingOccurrences(of: "\n", with: "\r\n")
        return wide(normalized, limit: Format.text.limit)
    }
}

extension Clipboard {
    func copy(_ string: String) -> Bool {
        guard let text = WindowsFormat.text(string) else { return false }
        return replace([.text: text])
    }

    var text: String? {
        read(.text).flatMap(WindowsFormat.string)?.replacingOccurrences(of: "\r\n", with: "\n")
    }
}
