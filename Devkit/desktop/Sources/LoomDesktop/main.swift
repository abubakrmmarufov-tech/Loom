import CLoomHost
import Foundation
import LoomCore
#if LOOM_PLATFORM_SERVICES && (os(Linux) || os(Windows))
import PlatformServices
#if os(Linux)
import LinuxPortal
#else
import WindowsClipboard
#endif
#endif

extension Desktop {
    static var home: Screen?
    #if LOOM_PLATFORM_SERVICES && (os(Linux) || os(Windows))
    static var displays: PlatformObservation?
    #endif

    static func start(_ options: Options) throws -> Screen {
        let base = options.screen.deletingLastPathComponent().deletingLastPathComponent()
        let screens = try DemoScreens.list(base)
        let made = try Screen(options, state: ["screens": DemoScreens.value(screens)])
        made.emitted = { name, args in
            guard name == "open", let index = args.first?.asInt, screens.indices.contains(index) else { return false }
            do {
                screen = try Screen(Options([screens[index].file.path]))
            } catch {
                Log.warn("\(error)")
                home?.show(["problem": .string("\(error)")])
            }
            loom_host_redraw()
            return true
        }
        home = made
        back = close
        return made
    }

    static func close() -> Bool {
        guard let home, screen !== home else { return false }
        screen = home
        loom_host_redraw()
        return true
    }
}

do {
    let options = try Options(Array(CommandLine.arguments.dropFirst()))
    Log.verbose = options.verbose
    #if LOOM_PLATFORM_SERVICES && (os(Linux) || os(Windows))
    #if os(Linux)
    LinuxPlatform.install()
    #else
    WindowsPlatform.install()
    #endif
    if options.verbose {
        func describe() -> String {
            Platform.current.screens.all.map { "\($0.displayID ?? 0) \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: " | ")
        }
        Log.warn("displays: " + describe())
        Desktop.displays = Platform.current.screens.observeParameters { Log.warn("displays changed: " + describe()) }
    }
    #endif
    #if os(Windows) && LOOM_PLATFORM_SERVICES
    Screen.copy = WindowsPlatform.copy
    loom_host_on_paste {
        guard let screen = Desktop.screen, screen.editing,
              let text = Platform.current.pasteboard.string(forType: .string) else { return }
        screen.type(text)
    }
    #endif
    let screen: Screen
    if let name = options.bench {
        #if LOOM_CAPTURE
        guard let report = options.report else { throw Failure("--bench needs --json") }
        let bench = try Bench(name, frames: options.frames, output: report)
        Desktop.draw = bench.frame
        screen = bench.screen
        #else
        throw Failure("this build cannot measure \(name)")
        #endif
    } else {
        screen = try options.home ? Desktop.start(options) : Screen(options)
    }
    let finished = try Desktop.run(screen, options)
    exit(finished ? 0 : 1)
} catch is Options.HelpRequested {
    print(Options.usage)
    exit(0)
} catch {
    Log.warn("\(error)")
    exit(1)
}
