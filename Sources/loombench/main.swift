import AppKit
import SwiftUI
import LoomCore
import LoomCompiler
import LoomUI
import LoomBenchSupport

let args = CommandLine.arguments
if args.count >= 2, args[1] == "animation" {
    do {
        try animationBench(Array(args.dropFirst(2)))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
        exit(1)
    }
}

if let reason = LoomBenchCounters.unavailableReason { FileHandle.standardError.write(Data("instruction counts read 0: \(reason)\n".utf8)) }

struct Sample {
    var cpu: Double
    var gpu: UInt64
    var interrupts: UInt64
    var idleWakeups: UInt64
    var footprint: UInt64

    static func now() -> Sample {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000 + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
        let power = LoomBenchCounters.power()
        return Sample(cpu: cpu, gpu: power.gpu, interrupts: power.interrupts, idleWakeups: power.idleWakeups, footprint: LoomBenchCounters.footprint())
    }
}

enum Frames {
    static var count = 0
}

@available(macOS 14.0, *)
struct WaveCard: View {
    let animated: Bool
    let library: ShaderLibrary
    let start = Date()

    var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Premium Features").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            Text("Wave shader over text and a gradient").font(.system(size: 13)).foregroundStyle(.white)
            RoundedRectangle(cornerRadius: 6).fill(LinearGradient(colors: [.yellow, .red], startPoint: .leading, endPoint: .trailing)).frame(height: 24)
        }
        .padding(16)
        .frame(width: 320, height: 120, alignment: .topLeading)
        .background(Color.blue)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    func shaded(_ time: Double) -> some View {
        card.layerEffect(library.loom_bench_wave(.float(4), .float(40), .float(2), .float(time)), maxSampleOffset: CGSize(width: 0, height: 4))
    }

    var body: some View {
        if animated {
            TimelineView(.animation) { ctx in
                let t = ctx.date.timeIntervalSince(start)
                let _ = { Frames.count += 1 }()
                shaded(t)
            }
        } else {
            shaded(0)
        }
    }
}

let loomSource = """
VStack(spacing: 8, alignment: .leading) {
    Text("Premium Features").font(size: 17, weight: "semibold").foreground("white")
    Text("Wave shader over text and a gradient").foreground("white")
    Rect().frame(height: 24).cornerRadius(6).gradient(colors: ["yellow", "red"], angle: 0)
}.padding(16).frame(width: 320, height: 120).background("blue").cornerRadius(14).clip().shader("wave", 4, 40, 2, animated: ANIMATED)
"""

func measure(engine: String, animated: Bool, count: Int) {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    LoomShaders.ignoresVisibility = true
    let size = NSSize(width: 340, height: CGFloat(count) * 130 + 10)
    let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let before = Sample.now()
    if engine == "loom" {
        let body = (0..<count).map { _ in loomSource.replacingOccurrences(of: "ANIMATED", with: animated ? "true" : "false") }.joined(separator: "\n")
        let doc = try! LoomCompiler.compile("VStack(spacing: 10) {\n\(body)\n}.padding(10)")
        let view = LoomView(document: doc, theme: .light, frame: NSRect(origin: .zero, size: size))
        window.contentView = view
        view.updateNow()
    } else if #available(macOS 14.0, *) {
        let bundle = Bundle(url: Bundle.main.bundleURL.appendingPathComponent("Loom_loombench.bundle")) ?? .main
        guard let url = bundle.url(forResource: "default", withExtension: "metallib") else {
            FileHandle.standardError.write(Data("loombench: the SwiftUI Metal library is missing\n".utf8))
            exit(1)
        }
        let library = ShaderLibrary(url: url)
        let root = VStack(spacing: 10) { ForEach(0..<count, id: \.self) { _ in WaveCard(animated: animated, library: library) } }.padding(10)
        window.contentView = NSHostingView(rootView: root)
    }
    window.orderFrontRegardless()
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        let a = Sample.now()
        let framesA = engine == "loom" ? LoomShaders.drawCount : Frames.count
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            let b = Sample.now()
            let frames = (engine == "loom" ? LoomShaders.drawCount : Frames.count) - framesA
            let cpu = b.cpu - a.cpu
            let gpuMs = Double(b.gpu - a.gpu) / 1_000_000
            let perFrame = frames > 0 ? String(format: "%.3f ms cpu, %.3f ms gpu", cpu / Double(frames), gpuMs / Double(frames)) : "-"
            print(String(format: "%@ %@ x%d: 5 s: frames %d (%@ per frame), cpu %.1f ms, gpu %.1f ms, interrupt wakeups %llu, idle wakeups %llu, footprint +%.1f MB", engine, animated ? "animated" : "static", count, frames, perFrame, cpu, gpuMs, b.interrupts - a.interrupts, b.idleWakeups - a.idleWakeups, Double(Int64(b.footprint) - Int64(before.footprint)) / 1_048_576))
            exit(0)
        }
    }
    app.run()
}

func capture(_ window: NSWindow) -> CGImage? {
    guard let id = UInt32(exactly: window.windowNumber) else { return nil }
    return LoomModalMorph.capture(.null, window: id)
}

func pixels(_ image: CGImage) -> [UInt8] {
    var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let ctx = CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return data
}

let paritySource = """
VStack(spacing: 12, alignment: .leading) {
    Text("Plain text on the background").foreground("secondary")SHADE
    Text("Opaque text on the background")SHADE
    Text("Gray text").foreground("#888888")SHADE
    Text("Premium").padding(8).background("accent").foreground("white").cornerRadius(8)SHADE
    Rect().frame(width: 120, height: 40).cornerRadius(10).gradient(colors: ["accent", "purple"], angle: 0)SHADE
    VStack(spacing: 4, alignment: .leading) { Text("Card title").font(size: 15, weight: "semibold"); Text("Card subtitle").foreground("secondary") }.padding(12).background("card").cornerRadius(14)SHADE
}.padding(16).background("background").fillHeight()
"""

func parity(output: String?) {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let size = NSSize(width: 320, height: 260)
    var windows: [NSWindow] = []
    for (i, shade) in ["", ".shader(\"identity\")"].enumerated() {
        let window = NSWindow(contentRect: NSRect(x: -12000 + CGFloat(i) * 1000, y: -12000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let doc = try! LoomCompiler.compile(paritySource.replacingOccurrences(of: "SHADE", with: shade))
        let view = LoomView(document: doc, theme: .light, frame: NSRect(origin: .zero, size: size))
        window.contentView = view
        view.updateNow()
        window.orderFrontRegardless()
        windows.append(window)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
        guard let a = capture(windows[0]), let b = capture(windows[1]) else { print("capture failed"); exit(1) }
        if let dir = output {
            for (img, name) in [(a, "plain"), (b, "shaded")] {
                try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
            }
        }
        let pa = pixels(a), pb = pixels(b)
        var differ = 0, maxDelta = 0
        for i in stride(from: 0, to: min(pa.count, pb.count), by: 4) {
            let d = (0..<3).map { abs(Int(pa[i + $0]) - Int(pb[i + $0])) }.max()!
            maxDelta = max(maxDelta, d)
            if d > 2 { differ += 1 }
        }
        print("identity parity: pixels \(a.width * a.height), differing (delta > 2) \(differ), max delta \(maxDelta)")
        exit(0)
    }
    app.run()
}

let hitSettings = """
ScrollView {
    VStack(spacing: 0) {
        for i in range(140) {
            HStack(spacing: 8) {
                Rect().frame(width: 28, height: 28).fill(.accent).cornerRadius(6)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Title \\(i)")
                    Text("Subtitle").font(size: 11)
                }
                Spacer()
                ZStack(alignment: .topTrailing) {
                    Text("Value")
                    BADGE
                }
            }.padding(h: 16, v: 8).hoverColor(.separator).onTap {}
        }
    }
}
"""

let hitChat = """
ScrollView(anchor: .bottom) {
    List(spacing: 0) {
        for i in range(600) {
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Message \\(i) with some text in it").padding(8).background(.surface).cornerRadius(12).onTap {}
                        HStack(spacing: 4) {
                            for r in range(3) {
                                Rect().frame(width: 40, height: 22).cornerRadius(11).fill(.accent)OFFSET.onTap {}.tooltip("r")
                            }
                        }
                    }.padding(h: 12, v: 4)
                }.frame(height: 76).fillWidth()
            }.frame(height: 76).fillWidth().onHover {}
        }
    }
}.fillWidth().fillHeight()
"""

let hitCards = """
ScrollView(anchor: .bottom) {
    List(spacing: 0) {
        for i in range(400) {
            ZStack(alignment: .topLeading) {
                for g in range(4) {
                    ZStack(alignment: .topLeading) {
                        Rect().frame(width: 120, height: 30).fill(.accent).offset(x: 6, y: 6)
                        Rect().background("clear").frame(width: 120, height: 30).offset(x: 6, y: 6).onTap {}
                        Rect().background("clear").hoverColor(.separator).tooltip("t").frame(width: 40, height: 20).offset(x: 80, y: 40)
                    }.frame(width: 140, height: 70).offset(x: 20 + g * 100, y: 4)
                }
            }.frame(height: 80).fillWidth()
        }
    }
}.fillWidth().fillHeight()
"""

func hitBench() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let size = NSSize(width: 480, height: 640)
    let documents = [
        ("settings", hitSettings.replacingOccurrences(of: "BADGE", with: "Circle().frame(width: 6, height: 6).fill(.red)")),
        ("settings-offset-badge", hitSettings.replacingOccurrences(of: "BADGE", with: "Circle().frame(width: 6, height: 6).fill(.red).offset(x: 3, y: -3)")),
        ("chat", hitChat.replacingOccurrences(of: "OFFSET", with: "")),
        ("chat-offset-pills", hitChat.replacingOccurrences(of: "OFFSET", with: ".offset(x: 0, y: 2)")),
        ("cards", hitCards),
    ]
    for (name, source) in documents {
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = LoomView(document: try! LoomCompiler.compile(source), theme: .light, frame: NSRect(origin: .zero, size: size))
        window.contentView = view
        view.updateNow()
        var moves: [NSEvent] = []
        var points: [CGPoint] = []
        for y in stride(from: CGFloat(3), to: size.height, by: 16) {
            for x in stride(from: CGFloat(5), to: size.width, by: 19) {
                points.append(CGPoint(x: x, y: y))
                moves.append(NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
            }
        }
        for e in moves { view.mouseMoved(with: e) }
        var bestMove = UInt64.max, bestHit = UInt64.max
        for _ in 0..<9 {
            guard let a = LoomBenchCounters.counters() else { print("no counters"); exit(1) }
            for e in moves { view.mouseMoved(with: e) }
            guard let b = LoomBenchCounters.counters() else { exit(1) }
            for p in points { _ = view.interactiveElement(at: p) }
            guard let c = LoomBenchCounters.counters() else { exit(1) }
            bestMove = min(bestMove, b.instructions - a.instructions)
            bestHit = min(bestHit, c.instructions - b.instructions)
        }
        let n = UInt64(moves.count)
        print("hit \(name): mouseMoved \(bestMove / n) instructions per move, interactiveElement \(bestHit / n) per hit, \(n) points")
        window.close()
    }
    exit(0)
}

if args.count >= 2, args[1] == "rows" {
    rowsBench(count: args.count >= 3 ? Int(args[2]) ?? 400 : 400, iterations: args.count >= 4 ? Int(args[3]) ?? 10 : 10, variant: args.count >= 5 ? args[4] : "inline")
} else if args.count >= 2, args[1] == "create" {
    createBench(sections: args.count >= 3 ? Int(args[2]) ?? 200 : 200, iterations: args.count >= 4 ? Int(args[3]) ?? 200 : 200)
} else if args.count >= 2, args[1] == "hit" {
    hitBench()
} else if args.count >= 2, args[1] == "parity" {
    parity(output: args.count >= 3 ? args[2] : nil)
} else if args.count >= 3 {
    measure(engine: args[1], animated: args[2] == "animated", count: args.count >= 4 ? Int(args[3]) ?? 1 : 1)
} else {
    for count in [1, 6] {
        for animated in [true, false] {
            for engine in ["swiftui", "loom"] {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: args[0])
                p.arguments = [engine, animated ? "animated" : "static", String(count)]
                try? p.run()
                p.waitUntilExit()
            }
        }
    }
}
