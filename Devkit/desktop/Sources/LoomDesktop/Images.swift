import CLoomHost
import Foundation
import LoomCompiler
import LoomCore

final class Images {
    enum Art {
        case vector(LoomVector, Icon)
        case bitmap(UInt32, scale: Double)
    }

    struct Plate {
        let shape: String
        let color: ColorRef
        let inset: Double
        let side: Double

        init?(_ text: String) {
            let parts = text.split(separator: ":").map(String.init)
            guard parts.count == 4, let color = ColorRef(string: parts[1]), let inset = Double(parts[2]), let side = Double(parts[3]), side > 0 else { return nil }
            (shape, self.color, self.inset, self.side) = (parts[0], color, inset, side)
        }
    }

    struct Icon: Decodable {
        var file: String
        var tint: String?
        var plate: String?
        var flip: Bool?
        var mirror: Bool?
        var zoom: Double?

        var base: Plate? { plate.flatMap(Plate.init) }
    }

    private let folder: URL?
    private let icons: [String: Icon]
    private let mediaFolder: URL?
    private let media: [String: String]
    private var arts: [String: Art?] = [:]
    private var handles: [String: UInt32] = [:]
    private var paths: [String: LoomVector?] = [:]
    let bitmapScale = 2.0
    var probe: (UInt32) -> (state: UInt32, size: CGSize) = { (loom_image_state($0), CGSize(width: Double(loom_image_width($0)), height: Double(loom_image_height($0)))) }

    init(icons folder: URL?, media: URL?) throws {
        self.folder = folder
        let index = folder?.appendingPathComponent("icons.json")
        if let index, FileManager.default.fileExists(atPath: index.path) {
            icons = try JSONDecoder().decode([String: Icon].self, from: Data(contentsOf: index))
        } else {
            icons = [:]
        }
        mediaFolder = media?.deletingLastPathComponent()
        self.media = try media.map { try JSONDecoder().decode([String: String].self, from: Data(contentsOf: $0)) } ?? [:]
    }

    private func open(_ url: URL) -> UInt32 {
        if let known = handles[url.path] { return known }
        let id = loom_image_open(url.path)
        handles[url.path] = id
        return id
    }

    func art(_ name: String) -> Art? {
        if let known = arts[name] { return known }
        let made = load(name)
        if made == nil { Log.missing("image", name) }
        arts[name] = .some(made)
        return made
    }

    private func load(_ name: String) -> Art? {
        if let file = lookup(name) { return .bitmap(open(file), scale: 1) }
        guard let folder else { return nil }
        let entry = icons[name] ?? Self.named(name)
        let file = folder.appendingPathComponent(entry.file).standardizedFileURL
        guard file.path.hasPrefix(folder.standardizedFileURL.path + "/"), FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard file.pathExtension.lowercased() == "svg" else { return .bitmap(open(file), scale: bitmapScale) }
        do {
            return .vector(try LoomSVG.compile(String(contentsOf: file, encoding: .utf8)).vector, entry)
        } catch {
            Log.warn("\(file.lastPathComponent): \(error)")
            return nil
        }
    }

    private static func named(_ name: String) -> Icon {
        let parts = name.split(separator: ":").map(String.init)
        if parts.count > 1, parts[0] == "theme" {
            return Icon(file: parts[1] + ".svg", tint: parts.count > 2 ? parts[2] + (parts.count > 3 ? "@" + parts[3] : "") : nil)
        }
        if parts.count > 3, parts[0] == "symbol" { return Icon(file: "symbol." + parts[1] + ".svg", tint: parts[3] == "gray" ? "secondary" : parts[3]) }
        return Icon(file: (name.hasPrefix("icon.") ? String(name.dropFirst(5)) : name) + ".svg")
    }

    private func lookup(_ name: String) -> URL? {
        guard let mediaFolder, !name.isEmpty else { return nil }
        let file = media[name] ?? media.filter { $0.key.hasSuffix("*") && name.hasPrefix($0.key.dropLast()) }.max { $0.key.count < $1.key.count }?.value
        return file.map { mediaFolder.appendingPathComponent($0) }
    }

    func picture(_ name: String) -> UInt32? { lookup(name).map(open) }

    func size(_ name: String) -> CGSize? {
        switch art(name) {
        case let .vector(vector, icon)?:
            if let base = icon.base { return CGSize(width: base.side, height: base.side) }
            let zoom = CGFloat(icon.zoom ?? 1)
            return CGSize(width: vector.size.width * zoom, height: vector.size.height * zoom)
        case let .bitmap(id, scale)?:
            let bitmap = probe(id)
            guard bitmap.state == 1 else { return nil }
            return CGSize(width: bitmap.size.width / scale, height: bitmap.size.height / scale)
        case nil: return nil
        }
    }

    func loading(_ name: String) -> Bool {
        guard case let .bitmap(id, _)? = art(name) else { return false }
        return probe(id).state == 0
    }

    func path(_ data: String) -> LoomVector? {
        if let known = paths[data] { return known }
        let clean = data.filter { $0 != "\"" && $0 != "<" && $0 != "&" }
        let made = try? LoomSVG.compile("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"100\" height=\"100\" viewBox=\"0 0 100 100\"><path d=\"\(clean)\"/></svg>").vector
        if paths.count > 512 { paths.removeAll() }
        paths[data] = .some(made)
        return made
    }
}
