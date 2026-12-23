import Foundation
import LoomCore
import LoomGame
import LoomTiledImport

extension Codegen {
    static let camera2DKinds: Set<String> = ["follow", "fixed"]
    static let camera2DLabels: Set<String> = ["smoothing", "deadZone", "lookAhead", "lookAheadSmoothing", "bounds", "zoom", "shake", "shakeDecay", "at"]
    static let tilemapViewLabels: Set<String> = ["draw", "collide", "layer", "collidesWith", "friction", "scale"]
    static let spriteViewLabels: Set<String> = ["clip", "flip", "speed", "playing", "scale"]
    static let pixelsLabels: Set<String> = ["palette", "size", "data"]
    static let spritesheetLabels: Set<String> = ["image", "frame", "columns", "margin", "spacing", "clips"]
    static let spriteClipLabels: Set<String> = ["frames", "fps", "loop", "next", "events"]
    static let tilemapLabels: Set<String> = ["tiled", "tileset", "tile", "columns", "margin", "spacing", "legend", "collision", "triggers", "markers", "layers", "data", "collides"]
    static let tileCollisionNames: [String: LoomTileCollision] = ["solid": .solid, "oneWay": .oneWay, "slopeRight": .slopeRight, "slopeLeft": .slopeLeft, "none": .none]

    func validateCamera2D(_ e: ExprAST, _ loc: Location) throws {
        let usage = "camera is .follow(\"id\", smoothing:, deadZone:, lookAhead:, bounds:, zoom:) or .fixed(at: [x, y], zoom:)"
        switch e {
        case let .enumCase(kind, _):
            guard Codegen.camera2DKinds.contains(kind) else { throw error(usage, loc) }
        case let .record(values):
            guard let c = values.first(where: { $0.0 == "case" }), case let .literal(.string(kind)) = c.1 else { return }
            guard Codegen.camera2DKinds.contains(kind) else { throw error(usage, loc) }
            for (label, _) in values where label != "case" && label != "_0" && !Codegen.camera2DLabels.contains(label) {
                throw unknownArgumentError("camera", label, allowed: Codegen.camera2DLabels, loc)
            }
        default:
            return
        }
    }

    mutating func gameView(_ name: String, _ args: [Arg], scope: Scope, loc: Location) throws -> [Prop] {
        let tilemap = name == "Tilemap"
        let keyword = tilemap ? "tilemap" : "spritesheet"
        let allowed = tilemap ? Codegen.tilemapViewLabels : Codegen.spriteViewLabels
        var asset: Value?
        var fields: [(String, ExprAST)] = [("kind", .literal(.string(tilemap ? "tilemap" : "sprite")))]
        var scale = 1.0
        for (i, a) in args.enumerated() {
            let loc = a.loc ?? loc
            guard case let .expr(e) = a.value else { throw error("\(name) takes values", loc) }
            if a.label == nil && i == 0 {
                guard case let .literal(.string(id)) = e else { throw error("\(name)(\"name\") names a top-level \(keyword) declaration", loc) }
                asset = try gameAsset(keyword, id, loc)
                continue
            }
            guard let label = a.label, allowed.contains(label) else { throw error("\(name) takes a \(keyword) name, then \(allowed.sorted().map { $0 + ":" }.joined(separator: ", "))", loc) }
            if label == "scale" {
                guard let v = try constant(e, scope)?.asDouble, v.isFinite, v > 0, v <= 64 else { throw error("\(name) scale: is a constant number of points per pixel, 0…64", loc) }
                scale = v
            }
            fields.append((label, e))
        }
        guard let asset, case let .record(r) = asset else { throw error("\(name)(\"name\") needs the name of a \(keyword) declaration", loc) }
        fields.append((tilemap ? "map" : "sheet", .literal(asset)))
        let width: Double, height: Double
        if tilemap {
            width = Double((r["w"]?.asInt ?? 0) * (r["tw"]?.asInt ?? 0)) * scale
            height = Double((r["h"]?.asInt ?? 0) * (r["th"]?.asInt ?? 0)) * scale
        } else {
            width = Double(r["fw"]?.asInt ?? 16) * scale
            height = Double(r["fh"]?.asInt ?? 16) * scale
        }
        return [Prop(.game, try propValue(.record(fields), scope)), Prop(.width, .constant(.double(width))), Prop(.height, .constant(.double(height)))]
    }

    mutating func gameAsset(_ keyword: String, _ name: String, _ loc: Location) throws -> Value {
        let key = keyword + ":" + name
        if let v = gameAssetCache[key] { return v }
        guard let decl = file.gameAssets.first(where: { $0.keyword == keyword && $0.name == name }) else { throw error("unknown \(keyword) \(name)", loc) }
        let scope = Scope(parent: nil)
        var values: [String: Value] = [:]
        let outer = order
        defer { order = outer }
        order = [:]
        let allowed = keyword == "pixels" ? Codegen.pixelsLabels : keyword == "spritesheet" ? Codegen.spritesheetLabels : Codegen.tilemapLabels
        for a in decl.args {
            let loc = a.loc ?? decl.loc
            guard let label = a.label, case let .expr(e) = a.value else { throw error("\(keyword) takes labelled values", loc) }
            guard allowed.contains(label) else { throw unknownArgumentError(keyword, label, allowed: allowed, loc) }
            if case let .record(items) = e { order[label] = items.map(\.0) }
            guard let v = try constant(e, scope) else { throw error("\(keyword) \(label): must be a constant", loc) }
            values[label] = v
        }
        let value: Value
        do {
            switch keyword {
            case "pixels": value = LoomGameValues.pixels(try pixelArt(values, decl.loc))
            case "spritesheet": value = try spriteSheet(values, decl.loc)
            default: value = try tilemap(values, decl.loc)
            }
        } catch let e as LoomPixelArtError {
            throw error(e.message, decl.loc)
        } catch let e as LoomTilemapError {
            throw error("tilemap \(name): \(e.message)", decl.loc)
        }
        gameAssetCache[key] = value
        return value
    }

    func ordered(_ label: String, _ keys: [String]) -> [String] {
        guard let o = order[label], Set(o) == Set(keys) else { return keys }
        return o
    }

    func unknownArgumentError(_ keyword: String, _ name: String, allowed: Set<String>, _ loc: Location) -> CompileError {
        error("unknown \(keyword) argument \(name) (\(allowed.sorted().joined(separator: ", ")))", loc)
    }

    static func atlasGridCount(total: Int, cell: Int, margin: Int, spacing: Int) -> Int {
        max(1, (total - 2 * margin + spacing) / (cell + spacing))
    }

    func atlasLayout(_ values: [String: Value], _ keyword: String, imageWidth: Int?, cell: Int, _ loc: Location) throws -> (columns: Int, margin: Int, spacing: Int) {
        func inset(_ label: String) throws -> Int {
            guard let value = values[label] else { return 0 }
            guard let n = value.asInt, (0...1024).contains(n) else { throw error("\(keyword) \(label): is 0…1024 pixels", loc) }
            return n
        }
        let margin = try inset("margin"), spacing = try inset("spacing")
        guard let columns = values["columns"]?.asInt ?? imageWidth.map({ Codegen.atlasGridCount(total: $0, cell: cell, margin: margin, spacing: spacing) }) else {
            throw error("\(keyword) columns: is required for an image atlas", loc)
        }
        guard (1...4096).contains(columns) else { throw error("\(keyword) columns: is 1…4096", loc) }
        return (columns, margin, spacing)
    }

    func pixelArt(_ values: [String: Value], _ loc: Location) throws -> LoomPixelArt {
        guard case let .record(p)? = values["palette"] else { throw error("pixels palette: is a record [\"a\": \"#rrggbb\", …]", loc) }
        var palette: [(key: Character, rgba: UInt32)] = []
        for k in p.keys {
            guard k.count == 1, let ch = k.first, let text = p[k]?.asString, let c = LoomPixelArt.color(text) else { throw error("pixels palette maps single characters to \"#rrggbb\" or \"#rrggbbaa\"", loc) }
            palette.append((ch, c))
        }
        guard let size = values["size"]?.asList, size.count == 2, let w = size[0].asInt, let h = size[1].asInt else { throw error("pixels size: is [width, height]", loc) }
        guard let data = values["data"]?.asString else { throw error("pixels data: is a string", loc) }
        return try LoomPixelArt.parse(data, width: w, height: h, palette: palette)
    }

    mutating func pixelsValue(named image: String, _ loc: Location) throws -> Value? {
        var candidates = [image]
        if let dot = image.lastIndex(of: ".") { candidates.append(String(image[..<dot])) }
        for c in candidates where file.gameAssets.contains(where: { $0.keyword == "pixels" && $0.name == c }) {
            return try gameAsset("pixels", c, loc)
        }
        return nil
    }

    static func size2(_ v: Value?, _ fallback: Int) -> (Int, Int)? {
        guard let v else { return (fallback, fallback) }
        if let n = v.asInt { return (n, n) }
        guard let l = v.asList, l.count == 2, let a = l[0].asInt, let b = l[1].asInt else { return nil }
        return (a, b)
    }

    mutating func spriteSheet(_ values: [String: Value], _ loc: Location) throws -> Value {
        guard let image = values["image"]?.asString, !image.isEmpty else { throw error("spritesheet image: names a pixels declaration or an image", loc) }
        guard let (fw, fh) = Codegen.size2(values["frame"], 16), fw >= 1, fh >= 1, fw <= 4096, fh <= 4096 else { throw error("spritesheet frame: is a size or [width, height]", loc) }
        let pixels = try pixelsValue(named: image, loc)
        let (columns, margin, spacing) = try atlasLayout(values, "spritesheet", imageWidth: LoomGameValues.pixels(pixels)?.width, cell: fw, loc)
        var clips: [LoomSpriteClip] = []
        if let c = values["clips"] {
            guard case let .record(r) = c else { throw error("spritesheet clips: is a record [\"run\": [\"frames\": [0, 1], \"fps\": 10], …]", loc) }
            for name in ordered("clips", r.keys) {
                guard case let .record(clip)? = r[name] else { throw error("clip \(name) is a record with frames:, fps:, loop:, next: and events:", loc) }
                for k in clip.keys where !Codegen.spriteClipLabels.contains(k) {
                    throw unknownArgumentError("clip", k, allowed: Codegen.spriteClipLabels, loc)
                }
                func index(_ value: Value) throws -> Int32 {
                    guard let n = value.asInt, n >= 0, n < 65_536 else { throw error("clip \(name) frames are frame indexes 0…65535", loc) }
                    return Int32(n)
                }
                let frames: [Int32]
                if let value = clip["frames"], value.asInt != nil {
                    frames = [try index(value)]
                } else if let l = clip["frames"]?.asList, !l.isEmpty, l.count <= LoomSpriteSheet.maxFramesPerClip {
                    frames = try l.map(index)
                } else {
                    throw error("clip \(name) needs frames: [index, …] (1…\(LoomSpriteSheet.maxFramesPerClip))", loc)
                }
                var events: [LoomSpriteEvent] = []
                if case let .record(ev)? = clip["events"] {
                    for k in ev.keys {
                        guard let f = Int32(k), f >= 0, f < frames.count, let n = ev[k]?.asString else { throw error("clip \(name) events: maps a frame position \"0\"…\"\(frames.count - 1)\" to an event name", loc) }
                        events.append(LoomSpriteEvent(frame: f, name: n))
                    }
                } else if let ev = clip["events"] {
                    throw error("clip \(name) events: is a record [\"1\": \"step\"], got \(ev)", loc)
                }
                guard events.count <= LoomSpriteSheet.maxEventsPerClip else { throw error("at most \(LoomSpriteSheet.maxEventsPerClip) events per clip", loc) }
                let next = clip["next"]?.asString
                if let next, !r.keys.contains(next) { throw error("clip \(name) next: \(next) is not a clip of this sheet", loc) }
                let fps = clip["fps"]?.asDouble ?? 10
                guard fps.isFinite, fps >= 0, fps <= 240 else { throw error("clip \(name) fps: is 0…240", loc) }
                clips.append(LoomSpriteClip(name: name, frames: frames, fps: Float(fps), loop: clip["loop"]?.isTruthy ?? true, next: next, events: events.sorted { $0.frame < $1.frame }))
            }
        }
        guard clips.count <= LoomSpriteSheet.maxClips else { throw error("at most \(LoomSpriteSheet.maxClips) clips per sheet", loc) }
        if clips.isEmpty { clips = [LoomSpriteClip(name: "default", frames: [0], fps: 0)] }
        let sheet = LoomSpriteSheet(image: image, frameWidth: fw, frameHeight: fh, columns: columns, margin: margin, spacing: spacing, clips: clips)
        return LoomGameValues.spriteSheet(sheet, pixels: pixels)
    }

    mutating func tiledText(_ source: String, _ loc: Location) throws -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") { return trimmed }
        guard let resolve = moduleResolver else { throw error("tilemap tiled: \"\(source)\" needs a file resolver; pass the map's JSON inline or compile with modules", loc) }
        let lower = trimmed.lowercased()
        guard lower.hasSuffix(".tmj") || lower.hasSuffix(".json") else { throw error("tilemap tiled: is Tiled JSON or a path to a .tmj file", loc) }
        do {
            return try resolve(trimmed, sourceID).text
        } catch {
            throw self.error("tilemap tiled: \(error)", loc)
        }
    }

    func checkRuntimeLimits(_ map: LoomTilemap) throws {
        func check(_ name: String, _ value: Int, limit: Int = 1024) throws {
            guard value <= limit else { throw LoomTilemapError("\(name) is \(value), limit \(limit)") }
        }
        try check("tilewidth", map.tileWidth)
        try check("tileheight", map.tileHeight)
        for tileset in map.tilesets {
            let owner = "tileset at firstgid \(tileset.firstGid):"
            let hasPolygons = tileset.tiles.values.contains { $0.collision == .slopeRight || $0.collision == .slopeLeft || $0.collision == .custom && !$0.shapes.isEmpty }
            if !tileset.image.isEmpty || hasPolygons {
                try check("\(owner) tilewidth", tileset.tileWidth)
                try check("\(owner) tileheight", tileset.tileHeight)
            }
            if !tileset.image.isEmpty {
                try check("\(owner) margin", tileset.margin)
                try check("\(owner) spacing", tileset.spacing)
                try check("\(owner) columns", tileset.columns, limit: 4096)
            }
            for (id, info) in tileset.tiles.sorted(by: { $0.key < $1.key }) where info.collision == .custom && info.shapes.count > 8 {
                throw LoomTilemapError("\(owner) tile \(id) has \(info.shapes.count) collision shapes, limit 8")
            }
        }
    }

    mutating func tilemap(_ values: [String: Value], _ loc: Location) throws -> Value {
        var pixels: [String: Value] = [:]
        if let tiled = values["tiled"] {
            guard values.count == 1, let text = tiled.asString else { throw error("tilemap tiled: takes the map alone (Tiled JSON or a .tmj path)", loc) }
            let source = try tiledText(text, loc)
            guard source.utf8.count <= LoomTiled.maxBytes else { throw error("tilemap tiled: map is larger than \(LoomTiled.maxBytes >> 20) MB", loc) }
            let map = try LoomTiled.parse(source)
            try checkRuntimeLimits(map)
            for ts in map.tilesets { if let art = try pixelsValue(named: ts.image, loc) { pixels[ts.image] = art } }
            return LoomGameValues.tilemap(map, pixels: pixels)
        }
        guard let image = values["tileset"]?.asString, !image.isEmpty else { throw error("tilemap tileset: names a pixels declaration or an image", loc) }
        guard let (tw, th) = Codegen.size2(values["tile"], 16), tw >= 1, th >= 1, tw <= 1024, th <= 1024 else { throw error("tilemap tile: is a size or [width, height] in pixels", loc) }
        let art = try pixelsValue(named: image, loc)
        if let art { pixels[image] = art }
        let decoded = LoomGameValues.pixels(art)
        let (columns, margin, spacing) = try atlasLayout(values, "tilemap", imageWidth: decoded?.width, cell: tw, loc)
        var legend: [Character: UInt32] = [:]
        guard case let .record(lr)? = values["legend"] else { throw error("tilemap legend: maps characters to tile indexes [\"#\": 0, …]", loc) }
        for k in lr.keys {
            guard k.count == 1, let ch = k.first, ch != ".", ch != " ", let n = lr[k]?.asInt, n >= 0, n < 1 << 20 else { throw error("tilemap legend: maps single characters (not \".\" or space) to tile indexes 0…", loc) }
            legend[ch] = UInt32(n + 1)
        }
        var infos: [UInt32: LoomTileInfo] = [:]
        func local(_ k: String, _ what: String) throws -> UInt32 {
            guard k.count == 1, let ch = k.first, let gid = legend[ch] else { throw error("tilemap \(what): uses \"\(k)\", which is not in the legend", loc) }
            return gid - 1
        }
        if case let .record(cr)? = values["collision"] {
            for k in cr.keys {
                guard let name = cr[k]?.asString, let kind = Codegen.tileCollisionNames[name] else { throw error("tilemap collision: kinds are \(Codegen.tileCollisionNames.keys.sorted().map { "." + $0 }.joined(separator: ", "))", loc) }
                infos[try local(k, "collision"), default: LoomTileInfo()].collision = kind
            }
        } else if values["collision"] != nil {
            throw error("tilemap collision: maps legend characters to .solid, .oneWay, .slopeRight or .slopeLeft", loc)
        }
        if case let .record(tr)? = values["triggers"] {
            for k in tr.keys {
                guard let name = tr[k]?.asString, !name.isEmpty, name.count <= 64 else { throw error("tilemap triggers: maps legend characters to sensor ids", loc) }
                infos[try local(k, "triggers"), default: LoomTileInfo()].trigger = name
            }
        }
        var markers: [Character: String] = [:]
        if case let .record(mr)? = values["markers"] {
            for k in mr.keys {
                guard k.count == 1, let ch = k.first, legend[ch] == nil, let type = mr[k]?.asString else { throw error("tilemap markers: maps characters that are not in the legend to object types", loc) }
                markers[ch] = type
            }
        }
        var sources: [(String, String)] = []
        if case let .record(layers)? = values["layers"] {
            for k in ordered("layers", layers.keys) {
                guard let text = layers[k]?.asString else { throw error("tilemap layers: maps layer names to rows of characters", loc) }
                sources.append((k, text))
            }
        } else if let text = values["data"]?.asString {
            sources.append(("main", text))
        } else {
            throw error("tilemap needs data: \"\"\"rows\"\"\" or layers: [\"name\": \"\"\"rows\"\"\", …]", loc)
        }
        guard !sources.isEmpty, sources.count <= LoomTilemap.maxLayers else { throw error("tilemap has 1…\(LoomTilemap.maxLayers) layers", loc) }
        var collides: Set<String>?
        if let value = values["collides"] {
            let names = value.asList?.compactMap { $0.asString } ?? []
            guard let list = value.asList, list.count == names.count, names.allSatisfy({ name in sources.contains { $0.0 == name } }) else {
                throw error("tilemap collides: is a list of layer names: \(sources.map { "\"" + $0.0 + "\"" }.joined(separator: ", "))", loc)
            }
            collides = Set(names)
        }
        var built: [(name: String, width: Int, height: Int, gids: [UInt32])] = []
        var objects: [LoomMapObject] = []
        for (name, text) in sources {
            var rows = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }.map(String.init)
            if let last = rows.last, last.trimmingCharacters(in: .whitespaces).isEmpty { rows.removeLast() }
            if !markers.isEmpty {
                for (y, row) in rows.enumerated() {
                    var cleaned = ""
                    for (x, ch) in row.enumerated() {
                        if let type = markers[ch] {
                            guard objects.count < LoomTilemap.maxObjects else { throw error("tilemap has more than \(LoomTilemap.maxObjects) markers", loc) }
                            objects.append(LoomMapObject(id: objects.count + 1, name: type, type: type, x: Float(x * tw), y: Float(y * th), width: Float(tw), height: Float(th), properties: [:]))
                            cleaned.append(".")
                        } else {
                            cleaned.append(ch)
                        }
                    }
                    rows[y] = cleaned
                }
            }
            let grid = try LoomTilemap.ascii(rows: rows, legend: legend)
            built.append((name, grid.width, grid.height, grid.gids))
        }
        let width = built.map(\.width).max() ?? 0, height = built.map(\.height).max() ?? 0
        guard width > 0, height > 0 else { throw error("tilemap data is empty", loc) }
        guard width * height * built.count <= LoomTilemap.maxCells else { throw error("tilemap has more than \(LoomTilemap.maxCells) cells over all layers", loc) }
        let layers: [LoomTileLayer] = built.map { b in
            var gids = [UInt32](repeating: 0, count: width * height)
            for y in 0..<b.height { for x in 0..<b.width { gids[y * width + x] = b.gids[y * b.width + x] } }
            return LoomTileLayer(name: b.name, width: width, height: height, gids: gids, collides: collides?.contains(b.name) ?? true)
        }
        let highest = Int(legend.values.max() ?? 1)
        let rowsInArt = decoded.map { Codegen.atlasGridCount(total: $0.height, cell: th, margin: margin, spacing: spacing) }
        let tileset = LoomTileset(firstGid: 1, image: image, imageWidth: decoded?.width ?? 0, imageHeight: decoded?.height ?? 0,
                                  tileWidth: tw, tileHeight: th, columns: columns, tileCount: max(highest, rowsInArt.map { $0 * columns } ?? highest),
                                  margin: margin, spacing: spacing, tiles: infos)
        let map = LoomTilemap(width: width, height: height, tileWidth: tw, tileHeight: th, tilesets: [tileset], layers: layers, objects: objects)
        return LoomGameValues.tilemap(map, pixels: pixels)
    }
}
