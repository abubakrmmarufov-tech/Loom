import CLoomHost
import Foundation

enum Desktop {
    static var screen: Screen?
    static var steps: [Options.Step] = []
    static var ahead = 0.0
    static var back: (() -> Bool)?
    static var draw: ((Double) -> Void)?
    static var pause: ((Double) -> Void)?

    static func run(_ screen: Screen, _ options: Options) throws -> Bool {
        Desktop.screen = screen
        steps = options.steps
        let width = Float(screen.initialSize.width), height = Float(screen.initialSize.height)
        listen()
        if let shot = options.shot {
            #if LOOM_CAPTURE
            return loom_host_capture(shot, width, height, Float(options.scale), { frame($0, $1, $2, $3) }, { mouse($0, $1, $2, $3, $4, $5) },
                                         { scroll($0, $1, $2, $3, $4) }, { key($0, $1, $2) }, { index in
                guard Int(index) < Desktop.steps.count else { return false }
                perform(Desktop.steps[Int(index)])
                return true
            })
            #else
            throw Failure("this build cannot capture \(shot)")
            #endif
        } else {
            return loom_host_run(screen.title, width, height, { frame($0, $1, $2, $3) }, { mouse($0, $1, $2, $3, $4, $5) },
                                     { scroll($0, $1, $2, $3, $4) }, { key($0, $1, $2) })
        }
    }
}

func frame(_ width: Float, _ height: Float, _ scale: Float, _ time: Double) {
    if let draw = Desktop.draw { return draw(Double(scale)) }
    Desktop.screen?.frame(CGSize(width: Double(width), height: Double(height)), scale: Double(scale), time: time + Desktop.ahead)
}

func mouse(_ kind: UInt32, _ x: Float, _ y: Float, _ button: UInt32, _ clicks: UInt32, _ modifiers: UInt32) {
    guard let screen = Desktop.screen else { return }
    let p = CGPoint(x: Double(x), y: Double(y))
    switch kind {
    case 0: screen.move(p, held: button == 1, modifiers: modifiers)
    case 1: screen.down(p, button: button, clicks: Int(clicks), modifiers: modifiers)
    case 2: screen.up(p, button: button, clicks: Int(clicks), modifiers: modifiers)
    default: screen.exit()
    }
}

func scroll(_ x: Float, _ y: Float, _ dx: Float, _ dy: Float, _ precise: Bool) {
    Desktop.screen?.scroll(CGPoint(x: Double(x), y: Double(y)), dx: Double(dx), dy: Double(dy), precise: precise)
}

func key(_ kind: UInt32, _ code: UInt32, _ modifiers: UInt32) {
    if kind == 0, Int(code) < Screen.keys.count {
        let name = Screen.keys[Int(code)]
        if Desktop.screen?.editing != true {
            if Desktop.screen?.takes(name, modifiers: modifiers) == true { return }
            if name == "escape", Desktop.back?() == true { return }
        }
        Desktop.screen?.key(name, modifiers: modifiers)
    }
}

func span(_ start: UInt32, _ end: UInt32) -> Range<Int>? { start == .max || end < start ? nil : Int(start)..<Int(end) }

func listen() {
    loom_host_text_input({ kind, session, start, end, text, from, to in
        Desktop.screen?.edit(kind, session: session, range: span(start, end), text: String(cString: text), selected: span(from, to))
    }, { session, start, end in
        let rect = span(start, end).flatMap { Desktop.screen?.caret(session, $0) }
        return LoomHostRect(x: Float(rect?.minX ?? 0), y: Float(rect?.minY ?? 0), w: Float(rect?.width ?? 0), h: Float(rect?.height ?? 0), found: rect != nil)
    }, { session, x, y in
        Desktop.screen?.index(session, CGPoint(x: Double(x), y: Double(y))).map(UInt32.init) ?? .max
    })
    loom_host_on_drop({ Desktop.screen?.files.append(String(cString: $0)) }, { kind, x, y in
        let p = CGPoint(x: Double(x), y: Double(y))
        switch kind {
        case 0: Desktop.screen?.dragFiles(to: p)
        case 1: Desktop.screen?.dropFiles(at: p)
        default: Desktop.screen?.dragFiles(to: nil)
        }
    })
    loom_host_access { id, part, action, value, text in
        Desktop.screen?.perform(id, part: part, action: action, value: value, text: String(cString: text))
    }
    loom_host_on_pinch { kind, x, y, magnification in
        guard let phase = Screen.Pinch(rawValue: kind) else { return }
        Desktop.screen?.pinch(CGPoint(x: Double(x), y: Double(y)), by: Double(magnification), phase)
    }
}

#if LOOM_CAPTURE
func perform(_ step: Options.Step) {
    func press(_ x: Double, _ y: Double, _ secondary: Bool) {
        for kind: UInt32 in 0...2 { loom_host_send_mouse(kind, Float(x), Float(y), secondary, 1) }
    }
    switch step {
    case let .click(x, y): press(x, y, false)
    case let .select(from, to, clicks):
        for (kind, p) in [(0, from), (1, from), (3, to), (2, to)] as [(UInt32, CGPoint)] { loom_host_send_mouse(kind, Float(p.x), Float(p.y), false, clicks) }
    case let .menu(x, y): press(x, y, true)
    case let .hover(x, y): loom_host_send_mouse(0, Float(x), Float(y), false, 1)
    case let .scroll(x, y, dx, dy): loom_host_send_scroll(Float(x), Float(y), Float(dx), Float(dy))
    case let .pinch(x, y, scale): loom_host_send_pinch(Float(x), Float(y), Float(scale))
    case let .type(text): for character in text { _ = loom_host_send_key(String(character), true) }
    case let .preedit(text, start, end): loom_host_send_text(1, text, start, end)
    case let .commit(text): loom_host_send_text(0, text, .max, .max)
    case let .key(name): if !loom_host_send_key(name, false) { Log.warn("unknown key \(name)") }
    case let .files(x, y, paths, released): loom_host_send_files(Float(x), Float(y), paths.joined(separator: "\n"), released)
    case let .wait(seconds):
        Desktop.ahead += seconds
        Desktop.pause?(seconds)
    }
}
#endif
