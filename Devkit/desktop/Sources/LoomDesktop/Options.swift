import Foundation

struct Failure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) { self.description = description }
}

struct Options {
    struct HelpRequested: Error {}

    enum Step {
        case click(Double, Double), select(CGPoint, CGPoint, clicks: UInt32), menu(Double, Double), hover(Double, Double), scroll(Double, Double, Double, Double), pinch(Double, Double, Double), type(String), key(String), preedit(String, UInt32, UInt32), commit(String), files(Double, Double, [String], released: Bool), wait(Double)
    }

    static let usage = """
    usage: LoomDesktop [screen.loom] [--mock file.json] [--prelude prelude.loom] [--scenario name] [--theme file.json[:name]]
                       [--icons folder] [--strings file.strings] [--media file.json] [--size WxH] [--scale n] [--verbose]
                       [--shot out.png] [--click x,y] [--menu x,y] [--hover x,y] [--scroll x,y,dx,dy] [--type text] [--key name]
                       [--preedit text[@start,end]] [--commit text] [--drag x,y,path[,path]] [--drop x,y,path[,path]]
                       [--select x,y,x,y,clicks] [--pinch x,y,scale] [--wait seconds]
                       [--bench scenario --json out.json] [--frames 240]
    """

    var screen: URL
    var mock: URL?
    var prelude: URL?
    var scenario: String?
    var theme: URL?
    private var defaultThemeName = "Day"
    private var explicitThemeName: String?
    var icons: URL?
    var strings: URL?
    var media: URL?
    var size: CGSize?
    var scale = 2.0
    var shot: String?
    var steps: [Step] = []
    var verbose = false
    var bench: String?
    var report: URL?
    var frames = 240
    var background: String?
    var title: String?
    let home: Bool

    private static func start() -> URL? {
        guard var base = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() else { return nil }
        while base.pathComponents.count > 1 {
            let page = base.appendingPathComponent("demo/home.loom")
            if FileManager.default.fileExists(atPath: page.path) { return page }
            base.deleteLastPathComponent()
        }
        return nil
    }

    static func defaults(_ file: URL) throws -> [String: Defaults] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: Defaults].self, from: Data(contentsOf: file))
    }

    func resolvedTheme(mockTheme: String?) -> String {
        explicitThemeName ?? (mockTheme == "dark" ? "Night" : defaultThemeName)
    }

    struct Defaults: Decodable {
        let title: String?
        let mock: String?
        let scenario: String?
        let theme: String?
        let background: String?
        let width: Double?
        let height: Double?
    }

    init(_ arguments: [String]) throws {
        var screen: String?
        var rest = arguments[...]
        func numbers(_ text: String, _ count: Int, _ name: String) throws -> [Double] {
            let parts = text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "," || $0 == "x" })
            let invalid = Failure("\(name) needs \(count) numbers")
            guard parts.count == count else { throw invalid }
            return try parts.map {
                guard let value = Double($0), value.isFinite else { throw invalid }
                return value
            }
        }
        while let argument = rest.popFirst() {
            guard argument.hasPrefix("--") else {
                guard screen == nil else { throw Failure("one screen only\n" + Self.usage) }
                screen = argument
                continue
            }
            if argument == "--help" { throw HelpRequested() }
            if argument == "--verbose" {
                verbose = true
                continue
            }
            guard let value = rest.popFirst() else { throw Failure("\(argument) needs a value\n" + Self.usage) }
            switch argument {
            case "--mock": mock = URL(fileURLWithPath: value)
            case "--prelude": prelude = URL(fileURLWithPath: value)
            case "--scenario": scenario = value
            case "--theme":
                if let mark = value.range(of: ".json:") {
                    theme = URL(fileURLWithPath: String(value[..<mark.lowerBound]) + ".json")
                    explicitThemeName = String(value[mark.upperBound...])
                } else if value.hasSuffix(".json") {
                    theme = URL(fileURLWithPath: value)
                } else {
                    explicitThemeName = value
                }
            case "--icons": icons = URL(fileURLWithPath: value)
            case "--strings": strings = URL(fileURLWithPath: value)
            case "--media": media = URL(fileURLWithPath: value)
            case "--size":
                let v = try numbers(value, 2, argument)
                size = CGSize(width: v[0], height: v[1])
            case "--scale": scale = try numbers(value, 1, argument)[0]
            case "--shot": shot = value
            case "--click": let v = try numbers(value, 2, argument); steps.append(.click(v[0], v[1]))
            case "--select": let v = try numbers(value, 5, argument); steps.append(.select(CGPoint(x: v[0], y: v[1]), CGPoint(x: v[2], y: v[3]), clicks: UInt32(max(1, min(3, v[4])))))
            case "--menu": let v = try numbers(value, 2, argument); steps.append(.menu(v[0], v[1]))
            case "--hover": let v = try numbers(value, 2, argument); steps.append(.hover(v[0], v[1]))
            case "--scroll": let v = try numbers(value, 4, argument); steps.append(.scroll(v[0], v[1], v[2], v[3]))
            case "--pinch": let v = try numbers(value, 3, argument); steps.append(.pinch(v[0], v[1], v[2]))
            case "--type": steps.append(.type(value))
            case "--key": steps.append(.key(value))
            case "--commit": steps.append(.commit(value))
            case "--preedit":
                steps.append(Self.preedit(value))
            case "--drag", "--drop":
                let parts = value.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 3, !parts[2].isEmpty else { throw Failure("\(argument) needs x,y,path") }
                let v = try numbers(parts[0] + "," + parts[1], 2, argument)
                steps.append(.files(v[0], v[1], parts[2].split(separator: ",").map(String.init), released: argument == "--drop"))
            case "--bench": bench = value
            case "--json": report = URL(fileURLWithPath: value)
            case "--frames":
                guard let count = Int(value), count > 0 else { throw Failure("--frames needs a positive integer") }
                frames = count
            case "--wait": steps.append(.wait(try numbers(value, 1, argument)[0]))
            default: throw Failure("unknown option \(argument)\n" + Self.usage)
            }
        }
        home = screen == nil
        if let screen {
            self.screen = URL(fileURLWithPath: screen)
        } else if let page = Self.start() {
            self.screen = page
        } else {
            throw Failure(Self.usage)
        }
        let folder = self.screen.deletingLastPathComponent()
        func find(_ name: String) -> URL? {
            var base = folder
            for _ in 0..<4 {
                for file in [base.appendingPathComponent(name), base.appendingPathComponent("assets/" + name)] where FileManager.default.fileExists(atPath: file.path) { return file }
                base.deleteLastPathComponent()
            }
            return nil
        }
        let beside = self.screen.deletingPathExtension().appendingPathExtension("mock.json")
        let shared = folder.appendingPathComponent("desktop.json")
        if let own = try Self.defaults(shared)[self.screen.deletingPathExtension().lastPathComponent] {
            title = own.title
            if mock == nil {
                if let name = own.mock, scenario == nil { mock = folder.appendingPathComponent(name) }
                scenario = scenario ?? own.scenario
            }
            background = own.background
            if theme == nil, explicitThemeName == nil, let name = own.theme { defaultThemeName = name }
            if size == nil, let width = own.width, let height = own.height { size = CGSize(width: width, height: height) }
        }
        if mock == nil, FileManager.default.fileExists(atPath: beside.path) { mock = beside }
        prelude = prelude ?? find("prelude/prelude.loom") ?? find("prelude.loom")
        theme = theme ?? find("theme/themes.json")
        icons = icons ?? find("icons")
        strings = strings ?? find("Localizable.strings")
        media = media ?? find("media/media.json")
    }

    private static func preedit(_ value: String) -> Step {
        guard let mark = value.lastIndex(of: "@") else { return .preedit(value, .max, .max) }
        let offsets = value[value.index(after: mark)...].split(separator: ",", omittingEmptySubsequences: false)
        guard offsets.count == 2, let start = Double(offsets[0]), let end = Double(offsets[1]),
              start.isFinite, end.isFinite else { return .preedit(value, .max, .max) }
        let lower = UInt32(max(0, min(1_048_576, start)))
        let upper = UInt32(max(0, min(1_048_576, end)))
        return .preedit(String(value[..<mark]), lower, upper)
    }
}
