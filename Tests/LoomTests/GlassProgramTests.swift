import Foundation
import LoomCore
import XCTest

private struct Reader {
    let bytes: [UInt8]
    var at = 0
    struct Truncated: Error {}

    mutating func word() throws -> UInt32 {
        guard at + 4 <= bytes.count else { throw Truncated() }
        let v = (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[at + $1]) << UInt32(8 * $1) }
        at += 4
        return v
    }

    mutating func int() throws -> Int { Int(try word()) }
    mutating func float() throws -> Float { Float(bitPattern: try word()) }

    mutating func list<T>(_ count: Int, _ item: (inout Reader) throws -> T) throws -> [T] {
        var out: [T] = []
        for _ in 0..<count { out.append(try item(&self)) }
        return out
    }

    mutating func texture() throws -> GlassProgramTexture {
        let w = try int(), h = try int()
        let format = try XCTUnwrap(GlassProgramFormat(rawValue: try word()))
        return GlassProgramTexture(width: w, height: h, format: format, mips: try int())
    }

    mutating func step() throws -> GlassProgramStep {
        let kind = try word()
        let shader = try XCTUnwrap(GlassProgramShader(rawValue: try word()))
        let entry = try XCTUnwrap(GlassProgramEntry(rawValue: try word()))
        let targetKind = try word(), index = try int(), mip = try int()
        let target: GlassProgramTarget = targetKind == 0 ? .frame : targetKind == 1 ? .texture(index, mip: mip) : .image
        let action: GlassProgramAction
        if kind == 0 {
            action = .compute(x: try int(), y: try int())
        } else {
            let blend = try XCTUnwrap(GlassProgramBlend(rawValue: try word()))
            let first = try int(), count = try int(), flag = try int()
            let area = try list(4) { try $0.float() }
            action = .draw(blend: blend, first: first, count: count, area: flag == 0 ? nil : area)
        }
        let bindings: [GlassProgramBinding] = try list(try int()) { r in
            switch try r.word() {
            case 0: return .frame
            case 1: return .texture(try r.int())
            case 2: return .textureMip(try r.int(), mip: try r.int())
            case 3: return .image(try r.int())
            case 4: return .linearSampler
            case 5: return .uniform(try r.list(try r.int()) { try $0.float() })
            case 6: return .storage(try r.list(try r.int()) { try $0.float() })
            case 7: return .target
            default: throw Truncated()
            }
        }
        return GlassProgramStep(shader: shader, entry: entry, target: target, action: action, bindings: bindings)
    }

    static func program(_ bytes: [UInt8]) throws -> GlassProgram {
        var r = Reader(bytes: bytes)
        XCTAssertEqual(try r.word(), GlassProgram.magic)
        let bounds = try r.list(4) { try $0.float() }
        let textureCount = try r.int(), imageCount = try r.int(), stepCount = try r.int()
        let textures = try r.list(textureCount) { try $0.texture() }
        let images: [GlassProgramImage] = try r.list(imageCount) { r in
            let low = UInt64(try r.word()), high = UInt64(try r.word())
            let texture = try r.texture()
            let content: GlassProgramImage.Content
            if try r.word() == 0 {
                let count = try r.int()
                XCTAssertLessThanOrEqual(r.at + count, r.bytes.count)
                content = .pixels(Array(r.bytes[r.at..<r.at + count]))
                r.at += (count + 3) / 4 * 4
            } else {
                let own = try r.list(try r.int()) { try $0.texture() }
                content = .steps(textures: own, steps: try r.list(try r.int()) { try $0.step() })
            }
            return GlassProgramImage(id: low | high << 32, texture: texture, content: content)
        }
        let steps = try r.list(stepCount) { try $0.step() }
        XCTAssertEqual(r.at, bytes.count)
        return GlassProgram(bounds: bounds, textures: textures, images: images, steps: steps)
    }
}

private let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func fixture(_ name: String) throws -> [[String: Any]] {
    let url = repository.appendingPathComponent("Tests/Fixtures/glass-program-\(name).json")
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
}

private func numbers(_ v: Any?) -> [Double] { (v as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue } }
private func number(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? .nan }

private func svg(_ data: String) -> [MetalGlassPathSDF.Step] {
    var spaced = ""
    for c in data { spaced += c.isLetter ? " \(c) " : c == "," ? " " : String(c) }
    var tokens = spaced.split(separator: " ").map(String.init)[...]
    var steps: [MetalGlassPathSDF.Step] = []
    var command = "M"
    while let token = tokens.first {
        if token.first?.isLetter == true {
            command = token
            tokens = tokens.dropFirst()
            if command == "Z" { steps.append(.close) }
            continue
        }
        func at() -> [Double] {
            let v = tokens.prefix(2).compactMap(Double.init)
            tokens = tokens.dropFirst(2)
            return v
        }
        switch command {
        case "L": steps.append(.line(at()))
        case "Q": steps.append(.quad(at(), at()))
        case "C": steps.append(.cubic(at(), at(), at()))
        default:
            steps.append(.move(at()))
            command = "L"
        }
    }
    return steps
}

private func local(_ steps: [MetalGlassPathSDF.Step], _ canvas: [Double]) -> [MetalGlassPathSDF.Step] {
    func p(_ v: [Double]) -> [Double] { [v[0] - canvas[0], v[1] - canvas[1]] }
    return steps.map { step in
        switch step {
        case let .move(a): .move(p(a))
        case let .line(a): .line(p(a))
        case let .quad(a, b): .quad(p(a), p(b))
        case let .cubic(a, b, c): .cubic(p(a), p(b), p(c))
        case .close: .close
        }
    }
}

private func pathCase(_ frames: [[Double]], _ paths: [[MetalGlassPathSDF.Step]], scene: ([(frame: [Double], cornerRadius: Double)]) -> MetalGlassScene, spacing: Double, dark: Bool) throws -> GlassProgramGlass {
    let x = frames.map { $0[0] }.min() ?? 0, y = frames.map { $0[1] }.min() ?? 0
    let union = [x, y, (frames.map { $0[0] + $0[2] }.max() ?? 0) - x, (frames.map { $0[1] + $0[3] }.max() ?? 0) - y]
    var scene = scene(frames.count > 1 ? [(union, 0)] : [(frames[0], 0)])
    if frames.count > 1 {
        scene.tuneGroup(innerMinimum: frames.map { min($0[2], $0[3]) }.min() ?? 0)
    }
    let plan = try XCTUnwrap(MetalGlassPlan(scene: scene, pad: 8))
    let boxes = frames.map { [$0[0] - plan.canvas[0], $0[1] - plan.canvas[1], $0[2], $0[3]] }
    let outlines = paths.map { local($0, plan.canvas) }
    if frames.count == 1 {
        let outline = GlassProgramOutline(steps: outlines[0], box: boxes[0], rect: MetalGlassPathSDF.imageRect(box: boxes[0]))
        return GlassProgramGlass(plan: plan, shape: .path(outline, dark: dark))
    }
    let layout = MetalGlassGroupLayout(boxes: boxes, spacing: spacing, dark: dark)
    let members = boxes.indices.map { GlassProgramMember.path(GlassProgramOutline(steps: outlines[$0], box: boxes[$0], rect: layout.rects[$0])) }
    return GlassProgramGlass(plan: plan, shape: .group(members, rect: layout.rect, smoothness: spacing, clamp: layout.clamp))
}

private let blob: [MetalGlassPathSDF.Step] = [
    .move([60, 100]), .cubic([60, 40], [160, 40], [170, 90]), .quad([200, 150], [120, 150]), .line([70, 140]), .close,
]

private func plan(_ frames: [(frame: [Double], cornerRadius: Double)], dark: Bool = false, clear: Bool = false, tint: [Double]? = nil,
                  canvas: [Double] = [320, 220], spacing: Double = 8) throws -> MetalGlassPlan {
    let t = tint.map { MetalGlassTintRule.tint(color: $0, dark: dark, clear: clear, keyWindow: true) }
    var scene = MetalGlassRecipe(dark: dark, style: clear ? .clear : .regular, keyWindow: true, interacting: false, tint: t, smoothness: spacing)
        .scene(canvas: canvas, scale: 2, elements: frames, layerScale: 1)
    scene.renderOptions.targetGamma = 2.2
    return try XCTUnwrap(MetalGlassPlan(scene: scene, pad: 8))
}

private func capsule(dark: Bool = false, tint: [Double]? = nil) throws -> MetalGlassPlan {
    try plan([([60, 80, 180, 56], 28)], dark: dark, tint: tint)
}

private func pathGlass(coverage: Bool) throws -> GlassProgramGlass {
    let box = [60.0, 55, 120, 95]
    let base = try plan([(box, 0)])
    let local: [MetalGlassPathSDF.Step] = blob.map { step in
        func p(_ v: [Double]) -> [Double] { [v[0] - base.canvas[0], v[1] - base.canvas[1]] }
        switch step {
        case let .move(a): return .move(p(a))
        case let .line(a): return .line(p(a))
        case let .quad(a, b): return .quad(p(a), p(b))
        case let .cubic(a, b, c): return .cubic(p(a), p(b), p(c))
        case .close: return .close
        }
    }
    let localBox = [box[0] - base.canvas[0], box[1] - base.canvas[1], box[2], box[3]]
    var steps = local
    if coverage {
        steps = [.move([localBox[0], localBox[1]])]
        for k in 0..<3000 { steps.append(.line([localBox[0] + Double(k % 120), localBox[1] + Double((k * 7) % 95)])) }
    }
    let outline = GlassProgramOutline(steps: steps, box: localBox, rect: MetalGlassPathSDF.imageRect(box: localBox)) { w, h in
        [UInt8](repeating: 255, count: w * h)
    }
    return GlassProgramGlass(plan: base, shape: .path(outline, dark: false))
}

private func groupGlass() throws -> GlassProgramGlass {
    let boxes = [[60.0, 55, 120, 95], [190.5, 60, 70, 60]]
    var base = try plan([([60, 55, 200.5, 95], 0)], spacing: 16)
    base.root.tuneGroup(innerMinimum: 60)
    let layout = MetalGlassGroupLayout(boxes: boxes.map { [$0[0] - base.canvas[0], $0[1] - base.canvas[1], $0[2], $0[3]] }, spacing: 16, dark: false)
    let outline = GlassProgramOutline(steps: blob.map { step in
        func p(_ v: [Double]) -> [Double] { [v[0] - base.canvas[0], v[1] - base.canvas[1]] }
        switch step {
        case let .move(a): return .move(p(a))
        case let .line(a): return .line(p(a))
        case let .quad(a, b): return .quad(p(a), p(b))
        case let .cubic(a, b, c): return .cubic(p(a), p(b), p(c))
        case .close: return .close
        }
    }, box: [boxes[0][0] - base.canvas[0], boxes[0][1] - base.canvas[1], 120, 95], rect: layout.rects[0])
    let rounded = MetalGlassElement(frame: [boxes[1][0] - base.canvas[0], boxes[1][1] - base.canvas[1], 70, 60], cornerRadius: 20)
    return GlassProgramGlass(plan: base, shape: .group([.path(outline), .rounded(rounded, rect: layout.rects[1])], rect: layout.rect,
                                                       smoothness: 16, clamp: layout.clamp))
}

private func segmentedInput(lifted: Bool, p: Double, stretch: CGSize = CGSize(width: 1, height: 1), dark: Bool = false,
                            flex: Double = 1.04) -> (GlassProgramSegmented, [GlassProgramMask?]) {
    let layout = MetalGlassSegmentedLayout(labels: ["Day", "Week", "Month"], advances: [23.5, 41, 30.25], size: .large)
    let origin = CGPoint(x: 40.5, y: 30)
    let rect = layout.pillFrames[1].insetBy(dx: -6 * p, dy: -4 * p)
    var press = MetalGlassPress.State(scale: lifted ? flex : 1, glowCenter: CGPoint(x: rect.midX, y: rect.midY), glowSize: 96,
                                      glowOpacity: lifted ? 0.4 : 0, bigGlowOpacity: lifted ? 0.3 : 0, active: lifted)
    press.glowBaseSize = 90
    var state = MetalGlassSegmentedLens.State(rect: rect, p: p, lifted: lifted, selected: 1, platter: press, animating: false)
    state.lensScale = stretch
    let masks: [GlassProgramMask?] = (0..<3).map { i in
        let box = layout.labelTextBox(i)
        return GlassProgramMask(coverage: (0..<1200).map { UInt8(($0 * 7 + i * 31) % 256) }, width: 40, height: 30,
                                rect: CGRect(x: origin.x + box.minX - 1, y: origin.y + box.minY - 1, width: 20, height: 15))
    }
    return (GlassProgramSegmented(layout: layout, state: state, dark: dark, key: true, origin: origin), masks)
}

private func build(_ glass: GlassProgramGlass, window: Bool = false) throws -> GlassProgram {
    let b = GlassProgramBuilder(frame: window ? .window(glass.plan.rootPixels) : .crop(glass.plan))
    XCTAssertTrue(b.glass(glass))
    return try XCTUnwrap(b.finish())
}

private func segmentedProgram(_ input: (GlassProgramSegmented, [GlassProgramMask?]), window: Bool = false) throws -> (GlassProgram, [Int]) {
    let plan = try XCTUnwrap(input.0.plan(canvas: [320, 100], scale: 2, gamma: 2.2)).plan
    let b = GlassProgramBuilder(frame: window ? .window(plan.rootPixels) : .crop(plan))
    XCTAssertTrue(b.segmented(input.0, plan: plan, labels: input.1))
    return (try XCTUnwrap(b.finish()), plan.originPixels)
}

private func lensProgram(window: Bool = false) throws -> (GlassProgram, [Int]) {
    let rect = CGRect(x: 100, y: 60, width: 44, height: 28)
    let plan = try XCTUnwrap(GlassProgramBuilder.lensPlan(rect: rect, canvas: [320, 220], scale: 2))
    let b = GlassProgramBuilder(frame: window ? .window(plan.rootPixels) : .crop(plan))
    XCTAssertTrue(b.lens(rect: rect, canvas: [320, 220], scale: 2, progress: 0.5, dark: false, plan: plan))
    return (try XCTUnwrap(b.finish()), plan.originPixels)
}

private func samples() throws -> [(String, GlassProgram)] {
    let regular = try capsule()
    var opaque = regular
    opaque.root.foreground = .contentLensing
    let lensed = GlassProgramGlass(plan: opaque, content: GlassProgramContent(rgba: [UInt8](repeating: 128, count: 64 * 64 * 4), width: 64, height: 64,
                                                                               rect: [4, 4, 32, 32]))
    var press = MetalGlassPress.State(scale: 1.03, glowCenter: CGPoint(x: 40, y: 20), glowSize: 96, glowOpacity: 0.4, bigGlowOpacity: 0.3, active: true)
    press.glowBaseSize = 90
    let pressed = GlassProgramGlass(plan: regular, press: [GlassProgramPress(state: press, frame: CGRect(x: 60, y: 80, width: 180, height: 56),
                                                                             radius: 28, dark: false)])
    return [
        ("capsule", try build(GlassProgramGlass(plan: regular))),
        ("tinted-rim", try build(GlassProgramGlass(plan: try capsule(dark: true, tint: [1, 0.2, 0.4, 0.8])))),
        ("group-opacity", try build(GlassProgramGlass(plan: regular, opacity: 0.5))),
        ("lensed", try build(lensed)),
        ("pressed", try build(pressed)),
        ("path", try build(pathGlass(coverage: false))),
        ("path-flood", try build(pathGlass(coverage: true))),
        ("group-mixed", try build(groupGlass())),
        ("segmented-pressed", try segmentedProgram(segmentedInput(lifted: true, p: 0.6)).0),
        ("segmented-stretched", try segmentedProgram(segmentedInput(lifted: true, p: 1, stretch: CGSize(width: 1.08, height: 0.94), dark: true)).0),
        ("lens", try lensProgram().0),
    ]
}

private func pipelines(_ program: GlassProgram) -> Set<String> {
    var out: Set<String> = []
    func add(_ steps: [GlassProgramStep], _ textures: [GlassProgramTexture]) {
        for step in steps {
            guard case let .draw(blend, _, _, _) = step.action else {
                out.insert("\(step.shader) \(step.entry)")
                continue
            }
            var format = "frame"
            if case let .texture(i, _) = step.target { format = "\(textures[i].format)" }
            out.insert("\(step.shader) \(step.entry) \(blend) \(format)")
        }
    }
    add(program.steps, program.textures)
    for image in program.images {
        if case let .steps(textures, steps) = image.content { add(steps, textures) }
    }
    return out
}

private let warmed = pipelines(GlassProgramWarmup.program())

final class GlassProgramTests: XCTestCase {
    func testWarmUpCoversEveryPipelineOfRealGlass() throws {
        var programs = try samples()
        for dark in [false, true] {
            let tinted = try capsule(dark: dark, tint: [0.2, 0.5, 1, 0.7])
            programs.append(("opacity-\(dark)", try build(GlassProgramGlass(plan: tinted, opacity: 0.5))))
            programs.append(("window-opacity-\(dark)", try build(GlassProgramGlass(plan: tinted, opacity: 0.5), window: true)))
            var path = try pathGlass(coverage: false)
            path.opacity = 0.5
            programs.append(("path-opacity-\(dark)", try build(path)))
            for (lifted, p) in [(false, 0.0), (true, 0.3), (true, 1)] {
                programs.append(("segmented-\(dark)-\(p)", try segmentedProgram(segmentedInput(lifted: lifted, p: p, dark: dark)).0))
            }
        }
        var real: Set<String> = []
        for (name, program) in programs {
            XCTAssertEqual(pipelines(program).subtracting(warmed), [], name)
            real.formUnion(pipelines(program))
        }
        print("warm-up pipelines: \(warmed.count), used by \(programs.count) real programs: \(real.count)")
        print("warmed and not used by them: \(warmed.subtracting(real).sorted())")
        XCTAssertEqual(Set(GlassProgramWarmup.program().steps.map(\.entry)), Set(GlassProgramEntry.allCases))
    }

    func testTheWarmUpProgramIsValid() throws {
        let program = GlassProgramWarmup.program()
        let bytes = try XCTUnwrap(program.encoded())
        XCTAssertEqual(try Reader.program(bytes), program)
        if let folder = ProcessInfo.processInfo.environment["GLASS_PROGRAM_DUMP"] {
            try Data(bytes).write(to: URL(fileURLWithPath: folder).appendingPathComponent("warm-up.bin"))
        }
    }

    func testBytesRoundTripThroughADecoder() throws {
        for (name, program) in try samples() {
            let bytes = try XCTUnwrap(program.encoded(), name)
            XCTAssertEqual(bytes.count, program.byteCount, name)
            XCTAssertEqual(try Reader.program(bytes), program, name)
            XCTAssertEqual(Set(program.images.map(\.id)).count, program.images.count, name)
        }
        if let folder = ProcessInfo.processInfo.environment["GLASS_PROGRAM_DUMP"] {
            for (name, program) in try samples() {
                try Data(try XCTUnwrap(program.encoded())).write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".bin"))
            }
        }
    }

    func testBuildingTwiceGivesTheSameBytes() throws {
        for (a, b) in zip(try samples(), try samples()) { XCTAssertEqual(a.1.encoded(), b.1.encoded(), a.0) }
    }

    func testTheShaderTableMatchesTheSharedTextFile() throws {
        let text = try String(contentsOf: repository.appendingPathComponent("Devkit/gpui/src/glass/table.txt"), encoding: .utf8)
        func tableRows(_ source: String) -> [[String]] {
            source.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }.map { $0.split(separator: " ").map(String.init) }
        }
        let rows = tableRows(text)
        let lf = text.replacingOccurrences(of: "\r\n", with: "\n")
        XCTAssertEqual(tableRows(lf), tableRows(lf.replacingOccurrences(of: "\n", with: "\r\n")))
        XCTAssertEqual(Set(rows.compactMap { UInt32($0[0]) }), Set(GlassProgramShader.allCases.map(\.rawValue)))
        XCTAssertEqual(Set(rows.compactMap { UInt32($0[1]) }), Set(GlassProgramEntry.allCases.map(\.rawValue)))
        for row in rows {
            let entry = try XCTUnwrap(UInt32(row[1]).flatMap(GlassProgramEntry.init(rawValue:)))
            XCTAssertEqual(row[4], entry.name)
            XCTAssertNotNil(UInt32(row[0]).flatMap(GlassProgramShader.init(rawValue:)))
            var source = ""
            for file in row[5].split(separator: "+") {
                source += try String(contentsOf: repository.appendingPathComponent("Devkit/gpui/src/glass/\(file)"), encoding: .utf8)
            }
            XCTAssertTrue(source.contains("fn \(entry.name)("), entry.name)
        }
        for (name, program) in try samples() {
            let inner = program.images.flatMap { image -> [GlassProgramStep] in
                if case let .steps(_, steps) = image.content { return steps }
                return []
            }
            for step in program.steps + inner {
                XCTAssertTrue(rows.contains { UInt32($0[0]) == step.shader.rawValue && UInt32($0[1]) == step.entry.rawValue }, "\(name) \(step.entry.name)")
                if step.shader == .controls { XCTAssertEqual(step.bindings.count, 9, name) }
                if step.shader == .body || step.shader == .overlay { XCTAssertEqual(step.bindings.count, 6, name) }
            }
        }
    }

    func testBoundsAreChecked() throws {
        let good = try build(GlassProgramGlass(plan: try capsule()))
        func rejected(_ change: (inout GlassProgram) -> Void, _ line: UInt = #line) {
            var p = good
            change(&p)
            XCTAssertNil(p.encoded(), line: line)
        }
        rejected { $0.textures[0].width = 16385 }
        rejected { $0.textures[0].height = 0 }
        rejected { $0.textures[0].mips = 16 }
        rejected { $0.textures += [GlassProgramTexture](repeating: $0.textures[0], count: 64) }
        rejected { $0.steps += [GlassProgramStep](repeating: $0.steps[0], count: 256) }
        rejected { $0.steps[0].bindings[0] = .texture(64) }
        rejected { $0.steps[0].bindings[0] = .image($0.images.count) }
        rejected { $0.steps[0].bindings[0] = .textureMip(0, mip: 9) }
        rejected { $0.steps[0].target = .image }
        rejected { $0.bounds[0] = .nan }
        rejected { $0.images[0].content = .pixels([0]) }
        XCTAssertNil(GlassProgramBuilder(frame: GlassProgramFrame(originPixels: [0, 0], size: [10, 10])).finish())
    }

    func testAPathWithoutCoverageForItsFloodIsRefused() throws {
        var glass = try pathGlass(coverage: true)
        guard case var .path(outline, dark) = glass.shape else { return XCTFail() }
        outline.coverage = nil
        glass.shape = .path(outline, dark: dark)
        let b = GlassProgramBuilder(frame: .crop(glass.plan))
        XCTAssertFalse(b.glass(glass))
        XCTAssertNil(b.finish())
    }

    func testSixteenPathsStayInsideTheLimits() throws {
        let base = try plan([([10, 10, 300, 200], 0)], spacing: 16)
        let members = (0..<16).map { k -> GlassProgramMember in
            let box = [Double(10 + (k % 4) * 60), Double(10 + (k / 4) * 45), 40, 30]
            let steps: [MetalGlassPathSDF.Step] = [.move([box[0], box[1]]), .line([box[0] + 40, box[1]]), .line([box[0] + Double(k), box[1] + 30]), .close]
            return .path(GlassProgramOutline(steps: steps, box: box, rect: box))
        }
        let program = try build(GlassProgramGlass(plan: base, shape: .group(members, rect: [10, 10, 220, 165], smoothness: 16, clamp: 20)))
        XCTAssertNotNil(program.encoded())
    }

    func testACropAndAWholeWindowDifferOnlyByTheOrigin() throws {
        let regular = try capsule()
        var pairs: [(GlassProgram, GlassProgram, [Int])] = [
            (try build(GlassProgramGlass(plan: regular)), try build(GlassProgramGlass(plan: regular), window: true), regular.originPixels),
        ]
        let lifted = segmentedInput(lifted: true, p: 0.6)
        let crop = try segmentedProgram(lifted), whole = try segmentedProgram(lifted, window: true)
        pairs.append((crop.0, whole.0, crop.1))
        pairs.append((try lensProgram().0, try lensProgram(window: true).0, try lensProgram().1))
        for (crop, whole, origin) in pairs {
            XCTAssertNotEqual(origin, [0, 0])
            XCTAssertEqual(crop.steps.map(\.entry), whole.steps.map(\.entry))
            for (a, b) in zip(crop.steps, whole.steps) {
                if case let .draw(_, _, _, area?) = a.action, case let .draw(_, _, _, other?) = b.action, a.target == .frame {
                    XCTAssertLessThanOrEqual(abs(other[0] - area[0] - Float(origin[0])), 1, a.entry.name)
                    XCTAssertLessThanOrEqual(abs(other[1] - area[1] - Float(origin[1])), 1, a.entry.name)
                }
                for (slot, pair) in zip(a.bindings, b.bindings).enumerated() {
                    guard case let .uniform(u) = pair.0, case let .uniform(v) = pair.1 else { continue }
                    var allowed: Set<Int> = []
                    if a.shader == .pyramid8 || a.shader == .pyramid16 { if a.entry == .capture { allowed = [9, 10] } }
                    if u.count == 332 { allowed = [134, 135] }
                    if u.count == 52 { allowed = [22, 23] }
                    if u.count == 84 { allowed = [76, 77, 78, 79, 80, 81] }
                    for i in u.indices where u[i] != v[i] { XCTAssertTrue(allowed.contains(i), "\(a.entry.name) binding \(slot) slot \(i): \(u[i]) \(v[i])") }
                }
            }
        }
    }

    func testTheMetalShaderKeepsTheGlowTablesItHad() {
        XCTAssertEqual(MetalGlassGlowTables.noise.count, 1024)
        XCTAssertEqual(MetalGlassGlowTables.shadowTexels.count, 21780)
        XCTAssertEqual(MetalGlassGlowTables.noise.prefix(8), [74, 170, 167, 178, 128, 128, 147, 117])
        XCTAssertEqual(MetalGlassGlowTables.shadows.map { $0.offset + $0.side * $0.side }.max(), 21780)
    }
}

private struct RustStep {
    var entry: String
    var bindings: [Any]
    var area: [Double]?
    var target: String
    var blend: Int?
    var workgroups: [Int]

    init(_ v: Any) {
        let d = v as? [String: Any] ?? [:]
        entry = d["entry"] as? String ?? ""
        bindings = d["bindings"] as? [Any] ?? []
        area = d["area"].flatMap { $0 is NSNull ? nil : numbers($0) }
        if let pair = d["target"] as? [Any] { target = "texture \(numbers(pair).map { Int($0) })" } else { target = d["target"] as? String ?? "" }
        blend = (d["blend"] as? NSNumber)?.intValue
        workgroups = numbers(d["workgroups"]).map { Int($0) }
    }

    func image(_ slot: Int) -> [String: Any]? { (bindings[slot] as? [String: Any])?["image"] as? [String: Any] }

    func kind(_ slot: Int) -> String {
        if let name = bindings[slot] as? String { return name }
        let d = bindings[slot] as? [String: Any] ?? [:]
        if let t = d["texture"] as? NSNumber { return d["mip"].map { "texture \(t) mip \(number($0))" } ?? "texture \(t)" }
        return d.keys.first ?? ""
    }

    func values(_ slot: Int, _ kind: String = "uniform") -> [Float]? {
        guard slot < bindings.count, let d = (bindings[slot] as? [String: Any])?[kind] as? [String: Any] else { return nil }
        let v = (d["values"] as? [Any] ?? []).map { ($0 as? NSNumber)?.floatValue ?? .infinity }
        return v + [Float](repeating: 0, count: Int(number(d["count"])) - v.count)
    }
}

private let close: (Float, Float) -> Bool = { $1.isInfinite ? abs($0) >= 1e30 : abs($0 - $1) <= max(1, abs($1)) * 2e-6 }

private func kind(_ b: GlassProgramBinding) -> String {
    switch b {
    case .frame: "frame"
    case let .texture(i): "texture \(i)"
    case let .textureMip(i, mip): "texture \(i) mip \(Double(mip))"
    case .image: "image"
    case .linearSampler: "sampler"
    case .uniform: "uniform"
    case .storage: "storage"
    case .target: "target"
    }
}

private func target(_ t: GlassProgramTarget) -> String {
    switch t {
    case .frame: "frame"
    case let .texture(i, mip): "texture \([i, mip])"
    case .image: "image"
    }
}

private func differences(_ mine: [Float], _ theirs: [Float], ignoring: Set<Int> = []) -> [String] {
    (0..<min(mine.count, theirs.count)).filter { !ignoring.contains($0) && !close(mine[$0], theirs[$0]) }.map { "\($0): \(mine[$0]) \(theirs[$0])" }
}

private func flattened(_ image: GlassProgramImage, _ program: GlassProgram) -> [GlassProgramStep] {
    guard case let .steps(_, steps) = image.content else { return [] }
    return steps.flatMap { step in
        step.bindings.flatMap { binding -> [GlassProgramStep] in
            if case let .image(i) = binding { return flattened(program.images[i], program) }
            return []
        } + [step]
    }
}

private func compareField(_ mine: GlassProgramImage, _ theirs: [String: Any], _ program: GlassProgram, _ label: String) -> [String] {
    var found: [String] = []
    let texture = numbers(theirs["texture"])
    let size = [Double(mine.texture.width), Double(mine.texture.height), Double(mine.texture.format.rawValue), Double(mine.texture.mips)]
    if size != texture { found.append("\(label) size \(size) \(texture)") }
    let steps = flattened(mine, program)
    let rust = (theirs["steps"] as? [Any] ?? []).map(RustStep.init)
    guard steps.map(\.entry.name) == rust.map(\.entry) else { return found + ["\(label) entries \(steps.map(\.entry.name)) \(rust.map(\.entry))"] }
    for (index, (step, other)) in zip(steps, rust).enumerated() {
        let at = "\(label) \(index) \(step.entry.name)"
        if case let .compute(x, y) = step.action, [x, y] != Array(other.workgroups.prefix(2)) { found.append("\(at) workgroups \([x, y]) \(other.workgroups)") }
        for (slot, binding) in step.bindings.enumerated() {
            if case var .uniform(v) = binding, var w = other.values(slot), step.entry != .borderCS {
                if step.entry == .unionCS, case let .image(part) = step.bindings[3] {
                    w[1] = Float(mine.texture.height - program.images[part].texture.height - 2) - w[1]
                }
                let different = differences(v, w)
                if v.count != w.count || !different.isEmpty { found.append("\(at) uniform \(v.count) \(w.count) \(different.prefix(8))") }
            }
            if case let .storage(v) = binding, let w = other.values(slot, "storage") {
                if v.count != w.count { found.append("\(at) storage holds \(v.count), not \(w.count)") }
                let rows = min(v.count, w.count) > 5 ? v[5] + w[5] : 0
                for (i, (a, b)) in zip(v, w).enumerated() {
                    let expected: Float = i < 4 || i % 2 == 0 || (a == 0 && b == 0) ? b : rows - b
                    if abs(a - expected) > 1e-3 {
                        found.append("\(at) storage \(i): \(a) \(b) in \(rows) rows")
                        break
                    }
                }
            }
        }
    }
    return found
}

private let zeroedByRust: Set<Int> = [46, 47, 63, 64, 65, 66, 67, 68, 71, 72, 73, 74, 75]

private func compare(_ program: GlassProgram, _ effect: Any?, plan: MetalGlassPlan, _ label: String) {
    let crop = [Double(plan.originPixels[0]), Double(plan.originPixels[1]), Double(plan.originPixels[0] + plan.width), Double(plan.originPixels[1] + plan.height)]
    let effect = effect as? [String: Any] ?? [:]
    let theirs = (effect["steps"] as? [Any] ?? []).map(RustStep.init)
    XCTAssertEqual(program.steps.map(\.entry.name), theirs.map(\.entry), label)
    guard program.steps.count == theirs.count else { return }
    let textures = (effect["textures"] as? [Any] ?? []).map { numbers($0) }
    let sizes = program.textures.map { [Double($0.width), Double($0.height), Double($0.format.rawValue), Double($0.mips)] }
    XCTAssertEqual(sizes.count, textures.count, label)
    for (i, (mine, other)) in zip(sizes, textures).enumerated() where mine != other {
        XCTAssertEqual(Array(mine[2...]), Array(other[2...]), "\(label) texture \(i)")
        XCTAssertLessThanOrEqual(mine[0], other[0] + 2, "\(label) texture \(i): \(mine) \(other)")
        XCTAssertLessThanOrEqual(mine[1], other[1] + 2, "\(label) texture \(i): \(mine) \(other)")
    }
    for (index, (step, rust)) in zip(program.steps, theirs).enumerated() {
        let at = "\(label) step \(index) \(step.entry.name)"
        if case let .draw(_, _, _, area?) = step.action, step.target == .frame, let other = rust.area, step.shader != .opacity {
            XCTAssertLessThanOrEqual(Double(area[0]), max(crop[0], other[0].rounded(.down)) + 1, at)
            XCTAssertLessThanOrEqual(Double(area[1]), max(crop[1], other[1].rounded(.down)) + 1, at)
            XCTAssertGreaterThanOrEqual(Double(area[0] + area[2]), min(crop[2], other[2].rounded(.up)) - 1, at)
            XCTAssertGreaterThanOrEqual(Double(area[1] + area[3]), min(crop[3], other[3].rounded(.up)) - 1, at)
        }
        XCTAssertEqual(target(step.target), rust.target, at)
        if case let .draw(blend, _, _, _) = step.action { XCTAssertEqual(Int(blend.rawValue), rust.blend, at) }
        XCTAssertGreaterThanOrEqual(step.bindings.count, rust.bindings.count, at)
        for (slot, binding) in step.bindings.prefix(rust.bindings.count).enumerated() where !(step.shader == .controls && slot == 7) {
            XCTAssertEqual(kind(binding), rust.kind(slot), "\(at) binding \(slot)")
        }
        for (slot, binding) in step.bindings.enumerated() {
            guard case let .uniform(mine) = binding, let other = rust.values(slot) else { continue }
            var ignored: Set<Int> = []
            if mine.count == 332 { ignored = [134, 135] }
            if mine.count == 84 { ignored = step.entry == .vibrantFrag ? zeroedByRust : [72, 73, 74, 75] }
            if mine.count == 52 && step.entry == .foregroundFrag { ignored = [18, 19, 20, 21, 22, 23] }
            let found = differences(Array(mine.prefix(other.count)), other, ignoring: ignored)
            XCTAssertTrue(found.isEmpty, "\(at) binding \(slot): \(found.prefix(6))")
        }
    }
}

extension GlassProgramTests {
    func testThePortingCasesMatchTheRustEffects() throws {
        let cases = try fixture("cases")
        XCTAssertEqual(cases.count, 25)
        for c in cases {
            let id = c["id"] as? String ?? ""
            let input = c["input"] as? [String: Any] ?? [:]
            let shapes = input["shapes"] as? [[String: Any]] ?? []
            let dark = input["appearance"] as? String == "dark", clear = input["style"] as? String == "clear"
            let key = (input["keyWindow"] as? NSNumber)?.boolValue ?? true
            let color = numbers(input["tint"])
            let tint = color.isEmpty ? nil : MetalGlassTintRule.tint(color: color, dark: dark, clear: clear, keyWindow: key)
            let spacing = input["spacing"] == nil ? 8 : number(input["spacing"])
            let canvas = numbers(input["canvas"]), scale = input["scale"] == nil ? 2 : number(input["scale"])
            func scene(_ frames: [(frame: [Double], cornerRadius: Double)]) -> MetalGlassScene {
                var scene = MetalGlassRecipe(dark: dark, style: clear ? .clear : .regular, keyWindow: key, interacting: false, tint: tint, smoothness: spacing)
                    .scene(canvas: canvas, scale: scale, elements: frames, layerScale: 1)
                scene.renderOptions.targetGamma = input["targetGamma"] == nil ? 2.2 : number(input["targetGamma"])
                return scene
            }
            let paths = shapes.compactMap { $0["path"] as? String }.map(svg)
            let glass: GlassProgramGlass
            if paths.isEmpty {
                glass = GlassProgramGlass(plan: try XCTUnwrap(MetalGlassPlan(scene: scene(shapes.map { (numbers($0["frame"]), $0["cornerRadius"] == nil ? 0 : number($0["cornerRadius"])) }), pad: 8), id))
            } else {
                glass = try pathCase(shapes.map { numbers($0["frame"]) }, paths, scene: scene, spacing: spacing, dark: dark)
            }
            let program = try build(glass, window: true)
            XCTAssertEqual(pipelines(program).subtracting(warmed), [], id)
            compare(program, c["effect"], plan: glass.plan, id)
            guard !paths.isEmpty else { continue }
            let field = program.steps.first { $0.shader == .body }.flatMap { step -> GlassProgramImage? in
                if case let .image(i) = step.bindings[4] { return program.images[i] }
                return nil
            }
            let other = (((c["effect"] as? [String: Any])?["steps"] as? [Any] ?? []).map(RustStep.init).first { $0.entry == "glass_frag" })?.image(4)
            let found = compareField(try XCTUnwrap(field, id), try XCTUnwrap(other, id), program, id)
            XCTAssertEqual(found, [], id)
        }
    }

    func testTheSegmentedControlMatchesTheRustEffects() throws {
        let cases = try fixture("segmented")
        XCTAssertEqual(cases.count, 4)
        for c in cases {
            let id = c["id"] as? String ?? ""
            let layout = MetalGlassSegmentedLayout(labels: ["Day", "Week", "Month"], advances: numbers(c["advances"]), size: .large)
            let origin = numbers(c["origin"]), canvas = numbers(c["canvas"]), scale = number(c["scale"])
            let r = numbers(c["rect"]), stretch = numbers(c["stretch"])
            let rect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
            var press = MetalGlassPress.State(scale: number(c["flex"]), glowCenter: CGPoint(x: rect.midX, y: rect.midY), glowSize: 96,
                                              glowOpacity: number(c["glow"]), bigGlowOpacity: number(c["bigGlow"]), active: false)
            press.glowBaseSize = 90
            var state = MetalGlassSegmentedLens.State(rect: rect, p: number(c["p"]), lifted: (c["lifted"] as? NSNumber)?.boolValue ?? false,
                                                      selected: 1, platter: press, animating: false)
            state.lensScale = CGSize(width: stretch[0], height: stretch[1])
            let input = GlassProgramSegmented(layout: layout, state: state, dark: (c["dark"] as? NSNumber)?.boolValue ?? false, key: true,
                                              origin: CGPoint(x: origin[0], y: origin[1]))
            let masks: [GlassProgramMask?] = (c["masks"] as? [Any] ?? []).enumerated().map { i, v in
                let m = numbers(v)
                return GlassProgramMask(coverage: (0..<1200).map { UInt8(($0 * 7 + i * 31) % 256) }, width: 40, height: 30,
                                        rect: CGRect(x: m[0], y: m[1], width: m[2], height: m[3]))
            }
            let plan = try XCTUnwrap(input.plan(canvas: canvas, scale: scale, gamma: 2.2), id).plan
            let b = GlassProgramBuilder(frame: .window(plan.rootPixels))
            XCTAssertTrue(b.segmented(input, plan: plan, labels: masks), id)
            let program = try XCTUnwrap(b.finish(), id)
            XCTAssertEqual(pipelines(program).subtracting(warmed), [], id)
            compare(program, c["effect"], plan: plan, id)
        }
    }

    func testPathFieldsRunTheRustPasses() throws {
        for c in try fixture("fields") {
            let id = c["id"] as? String ?? ""
            let glass = id == "path" ? try pathGlass(coverage: false) : try groupGlass()
            let program = try build(glass, window: true)
            func entries(_ image: GlassProgramImage) -> [String] {
                guard case let .steps(_, steps) = image.content else { return [] }
                return steps.flatMap { step -> [String] in
                    let parts = step.bindings.compactMap { b -> [String]? in
                        if case let .image(i) = b { return entries(program.images[i]) }
                        return nil
                    }
                    return parts.flatMap { $0 } + [step.entry.name]
                }
            }
            let field = try XCTUnwrap(program.steps.first { $0.shader == .body }.flatMap { step -> GlassProgramImage? in
                if case let .image(i) = step.bindings[4] { return program.images[i] }
                return nil
            })
            let image = c["image"] as? [String: Any] ?? [:]
            let theirs = (image["steps"] as? [Any] ?? []).map { RustStep($0).entry }
            XCTAssertEqual(entries(field), theirs, id)
        }
    }
}
