import Foundation
import LoomGame
import LoomWireBytes
import LoomSIMD

public enum LoomTiled {
    public static let maxBytes = 8 << 20
    static let maxString = 256
    static let maxProperties = 64
    static let maxGroupDepth = 8
    static let maxTileEntries = 1 << 16
    static let maxShapePoints = 256
    static let maxShapeVertices = 8
    static let maxTileShapes = 8
    static let maxPixelSize = 4096
    static let maxImageSize = 1 << 16
    static let maxCoordinate = 1e7

    public static func parse(_ data: Data) throws -> LoomTilemap {
        try parse(data, resources: nil)
    }

    public static func parse(_ data: Data, mapPath: String, externalTilesets: [String: Data]) throws -> LoomTilemap {
        try parse(data, resources: TiledResources(mapPath: mapPath, tilesets: externalTilesets))
    }

    public static func parse(_ text: String, mapPath: String, externalTilesets: [String: Data]) throws -> LoomTilemap {
        try parse(mapData(text), mapPath: mapPath, externalTilesets: externalTilesets)
    }

    private static func parse(_ data: Data, resources: TiledResources?) throws -> LoomTilemap {
        guard data.count <= maxBytes else { throw LoomTilemapError("map is \(data.count) bytes, limit \(maxBytes)") }
        let map = try jsonObject(data, name: "map")
        var parser = LoomTiledParser(resources: resources, remainingBytes: maxBytes - data.count)
        return try parser.parseMap(map)
    }

    static func jsonObject(_ data: Data, name: String) throws -> [String: Any] {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw LoomTilemapError("\(name) is not valid JSON")
        }
        guard let object = root as? [String: Any] else { throw LoomTilemapError("\(name) root must be an object") }
        return object
    }

    public static func parse(_ text: String) throws -> LoomTilemap {
        try parse(mapData(text))
    }

    private static func mapData(_ text: String) throws -> Data {
        guard text.utf8.count <= maxBytes else { throw LoomTilemapError("map is \(text.utf8.count) bytes, limit \(maxBytes)") }
        return Data(text.utf8)
    }
}

struct LoomTiledParser {
    typealias Object = [String: Any]

    let resources: TiledResources?
    var remainingBytes: Int
    var width = 0
    var height = 0
    var tileWidth = 0
    var tileHeight = 0
    var layers: [LoomTileLayer] = []
    var explicitCollides: [Bool] = []
    var objects: [LoomMapObject] = []
    var totalCells = 0

    mutating func parseMap(_ map: Object) throws -> LoomTilemap {
        let orientation = try Self.string(map, "orientation") ?? "orthogonal"
        guard orientation == "orthogonal" else { throw LoomTilemapError("orientation \(orientation) is not supported; only orthogonal maps are") }
        if try Self.bool(map, "infinite") == true { throw LoomTilemapError("infinite maps are not supported; disable Infinite in the map properties") }
        width = try Self.requiredInt(map, "width", 1...LoomTilemap.maxSide)
        height = try Self.requiredInt(map, "height", 1...LoomTilemap.maxSide)
        guard width * height <= LoomTilemap.maxCells else { throw LoomTilemapError("map has \(width * height) cells, limit \(LoomTilemap.maxCells)") }
        tileWidth = try Self.requiredInt(map, "tilewidth", 1...LoomTiled.maxPixelSize)
        tileHeight = try Self.requiredInt(map, "tileheight", 1...LoomTiled.maxPixelSize)

        let tilesetEntries = try Self.array(map, "tilesets") ?? []
        guard tilesetEntries.count <= LoomTilemap.maxTilesets else { throw LoomTilemapError("map has \(tilesetEntries.count) tilesets, limit \(LoomTilemap.maxTilesets)") }
        var tilesets: [LoomTileset] = []
        for entry in tilesetEntries {
            guard let object = entry as? Object else { throw LoomTilemapError("tileset must be an object") }
            let tileset = try parseTileset(object)
            guard !tilesets.contains(where: { $0.firstGid == tileset.firstGid }) else { throw LoomTilemapError("two tilesets share firstgid \(tileset.firstGid)") }
            tilesets.append(tileset)
        }

        let layerEntries = try Self.array(map, "layers") ?? []
        try parseLayers(layerEntries, depth: 1, prefix: "", offset: .zero, visible: true, opacity: 1, parallax: SIMD2(1, 1), inheritedCollides: nil)
        if !layers.contains(where: \.collides) {
            for index in layers.indices where !explicitCollides[index] { layers[index].collides = true }
        }
        return LoomTilemap(width: width, height: height, tileWidth: tileWidth, tileHeight: tileHeight, tilesets: tilesets, layers: layers, objects: objects)
    }

    mutating func parseLayers(_ entries: [Any], depth: Int, prefix: String, offset: SIMD2<Float>, visible: Bool, opacity: Float, parallax: SIMD2<Float>, inheritedCollides: Bool?) throws {
        guard depth <= LoomTiled.maxGroupDepth else { throw LoomTilemapError("layer groups nest deeper than \(LoomTiled.maxGroupDepth)") }
        for entry in entries {
            guard let layer = entry as? Object else { throw LoomTilemapError("layer must be an object") }
            guard let type = try Self.string(layer, "type") else { throw LoomTilemapError("layer has no type") }
            let name = try Self.string(layer, "name") ?? ""
            let fullName = prefix.isEmpty ? name : prefix + "/" + name
            let offsetX = try Self.float(layer, "offsetx") ?? 0
            let offsetY = try Self.float(layer, "offsety") ?? 0
            let ownVisible = try Self.bool(layer, "visible") ?? true
            let ownOpacity = try Self.float(layer, "opacity") ?? 1
            let parallaxX = try Self.float(layer, "parallaxx") ?? 1
            let parallaxY = try Self.float(layer, "parallaxy") ?? 1
            let layerOffset = offset + SIMD2(offsetX, offsetY)
            let layerVisible = visible && ownVisible
            let layerOpacity = opacity * max(0, min(1, ownOpacity))
            let layerParallax = parallax * SIMD2(parallaxX, parallaxY)
            guard abs(layerParallax.x) <= Float(LoomTiled.maxCoordinate),
                  abs(layerParallax.y) <= Float(LoomTiled.maxCoordinate) else {
                throw LoomTilemapError("Combined parallax exceeds the coordinate range for layer \(fullName)")
            }
            let properties = try Self.properties(layer)
            let collides = try Self.boolValue(properties["collides"], "collides") ?? inheritedCollides
            switch type {
            case "tilelayer":
                if layer["chunks"] != nil { throw LoomTilemapError("infinite maps are not supported; disable Infinite in the map properties") }
                guard layers.count < LoomTilemap.maxLayers else { throw LoomTilemapError("map has more than \(LoomTilemap.maxLayers) tile layers") }
                let layerWidth = try Self.int(layer, "width", 1...LoomTilemap.maxSide) ?? width
                let layerHeight = try Self.int(layer, "height", 1...LoomTilemap.maxSide) ?? height
                let cells = layerWidth * layerHeight
                guard totalCells + cells <= LoomTilemap.maxCells else { throw LoomTilemapError("tile layers have more than \(LoomTilemap.maxCells) cells in total") }
                totalCells += cells
                let gids = try Self.gids(layer, count: cells)
                layers.append(LoomTileLayer(name: fullName, width: layerWidth, height: layerHeight, gids: gids, visible: layerVisible, opacity: layerOpacity, collides: collides ?? false, offset: layerOffset, parallax: layerParallax))
                explicitCollides.append(collides != nil)
            case "group":
                let children = try Self.array(layer, "layers") ?? []
                try parseLayers(children, depth: depth + 1, prefix: fullName, offset: layerOffset, visible: layerVisible, opacity: layerOpacity, parallax: layerParallax, inheritedCollides: collides)
            case "objectgroup":
                for item in try Self.array(layer, "objects") ?? [] {
                    guard let object = item as? Object else { throw LoomTilemapError("object must be an object") }
                    guard objects.count < LoomTilemap.maxObjects else { throw LoomTilemapError("map has more than \(LoomTilemap.maxObjects) objects") }
                    var parsed = try Self.mapObject(object)
                    parsed.x += layerOffset.x
                    parsed.y += layerOffset.y
                    objects.append(parsed)
                }
            default:
                continue
            }
        }
    }

    mutating func parseTileset(_ entry: Object) throws -> LoomTileset {
        if let source = entry["source"], resources == nil {
            let name = (source as? String).map(Self.lastPathComponent) ?? "?"
            throw LoomTilemapError("external tileset \(name.prefix(LoomTiled.maxString)); embed it in the map")
        }
        let firstGid = try Self.requiredInt(entry, "firstgid", 1...Int(LoomTilemap.gidMask), strict: resources != nil)
        guard let resources, entry["source"] != nil else {
            return try tileset(entry, firstGid: firstGid, path: resources?.mapPath)
        }
        guard entry.count == 2, let source = try Self.string(entry, "source") else {
            throw LoomTilemapError("external tileset reference must contain only firstgid and source")
        }
        let path = try TiledResources.resolve(source, relativeTo: resources.mapPath)
        do {
            let object = try resources.load(path, remainingBytes: &remainingBytes)
            return try tileset(object, firstGid: firstGid, path: path)
        } catch let error as LoomTilemapError {
            throw LoomTilemapError("external tileset \(path): \(error)")
        }
    }

    func tileset(_ object: Object, firstGid: Int, path: String?) throws -> LoomTileset {
        func field(_ key: String, _ range: ClosedRange<Int>) throws -> Int? {
            try Self.int(object, key, range, strict: resources != nil)
        }

        let width = try field("tilewidth", 1...LoomTiled.maxPixelSize) ?? tileWidth
        let height = try field("tileheight", 1...LoomTiled.maxPixelSize) ?? tileHeight
        let margin = try field("margin", 0...LoomTiled.maxPixelSize) ?? 0
        let spacing = try field("spacing", 0...LoomTiled.maxPixelSize) ?? 0
        let imageWidth = try field("imagewidth", 0...LoomTiled.maxImageSize) ?? 0
        let imageHeight = try field("imageheight", 0...LoomTiled.maxImageSize) ?? 0
        let image = try Self.string(object, "image").map { reference in
            guard let path else { return Self.lastPathComponent(reference) }
            return try TiledResources.resolve(reference, relativeTo: path)
        } ?? ""
        let fittedColumns = imageWidth > 0 ? max(0, (imageWidth - 2 * margin + spacing) / (width + spacing)) : 0
        let fittedRows = imageHeight > 0 ? max(0, (imageHeight - 2 * margin + spacing) / (height + spacing)) : 0
        let columns = try field("columns", 0...LoomTiled.maxImageSize) ?? fittedColumns
        let tileCount = try field("tilecount", 0...LoomTilemap.maxCells) ?? columns * fittedRows
        guard tileCount <= LoomTilemap.maxCells, firstGid + tileCount <= Int(LoomTilemap.gidMask) + 1 else { throw LoomTilemapError("tileset at firstgid \(firstGid) has too many tiles") }

        var tiles: [UInt32: LoomTileInfo] = [:]
        let entries = try Self.array(object, "tiles") ?? []
        guard entries.count <= LoomTiled.maxTileEntries else { throw LoomTilemapError("tileset has more than \(LoomTiled.maxTileEntries) tile entries") }
        var seenIDs: Set<Int> = []
        for entry in entries {
            guard let tile = entry as? Object else { throw LoomTilemapError("tile entry must be an object") }
            let id = try Self.requiredInt(tile, "id", 0...LoomTilemap.maxCells, strict: resources != nil)
            if resources != nil {
                guard firstGid + id <= Int(LoomTilemap.gidMask) else { throw LoomTilemapError("tile id \(id) exceeds the gid range") }
                guard seenIDs.insert(id).inserted else { throw LoomTilemapError("duplicate tile id \(id)") }
                guard tile["image"] == nil else { throw LoomTilemapError("per-tile images are not supported; use an atlas") }
            }
            guard tileCount == 0 || id < tileCount else { throw LoomTilemapError("tile id \(id) is outside the tileset (\(tileCount) tiles)") }
            if let info = try Self.tileInfo(tile, tileWidth: width, tileHeight: height) {
                tiles[UInt32(id)] = info
            }
        }
        return LoomTileset(firstGid: UInt32(firstGid), image: image, imageWidth: imageWidth, imageHeight: imageHeight, tileWidth: width, tileHeight: height, columns: columns, tileCount: tileCount, margin: margin, spacing: spacing, tiles: tiles)
    }

    static func tileInfo(_ tile: Object, tileWidth: Int, tileHeight: Int) throws -> LoomTileInfo? {
        let properties = try Self.properties(tile)
        var collision: LoomTileCollision?
        if let value = properties["collision"] {
            guard let name = value as? String else { throw LoomTilemapError("tile property collision must be a string") }
            guard let parsed = collisionNamed(name) else { throw LoomTilemapError("unknown collision \(name)") }
            collision = parsed
        } else if try boolValue(properties["solid"], "solid") == true {
            collision = .solid
        } else if try boolValue(properties["oneWay"] ?? properties["oneway"], "oneWay") == true {
            collision = .oneWay
        } else if let kind = try typeName(tile), let parsed = collisionNamed(kind) {
            collision = parsed
        }
        var trigger: String?
        if let value = properties["trigger"] {
            guard let name = value as? String else { throw LoomTilemapError("tile property trigger must be a string") }
            trigger = name.isEmpty ? nil : name
        }
        var shapes: [LoomTilePolygon] = []
        if let group = tile["objectgroup"] {
            guard let group = group as? Object else { throw LoomTilemapError("tile objectgroup must be an object") }
            let items = try array(group, "objects") ?? []
            guard items.count <= LoomTiled.maxProperties else { throw LoomTilemapError("tile has more than \(LoomTiled.maxProperties) collision objects") }
            let preserveConcavity = try boolValue(properties["preserveConcavity"], "preserveConcavity") ?? false
            let scale = SIMD2<Double>(1 / Double(tileWidth), 1 / Double(tileHeight))
            for item in items {
                guard let object = item as? Object else { throw LoomTilemapError("tile collision object must be an object") }
                shapes += try shapesOf(object, scale: scale, preserveConcavity: preserveConcavity)
                guard !preserveConcavity || shapes.count <= LoomTiled.maxTileShapes else {
                    throw LoomTilemapError("tile collision needs more than \(LoomTiled.maxTileShapes) convex shapes; simplify its objects")
                }
            }
        }
        if collision == nil && !shapes.isEmpty { collision = .custom }
        let info = LoomTileInfo(collision: collision ?? .none, shapes: shapes, trigger: trigger)
        return info == LoomTileInfo() ? nil : info
    }

    static func shapesOf(_ object: Object, scale: SIMD2<Double>, preserveConcavity: Bool) throws -> [LoomTilePolygon] {
        let origin = SIMD2(Double(try float(object, "x") ?? 0), Double(try float(object, "y") ?? 0))
        var points: [SIMD2<Double>] = []
        let isPoint = try bool(object, "point") ?? false
        if let polygon = try array(object, "polygon") {
            guard polygon.count <= LoomTiled.maxShapePoints else { throw LoomTilemapError("collision polygon has more than \(LoomTiled.maxShapePoints) points") }
            points.reserveCapacity(polygon.count)
            for entry in polygon {
                guard let point = entry as? Object else { throw LoomTilemapError("polygon point must be an object") }
                let x = try float(point, "x") ?? 0
                let y = try float(point, "y") ?? 0
                points.append(SIMD2(Double(x), Double(y)))
            }
        } else if object["polyline"] != nil || object["text"] != nil || isPoint {
            return []
        } else {
            let width = Double(try float(object, "width") ?? 0)
            let height = Double(try float(object, "height") ?? 0)
            guard width > 0, height > 0 else { return [] }
            points = [.zero, SIMD2(width, 0), SIMD2(width, height), SIMD2(0, height)]
        }
        let rotation = Double(try float(object, "rotation") ?? 0).truncatingRemainder(dividingBy: 360)
        let angle = rotation * .pi / 180
        let c = abs(rotation) == 90 || abs(rotation) == 270 ? 0 : cos(angle)
        let s = abs(rotation) == 180 ? 0 : sin(angle)
        func transform(_ p: SIMD2<Double>) -> SIMD2<Double> {
            (origin + SIMD2(c * p.x - s * p.y, s * p.x + c * p.y)) * scale
        }
        if preserveConcavity { return try TiledCollision.polygons(points, transform: transform) }
        let clamped = points.map { simd_clamp(SIMD2<Float>(transform($0)), .zero, SIMD2(repeating: 1)) }
        let hull = convexHull(clamped, maxVertices: LoomTiled.maxShapeVertices)
        return hull.count >= 3 ? [LoomTilePolygon(hull)] : []
    }

    static func convexHull(_ input: [SIMD2<Float>], maxVertices: Int) -> [SIMD2<Float>] {
        let sorted = input.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard sorted.count >= 3 else { return [] }
        func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        var hull: [SIMD2<Float>] = []
        hull.reserveCapacity(sorted.count * 2)
        for point in sorted {
            while hull.count >= 2 && cross(hull[hull.count - 2], hull[hull.count - 1], point) <= 1e-7 { hull.removeLast() }
            hull.append(point)
        }
        let lowerCount = hull.count + 1
        for point in sorted.reversed().dropFirst() {
            while hull.count >= lowerCount && cross(hull[hull.count - 2], hull[hull.count - 1], point) <= 1e-7 { hull.removeLast() }
            hull.append(point)
        }
        hull.removeLast()
        guard hull.count >= 3 else { return [] }
        while hull.count > maxVertices {
            var shortest = 0
            var shortestLength = Float.infinity
            for index in hull.indices {
                let length = simd_length_squared(hull[(index + 1) % hull.count] - hull[index])
                if length < shortestLength {
                    shortestLength = length
                    shortest = index
                }
            }
            hull.remove(at: (shortest + 1) % hull.count)
        }
        return hull
    }

    static func collisionNamed(_ name: String) -> LoomTileCollision? {
        switch name.lowercased() {
        case "none": return LoomTileCollision.none
        case "solid": return .solid
        case "oneway", "one-way", "one_way": return .oneWay
        case "sloperight", "slope-right", "slope_right", "/": return .slopeRight
        case "slopeleft", "slope-left", "slope_left", "\\": return .slopeLeft
        case "custom": return .custom
        default: return nil
        }
    }

    static func typeName(_ object: Object) throws -> String? {
        if let type = try string(object, "type"), !type.isEmpty { return type }
        return try string(object, "class")
    }

    static func mapObject(_ object: Object) throws -> LoomMapObject {
        let id = try int(object, "id", 0...Int(Int32.max)) ?? 0
        let name = try string(object, "name") ?? ""
        let type = try typeName(object) ?? ""
        let x = try float(object, "x") ?? 0
        var y = try float(object, "y") ?? 0
        let width = max(0, try float(object, "width") ?? 0)
        let height = max(0, try float(object, "height") ?? 0)
        if let gid = object["gid"] {
            guard number(gid) != nil else { throw LoomTilemapError("object gid must be a number") }
            y -= height
        }
        var properties: [String: String] = [:]
        for (key, value) in try Self.properties(object) {
            if let text = propertyText(value) { properties[key] = text }
        }
        return LoomMapObject(id: id, name: name, type: type, x: x, y: y, width: width, height: height, properties: properties)
    }

    static func propertyText(_ value: Any) -> String? {
        if let text = value as? String { return text }
        guard let number = value as? NSNumber else { return nil }
        if isBoolean(number) { return number.boolValue ? "true" : "false" }
        let double = number.doubleValue
        guard double.isFinite else { return nil }
        if double == double.rounded(), abs(double) < 1e15 { return String(Int64(double)) }
        return String(double)
    }

    static func gids(_ layer: Object, count: Int) throws -> [UInt32] {
        guard let data = layer["data"] else { throw LoomTilemapError("tile layer has no data") }
        let encoding = try string(layer, "encoding") ?? "csv"
        if encoding == "csv" {
            guard let values = data as? NSArray else { throw LoomTilemapError("tile layer data must be an array") }
            guard values.count == count else { throw LoomTilemapError("tile layer data has \(values.count) cells, expected \(count)") }
            var gids = [UInt32](repeating: 0, count: count)
            for (index, value) in values.enumerated() {
                guard let number = number(value), number >= 0, number <= Double(UInt32.max), number == number.rounded() else { throw LoomTilemapError("tile layer data holds an invalid gid") }
                gids[index] = UInt32(number)
            }
            return gids
        }
        guard encoding == "base64" else { throw LoomTilemapError("tile layer encoding \(encoding) is not supported") }
        guard let text = data as? String else { throw LoomTilemapError("base64 tile layer data must be a string") }
        guard let bytes = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { throw LoomTilemapError("tile layer data is not valid base64") }
        let compression = try string(layer, "compression") ?? ""
        let expected = count * 4
        let raw: Data
        switch compression {
        case "":
            raw = bytes
        case "zlib", "gzip":
            let inflated = try inflateLayer(bytes, expected: expected, gzip: compression == "gzip")
            if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *) {
                let source = inflated.span
                var result = [UInt32](repeating: 0, count: count)
                for i in result.indices { result[i] = LoomWireBytes.u32(source, at: i * 4) }
                return result
            }
            raw = Data(inflated)
        case "zstd":
            throw LoomTilemapError("\(compression) compression is not supported; use zlib, gzip or uncompressed base64")
        default:
            throw LoomTilemapError("compression \(compression) is not supported")
        }
        guard raw.count == expected else { throw LoomTilemapError("tile layer data has \(raw.count) bytes, expected \(expected)") }
        return LoomWireBytes.words32(raw, in: raw.startIndex..<raw.endIndex)
    }

    private static func inflateLayer(_ data: Data, expected: Int, gzip: Bool) throws -> [UInt8] {
        if !gzip { return try inflateZlib(data, expected: expected) }
        guard expected <= LoomTilemap.maxCells * 4, let decoded = TiledCompression.gunzip(data, expected: expected) else {
            throw LoomTilemapError("invalid gzip tile layer or incorrect size, expected \(expected) bytes")
        }
        return decoded
    }

    static func inflateZlib(_ data: Data, expected: Int) throws -> [UInt8] {
        guard data.count > 6 else { throw LoomTilemapError("zlib data is truncated") }
        let cmf = data[data.startIndex]
        let flg = data[data.startIndex + 1]
        guard cmf & 0x0F == 8, (Int(cmf) * 256 + Int(flg)) % 31 == 0, flg & 0x20 == 0 else { throw LoomTilemapError("zlib header is invalid") }
        guard let output = TiledCompression.inflate(data, expected: expected) else { throw LoomTilemapError("zlib data does not inflate to \(expected) bytes") }
        return output
    }

    static func properties(_ object: Object) throws -> [String: Any] {
        guard let raw = object["properties"] else { return [:] }
        var result: [String: Any] = [:]
        if let list = raw as? [Any] {
            guard list.count <= LoomTiled.maxProperties else { throw LoomTilemapError("more than \(LoomTiled.maxProperties) properties") }
            for entry in list {
                guard let property = entry as? Object, let name = try string(property, "name") else { throw LoomTilemapError("property must have a name") }
                if let value = property["value"] {
                    if let text = value as? String, text.utf8.count > LoomTiled.maxString { throw LoomTilemapError("property \(name) is longer than \(LoomTiled.maxString) bytes") }
                    result[name] = value
                }
            }
        } else if let dictionary = raw as? Object {
            guard dictionary.count <= LoomTiled.maxProperties else { throw LoomTilemapError("more than \(LoomTiled.maxProperties) properties") }
            for (name, value) in dictionary {
                guard name.utf8.count <= LoomTiled.maxString else { throw LoomTilemapError("property name is longer than \(LoomTiled.maxString) bytes") }
                if let text = value as? String, text.utf8.count > LoomTiled.maxString { throw LoomTilemapError("property \(name) is longer than \(LoomTiled.maxString) bytes") }
                result[name] = value
            }
        } else {
            throw LoomTilemapError("properties must be an array")
        }
        return result
    }

    static func lastPathComponent(_ path: String) -> String {
        let component = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        return component == "." || component == ".." ? "" : component
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        #if canImport(Darwin)
        return CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        return String(cString: number.objCType) == "c"
        #endif
    }

    static func number(_ value: Any) -> Double? {
        guard let number = value as? NSNumber, !isBoolean(number) else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    static func string(_ object: Object, _ key: String) throws -> String? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let text = value as? String else { throw LoomTilemapError("\(key) must be a string") }
        guard text.utf8.count <= LoomTiled.maxString else { throw LoomTilemapError("\(key) is longer than \(LoomTiled.maxString) bytes") }
        return text
    }

    static func array(_ object: Object, _ key: String) throws -> [Any]? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let list = value as? [Any] else { throw LoomTilemapError("\(key) must be an array") }
        return list
    }

    static func bool(_ object: Object, _ key: String) throws -> Bool? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        return try boolValue(value, key)
    }

    static func boolValue(_ value: Any?, _ key: String) throws -> Bool? {
        guard let value else { return nil }
        if let number = value as? NSNumber { return number.boolValue }
        if let text = value as? String {
            if text == "true" { return true }
            if text == "false" { return false }
        }
        throw LoomTilemapError("\(key) must be a bool")
    }

    static func float(_ object: Object, _ key: String) throws -> Float? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let double = number(value), abs(double) <= LoomTiled.maxCoordinate else { throw LoomTilemapError("\(key) must be a finite number within ±\(Int(LoomTiled.maxCoordinate))") }
        return Float(double)
    }

    static func int(_ object: Object, _ key: String, _ range: ClosedRange<Int>, strict: Bool = false) throws -> Int? {
        guard let value = object[key], strict || !(value is NSNull) else { return nil }
        guard let double = number(value), double >= Double(range.lowerBound), double <= Double(range.upperBound) else {
            throw LoomTilemapError("\(key) must be a number in \(range.lowerBound)...\(range.upperBound)")
        }
        guard !strict || double == double.rounded() else { throw LoomTilemapError("\(key) must be an integer") }
        return Int(double)
    }

    static func requiredInt(_ object: Object, _ key: String, _ range: ClosedRange<Int>, strict: Bool = false) throws -> Int {
        guard let value = try int(object, key, range, strict: strict) else { throw LoomTilemapError("\(key) is missing") }
        return value
    }
}
