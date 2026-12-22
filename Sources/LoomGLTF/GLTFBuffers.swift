import Foundation
import LoomWireBytes

struct GLTFContainer {
    let json: JObject
    let bin: Data?

    static let jsonChunk: UInt32 = 0x4E4F_534A
    static let binChunk: UInt32 = 0x004E_4942

    init(_ input: Data, options: GLTFImportOptions) throws {
        let data = input.startIndex == 0 ? input : Data(input)
        if GLTFImporter.isGLB(data) {
            guard data.count >= 20 else { throw GLTFError.malformed("GLB header is truncated") }
            guard GLTFBytes.u32(data, 4) == 2 else { throw GLTFError.unsupported("GLB container version is not 2") }
            let length = Int(GLTFBytes.u32(data, 8))
            guard length == data.count else { throw GLTFError.malformed("GLB length does not match the file") }
            var offset = 12
            var jsonData: Data?
            var binData: Data?
            var chunk = 0
            while offset < length {
                guard length - offset >= 8 else { throw GLTFError.malformed("GLB chunk header is truncated") }
                let chunkLength = Int(GLTFBytes.u32(data, offset))
                let chunkType = GLTFBytes.u32(data, offset + 4)
                let start = offset + 8
                guard chunkLength <= length - start else { throw GLTFError.malformed("GLB chunk runs past the file") }
                if chunk == 0 {
                    guard chunkType == Self.jsonChunk else { throw GLTFError.malformed("GLB does not start with a JSON chunk") }
                    guard chunkLength <= options.maxJSONBytes else { throw GLTFError.limitExceeded("JSON chunk is larger than \(options.maxJSONBytes) bytes") }
                    jsonData = data.subdata(in: start ..< start + chunkLength)
                } else if chunk == 1, chunkType == Self.binChunk {
                    binData = data.subdata(in: start ..< start + chunkLength)
                }
                chunk += 1
                guard chunk <= 64 else { throw GLTFError.limitExceeded("GLB has too many chunks") }
                offset = start + chunkLength
            }
            guard let jsonData else { throw GLTFError.malformed("GLB has no JSON chunk") }
            json = try J.parse(jsonData, maxDepth: options.maxJSONDepth)
            bin = binData
        } else {
            guard GLTFImporter.looksLikeJSON(data) else { throw GLTFError.notGLTF }
            guard data.count <= options.maxJSONBytes else { throw GLTFError.limitExceeded("JSON is larger than \(options.maxJSONBytes) bytes") }
            var body = data
            if body.count >= 3, body[0] == 0xEF, body[1] == 0xBB, body[2] == 0xBF { body = body.subdata(in: 3 ..< body.count) }
            json = try J.parse(body, maxDepth: options.maxJSONDepth)
            bin = nil
        }
        guard let asset = J.object(json["asset"]), let version = J.string(asset["version"]) else {
            throw GLTFError.malformed("asset.version is missing")
        }
        guard version.hasPrefix("2.") else { throw GLTFError.unsupported("glTF version \(version.prefix(16)) is not 2.x") }
        if let minVersion = J.string(asset["minVersion"]), minVersion != "2.0" {
            throw GLTFError.unsupported("glTF minVersion \(minVersion.prefix(16)) is not supported")
        }
        if let required = J.array(json["extensionsRequired"]) {
            for case let name as String in required where GLTFContainer.unsupportedRequired.contains(name) {
                throw GLTFError.unsupported("required extension \(name) is not supported")
            }
        }
    }

    static let unsupportedRequired: Set<String> = [
        "KHR_draco_mesh_compression", "EXT_meshopt_compression", "KHR_meshopt_compression", "KHR_texture_basisu",
    ]
}

enum GLTFComponent: Int {
    case byte = 5120
    case ubyte = 5121
    case short = 5122
    case ushort = 5123
    case uint = 5125
    case float = 5126

    var size: Int {
        switch self {
        case .byte, .ubyte: return 1
        case .short, .ushort: return 2
        case .uint, .float: return 4
        }
    }

    @inline(__always)
    func floatValue(_ bits: UInt32, normalized: Bool) -> Float {
        switch self {
        case .float: return Float(bitPattern: bits)
        case .byte:
            let value = Float(Int8(bitPattern: UInt8(truncatingIfNeeded: bits)))
            return normalized ? max(value / 127, -1) : value
        case .ubyte: return normalized ? Float(bits) / 255 : Float(bits)
        case .short:
            let value = Float(Int16(bitPattern: UInt16(truncatingIfNeeded: bits)))
            return normalized ? max(value / 32767, -1) : value
        case .ushort: return normalized ? Float(bits) / 65535 : Float(bits)
        case .uint: return Float(bits)
        }
    }

    @inline(__always)
    func bits(_ data: Data, at index: Int) -> UInt32 {
        switch self {
        case .byte, .ubyte: return UInt32(data[index])
        case .short, .ushort: return UInt32(LoomWireBytes.word(data, at: index, as: UInt16.self))
        case .uint, .float: return LoomWireBytes.word(data, at: index, as: UInt32.self)
        }
    }

    @available(macOS 10.14.4, *)
    @inline(__always)
    func bits(_ bytes: Span<UInt8>, at index: Int) -> UInt32 {
        switch self {
        case .byte, .ubyte: return UInt32(bytes[index])
        case .short, .ushort: return UInt32(LoomWireBytes.u16(bytes, at: index))
        case .uint, .float: return LoomWireBytes.u32(bytes, at: index)
        }
    }
}

enum GLTFElement: String {
    case scalar = "SCALAR"
    case vec2 = "VEC2"
    case vec3 = "VEC3"
    case vec4 = "VEC4"
    case mat2 = "MAT2"
    case mat3 = "MAT3"
    case mat4 = "MAT4"

    var components: Int {
        switch self {
        case .scalar: return 1
        case .vec2: return 2
        case .vec3: return 3
        case .vec4, .mat2: return 4
        case .mat3: return 9
        case .mat4: return 16
        }
    }
}

struct GLTFBufferView {
    let buffer: Int
    let offset: Int
    let length: Int
    let stride: Int
}

struct GLTFSparse {
    let count: Int
    let indicesView: Int
    let indicesOffset: Int
    let indicesType: GLTFComponent
    let valuesView: Int
    let valuesOffset: Int
}

struct GLTFAccessor {
    let view: Int?
    let offset: Int
    let component: GLTFComponent
    let normalized: Bool
    let count: Int
    let element: GLTFElement
    let sparse: GLTFSparse?
}

final class GLTFStore {
    let buffers: [Data]
    let views: [GLTFBufferView]
    let accessors: [GLTFAccessor]
    private var budget: Int
    private var floatCache: [Int: [Float]] = [:]

    init(json: JObject, bin: Data?, options: GLTFImportOptions) throws {
        let bufferList = try J.list(json, "buffers", max: options.maxBuffers, what: "buffers")
        var loaded: [Data] = []
        loaded.reserveCapacity(bufferList.count)
        var total = 0
        for (i, b) in bufferList.enumerated() {
            guard let length = J.index(b["byteLength"]), length >= 1 else { throw GLTFError.malformed("buffer \(i) has no byteLength") }
            guard length <= options.maxBufferBytes - total else { throw GLTFError.limitExceeded("buffers are larger than \(options.maxBufferBytes) bytes") }
            let data: Data
            if let uri = b["uri"] {
                guard let uri = J.string(uri) else { throw GLTFError.malformed("buffer \(i) uri is not a string") }
                data = try GLTFStore.load(uri: uri, maxBytes: options.maxBufferBytes - total, options: options)
            } else {
                guard i == 0, let bin else { throw GLTFError.malformed("buffer \(i) has no data") }
                data = bin
            }
            guard data.count >= length else { throw GLTFError.malformed("buffer \(i) is shorter than its byteLength") }
            total += length
            loaded.append(data.count == length ? data : data.subdata(in: 0 ..< length))
        }
        buffers = loaded

        let viewList = try J.list(json, "bufferViews", max: options.maxBufferViews, what: "bufferViews")
        var viewsOut: [GLTFBufferView] = []
        viewsOut.reserveCapacity(viewList.count)
        for (i, v) in viewList.enumerated() {
            let buffer = try J.requiredIndex(v, "buffer", below: loaded.count, what: "bufferView \(i)")
            let offset = v["byteOffset"] == nil ? 0 : try J.index(v["byteOffset"]).orThrow("bufferView \(i) byteOffset")
            guard let length = J.index(v["byteLength"]), length >= 1 else { throw GLTFError.malformed("bufferView \(i) has no byteLength") }
            var stride = 0
            if v["byteStride"] != nil {
                guard let s = J.index(v["byteStride"]), s >= 4, s <= 252, s % 4 == 0 else { throw GLTFError.malformed("bufferView \(i) byteStride is invalid") }
                stride = s
            }
            guard offset <= loaded[buffer].count, length <= loaded[buffer].count - offset else {
                throw GLTFError.malformed("bufferView \(i) runs past its buffer")
            }
            viewsOut.append(GLTFBufferView(buffer: buffer, offset: offset, length: length, stride: stride))
        }
        views = viewsOut

        let accessorList = try J.list(json, "accessors", max: options.maxAccessors, what: "accessors")
        var accessorsOut: [GLTFAccessor] = []
        accessorsOut.reserveCapacity(accessorList.count)
        for (i, a) in accessorList.enumerated() {
            let what = "accessor \(i)"
            let view = try J.optionalIndex(a, "bufferView", below: viewsOut.count, what: what)
            let offset = a["byteOffset"] == nil ? 0 : try J.index(a["byteOffset"]).orThrow("\(what) byteOffset")
            guard let ct = J.index(a["componentType"]), let component = GLTFComponent(rawValue: ct) else { throw GLTFError.malformed("\(what) componentType is invalid") }
            guard let count = J.index(a["count"]), count >= 1 else { throw GLTFError.malformed("\(what) count is invalid") }
            guard let typeName = J.string(a["type"]), let element = GLTFElement(rawValue: typeName) else { throw GLTFError.malformed("\(what) type is invalid") }
            let normalized = J.bool(a["normalized"]) ?? false
            var sparse: GLTFSparse?
            if let s = J.object(a["sparse"]) {
                guard let sCount = J.index(s["count"]), sCount >= 1, sCount <= count,
                      let si = J.object(s["indices"]), let sv = J.object(s["values"]) else { throw GLTFError.malformed("\(what) sparse is invalid") }
                let iv = try J.requiredIndex(si, "bufferView", below: viewsOut.count, what: "\(what) sparse indices")
                let io = si["byteOffset"] == nil ? 0 : try J.index(si["byteOffset"]).orThrow("\(what) sparse indices byteOffset")
                guard let ict = J.index(si["componentType"]), let it = GLTFComponent(rawValue: ict), it == .ubyte || it == .ushort || it == .uint else {
                    throw GLTFError.malformed("\(what) sparse index type is invalid")
                }
                let vv = try J.requiredIndex(sv, "bufferView", below: viewsOut.count, what: "\(what) sparse values")
                let vo = sv["byteOffset"] == nil ? 0 : try J.index(sv["byteOffset"]).orThrow("\(what) sparse values byteOffset")
                sparse = GLTFSparse(count: sCount, indicesView: iv, indicesOffset: io, indicesType: it, valuesView: vv, valuesOffset: vo)
            }
            if let view {
                let v = viewsOut[view]
                let elementSize = component.size * element.components
                let stride = v.stride != 0 ? v.stride : elementSize
                guard stride >= elementSize else { throw GLTFError.malformed("\(what) is wider than its byteStride") }
                let (span, o1) = stride.multipliedReportingOverflow(by: count - 1)
                let (end1, o2) = span.addingReportingOverflow(elementSize)
                let (end, o3) = end1.addingReportingOverflow(offset)
                guard !o1, !o2, !o3, end <= v.length else { throw GLTFError.malformed("\(what) runs past its bufferView") }
            } else if sparse == nil {
                guard offset == 0 else { throw GLTFError.malformed("\(what) has an offset but no bufferView") }
            }
            accessorsOut.append(GLTFAccessor(view: view, offset: offset, component: component, normalized: normalized, count: count, element: element, sparse: sparse))
        }
        accessors = accessorsOut
        budget = options.maxReadComponents
    }

    static func load(uri: String, maxBytes: Int, options: GLTFImportOptions) throws -> Data {
        if uri.hasPrefix("data:") {
            guard let comma = uri.firstIndex(of: ",") else { throw GLTFError.malformed("data URI has no payload") }
            let header = uri[uri.index(uri.startIndex, offsetBy: 5) ..< comma]
            guard header.hasSuffix(";base64") else { throw GLTFError.unsupported("data URI is not base64") }
            let body = uri[uri.index(after: comma)...]
            let padding = body.hasSuffix("==") ? 2 : (body.hasSuffix("=") ? 1 : 0)
            let estimated = max(0, body.utf8.count / 4 * 3 - padding)
            guard estimated <= maxBytes else { throw GLTFError.limitExceeded("data URI is larger than \(maxBytes) bytes") }
            guard let decoded = Data(base64Encoded: String(body)) else { throw GLTFError.malformed("data URI is not valid base64") }
            guard decoded.count <= maxBytes else { throw GLTFError.limitExceeded("data URI is larger than \(maxBytes) bytes") }
            return decoded
        }
        guard let resolve = options.resolveURI else { throw GLTFError.unsupported("external resource \(uri.prefix(64)) is not available; embed it or use .glb") }
        guard isSafeRelative(uri) else { throw GLTFError.malformed("external resource path is not a plain relative path") }
        guard let data = resolve(uri) else { throw GLTFError.malformed("external resource \(uri.prefix(64)) is missing") }
        guard data.count <= maxBytes else { throw GLTFError.limitExceeded("external resource is larger than \(maxBytes) bytes") }
        return data.startIndex == 0 ? data : Data(data)
    }

    static func isSafeRelative(_ uri: String) -> Bool {
        guard !uri.isEmpty, uri.utf8.count <= 512, !uri.hasPrefix("/"), !uri.contains(":"), !uri.contains("\\") else { return false }
        if uri.utf8.contains(where: { $0 < 32 || $0 == 127 }) { return false }
        let decoded = uri.removingPercentEncoding ?? uri
        return !decoded.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0 == "." || $0.isEmpty }
    }

    private func spend(_ n: Int) throws {
        guard n <= budget else { throw GLTFError.limitExceeded("accessor data exceeds the read budget") }
        budget -= n
    }

    func element(_ index: Int) -> GLTFElement { accessors[index].element }
    func count(_ index: Int) -> Int { accessors[index].count }

    func viewBytes(_ index: Int) throws -> Data {
        let v = views[index]
        return buffers[v.buffer].subdata(in: v.offset ..< v.offset + v.length)
    }

    func floats(_ index: Int, _ allowed: Set<GLTFElement>, what: String) throws -> [Float] {
        let a = accessors[index]
        guard allowed.contains(a.element) else { throw GLTFError.malformed("\(what) accessor has type \(a.element.rawValue)") }
        if let cached = floatCache[index] { return cached }
        let comps = a.element.components
        if a.element == .mat2 || a.element == .mat3 {
            guard a.component == .float else { throw GLTFError.unsupported("\(what) packed matrices are not supported") }
        }
        let (n, overflow) = a.count.multipliedReportingOverflow(by: comps)
        guard !overflow else { throw GLTFError.limitExceeded("\(what) accessor is too large") }
        try spend(n)
        let read = try readRanges(for: a, what: what)
        var out: [Float]
        if let dense = read.dense, a.component == .float, dense.stride == 4 * comps {
            out = LoomWireBytes.floats(dense.data, in: dense.range)
        } else {
            out = Array(repeating: 0, count: n)
            if let dense = read.dense {
                Self.scatter(dense, count: a.count, comps: comps, component: a.component, into: &out) {
                    a.component.floatValue($0, normalized: a.normalized)
                }
            }
        }
        if let sparse = read.sparse {
            Self.scatter(sparse.source, count: sparse.targets.count, comps: comps, component: a.component,
                         into: &out, targets: sparse.targets) { a.component.floatValue($0, normalized: a.normalized) }
        }
        for f in out where !f.isFinite { throw GLTFError.malformed("\(what) has non-finite values") }
        floatCache[index] = out
        return out
    }

    func uints(_ index: Int, _ allowed: Set<GLTFElement>, what: String) throws -> [UInt32] {
        let a = accessors[index]
        guard allowed.contains(a.element) else { throw GLTFError.malformed("\(what) accessor has type \(a.element.rawValue)") }
        guard a.component == .ubyte || a.component == .ushort || a.component == .uint else {
            throw GLTFError.malformed("\(what) accessor is not an unsigned integer accessor")
        }
        let comps = a.element.components
        let (n, overflow) = a.count.multipliedReportingOverflow(by: comps)
        guard !overflow else { throw GLTFError.limitExceeded("\(what) accessor is too large") }
        try spend(n)
        let read = try readRanges(for: a, what: what)
        var out: [UInt32]
        if let dense = read.dense, dense.stride == a.component.size * comps,
           a.component == .uint {
            out = LoomWireBytes.words32(dense.data, in: dense.range)
        } else {
            out = Array(repeating: 0, count: n)
            if let dense = read.dense {
                Self.scatter(dense, count: a.count, comps: comps, component: a.component, into: &out) { $0 }
            }
        }
        if let sparse = read.sparse {
            Self.scatter(sparse.source, count: sparse.targets.count, comps: comps, component: a.component,
                         into: &out, targets: sparse.targets) { $0 }
        }
        return out
    }

    private struct ReadRange {
        let data: Data
        let range: Range<Int>
        let stride: Int
    }

    private func readRanges(for accessor: GLTFAccessor, what: String) throws -> (dense: ReadRange?, sparse: (source: ReadRange, targets: [Int])?) {
        let elementBytes = accessor.component.size * accessor.element.components
        let dense = accessor.view.map { index in
            let view = views[index]
            let stride = view.stride == 0 ? elementBytes : view.stride
            let start = view.offset + accessor.offset
            let end = start + (accessor.count - 1) * stride + elementBytes
            return ReadRange(data: buffers[view.buffer], range: start..<end, stride: stride)
        }
        guard let sparse = accessor.sparse else { return (dense, nil) }
        let view = views[sparse.valuesView]
        guard sparse.valuesOffset <= view.length, sparse.count <= (view.length - sparse.valuesOffset) / elementBytes else {
            throw GLTFError.malformed("\(what) sparse values run past their bufferView")
        }
        let start = view.offset + sparse.valuesOffset
        let end = start + sparse.count * elementBytes
        let source = ReadRange(data: buffers[view.buffer], range: start..<end, stride: elementBytes)
        return (dense, (source, try sparseIndices(sparse, limit: accessor.count)))
    }

    private func sparseIndices(_ s: GLTFSparse, limit: Int) throws -> [Int] {
        let v = views[s.indicesView]
        let size = s.indicesType.size
        let (bytes, o1) = size.multipliedReportingOverflow(by: s.count)
        let (end, o2) = bytes.addingReportingOverflow(s.indicesOffset)
        guard !o1, !o2, end <= v.length else { throw GLTFError.malformed("sparse indices run past their bufferView") }
        try spend(s.count)
        let data = buffers[v.buffer]
        let start = v.offset + s.indicesOffset
        var out: [Int] = []
        out.reserveCapacity(s.count)
        var prev = -1
        for index in stride(from: start, to: start + bytes, by: size) {
            let value = Int(s.indicesType.bits(data, at: index))
            guard value > prev, value < limit else {
                throw GLTFError.malformed("sparse indices are not increasing or out of range")
            }
            prev = value
            out.append(value)
        }
        return out
    }

    private static func scatter<Element>(
        _ source: ReadRange, count: Int, comps: Int, component: GLTFComponent,
        into dest: inout [Element], targets: [Int]? = nil, convert: (UInt32) -> Element
    ) {
        let size = component.size
        @inline(__always)
        func copy(_ dest: inout [Element], start: Int, load: (Int) -> UInt32) {
            for index in 0..<count {
                let from = start + index * source.stride
                let to = (targets?[index] ?? index) * comps
                for channel in 0..<comps {
                    dest[to + channel] = convert(load(from + channel * size))
                }
            }
        }
        if #available(macOS 10.14.4, *) {
            let data = source.data
            let bytes = data.span.extracting(source.range)
            copy(&dest, start: 0) { component.bits(bytes, at: $0) }
        } else {
            copy(&dest, start: source.range.lowerBound) { component.bits(source.data, at: $0) }
        }
    }
}

extension Optional where Wrapped == Int {
    func orThrow(_ what: String) throws -> Int {
        guard let v = self else { throw GLTFError.malformed("\(what) is invalid") }
        return v
    }
}
