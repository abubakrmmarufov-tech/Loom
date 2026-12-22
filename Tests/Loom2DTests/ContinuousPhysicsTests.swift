import XCTest
import AppKit
@_spi(Benchmark) @testable import Loom2D
import LoomCompiler
import LoomCore
import LoomUI

final class ContinuousPhysicsTests: XCTestCase {
    override func setUp() {
        Loom2D.install()
    }

    func game(_ source: String, budget: LoomEffectBudget = .pluginGame, focused: Bool = true,
              size: CGSize = CGSize(width: 400, height: 400)) throws -> (LoomView, LoomPhysicsPlugin) {
        let doc = try LoomCompiler.compile(source)
        let v = LoomView(document: doc, frame: NSRect(origin: .zero, size: size), trust: .user, rendersInitially: false)
        v.effectBudget = budget
        let p = try XCTUnwrap(v.plugin(LoomPhysicsPlugin.self))
        p.isFocused = { _ in focused }
        v.updateNow()
        return (v, p)
    }

    func run(_ p: LoomPhysicsPlugin, seconds: Double, fps: Double = 30) {
        for _ in 0..<Int((seconds * fps).rounded()) { p.tick(1 / fps) }
    }

    let walker = """
    import p2d
    state arrived = ""
    on go() { }
    on arrive(id) { arrived = id }
    Physics(continuous: true, gravity: [0, 0], bounds: true) {
        Rect().frame(width: 20, height: 20).offset(x: 40, y: 190).body(.dynamic, fixedRotation: true).id("cow")
    }.frame(width: 400, height: 400)
    """

    func testAContinuousWorldKeepsRunningPastTheOneShotCap() throws {
        let (_, p) = try game(walker)
        XCTAssertTrue(p.config.continuous)
        XCTAssertTrue(p.stats.continuous)
        p.perform("p2d.velocity", [.string("cow"), .int(20), .int(0)])
        XCTAssertTrue(p.stats.running)
        run(p, seconds: 5)
        XCTAssertTrue(p.stats.running, "a focused game page runs past the 2 s one-shot cap")
        XCTAssertFalse(p.stats.frozen)
        XCTAssertGreaterThan(p.stats.steps, Int(LoomEffectBudget.plugin.runSteps))
    }

    func testContinuousFallsBackToOneShotRunsWithoutTheGameBudget() throws {
        let (_, p) = try game(walker, budget: .plugin)
        XCTAssertFalse(p.config.continuous, "only page, tab and emptyChat views grant continuous physics")
        p.perform("p2d.velocity", [.string("cow"), .int(20), .int(0)])
        run(p, seconds: 2.5)
        XCTAssertTrue(p.stats.frozen, "elsewhere the same document runs one-shot effects")
    }

    func testContinuousWorldsCapMovingAndStaticBodiesFramesAndSteps() throws {
        let (_, p) = try game("""
        state moving = range(100)
        state fixed = range(300)
        Physics(continuous: true, hz: 240, substeps: 8) {
            for i in moving key i { Rect().frame(width: 3, height: 3).offset(x: (i % 50) * 6, y: (i / 50) * 6).body(.dynamic) }
            for i in fixed key i { Rect().frame(width: 1, height: 1).offset(x: (i % 100) * 3, y: 200 + (i / 100) * 3).body(.static) }
        }.frame(width: 400, height: 400)
        """)
        let game = try XCTUnwrap(LoomEffectBudget.pluginGame.continuous)
        XCTAssertEqual(p.movingCount, game.movingBodies)
        XCTAssertEqual(p.bodies.count - p.movingCount, game.staticBodies)
        XCTAssertGreaterThan(p.stats.refusedBodies, 0)
        XCTAssertEqual(p.config.displayHz, game.framesPerSecond)
        XCTAssertLessThanOrEqual(Double(p.config.hz), game.stepHz)
        XCTAssertLessThanOrEqual(p.config.substeps, 4)
        XCTAssertLessThanOrEqual(p.game.clock.maxSteps, LoomEffectBudget.pluginGame.stepsPerFrame)
    }

    func testContinuousPausesWithoutFocusAndResumesWhenFocusReturns() throws {
        let (_, p) = try game(walker)
        p.perform("p2d.velocity", [.string("cow"), .int(20), .int(0)])
        run(p, seconds: 0.5)
        var focused = false
        p.isFocused = { _ in focused }
        let x = p.world.position(p.bodies[0].id).x
        p.tick(1 / 30)
        XCTAssertFalse(p.stats.running, "another app or window in front stops the clock")
        XCTAssertEqual(p.stats.pause, "focus")
        XCTAssertEqual(p.world.position(p.bodies[0].id).x, x, "nothing steps while the page isn't focused")
        p.tick(1 / 30)
        XCTAssertEqual(p.world.position(p.bodies[0].id).x, x)
        focused = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(p.stats.running, "focus coming back resumes the game without a click")
        XCTAssertEqual(p.stats.pause, "")
    }

    func testAPageWithoutAWindowYetSubscribesButNeverStepsUnfocused() throws {
        let (_, p) = try game(walker, focused: false)
        p.perform("p2d.velocity", [.string("cow"), .int(20), .int(0)])
        XCTAssertTrue(p.stats.running, "a page that isn't in a window yet waits for the frame clock, which runs only on screen")
        let x = p.world.position(p.bodies[0].id).x
        p.tick(1 / 30)
        XCTAssertEqual(p.world.position(p.bodies[0].id).x, x, "a frame without focus doesn't step")
        XCTAssertEqual(p.stats.pause, "focus")
    }

    func testContinuousPausesAfterIdleTimeAndResumesOnUserInput() throws {
        let (v, p) = try game(walker)
        let game = try XCTUnwrap(LoomEffectBudget.pluginGame.continuous)
        p.perform("p2d.velocity", [.string("cow"), .int(5), .int(0)])
        run(p, seconds: game.idleSeconds + 1)
        XCTAssertEqual(p.stats.pause, "idle")
        XCTAssertFalse(p.stats.running)
        XCTAssertTrue(p.stats.frozen)
        p.perform("p2d.velocity", [.string("cow"), .int(50), .int(0)])
        XCTAssertFalse(p.stats.running, "the document can't wake an idle game by itself")
        XCTAssertTrue(v.handle("go", directInput: true))
        v.updateNow()
        XCTAssertTrue(p.stats.running, "a click, key or command resumes it")
        XCTAssertEqual(p.stats.pause, "")
    }

    func testContinuousPausesWhenItSpendsTooMuchTimePerSecond() throws {
        let (v, p) = try game(walker)
        var now: UInt64 = 0
        p.uptimeNanoseconds = {
            now += 15_000_000
            return now
        }
        p.perform("p2d.velocity", [.string("cow"), .int(5), .int(0)])
        let game = try XCTUnwrap(LoomEffectBudget.pluginGame.continuous)
        run(p, seconds: Double(game.overBudgetSecondsToPause) + 0.5)
        XCTAssertEqual(p.stats.pause, "cpu")
        XCTAssertFalse(p.stats.running)
        XCTAssertGreaterThan(p.stats.cpuMillisecondsLastSecond, game.cpuMillisecondsPerSecond * LoomPhysicsPlugin.unoptimizedSlowdown)
        p.uptimeNanoseconds = { DispatchTime.now().uptimeNanoseconds }
        XCTAssertTrue(v.handle("go", directInput: true))
        v.updateNow()
        XCTAssertTrue(p.stats.running)
    }

    func testAHiddenContinuousViewRunsNoFrames() throws {
        let (v, p) = try game(walker)
        p.perform("p2d.velocity", [.string("cow"), .int(20), .int(0)])
        XCTAssertTrue(p.stats.running)
        XCTAssertFalse(v.frameClockRunning, "a view in no window, or a hidden or occluded one, gets no frames")
    }

    func testSteeringWalksABodyToThePointAndSendsArrive() throws {
        let (v, p) = try game(walker)
        p.perform("p2d.steer", [.string("cow"), .int(300), .int(100), .int(120)])
        XCTAssertEqual(p.steerCount, 1)
        run(p, seconds: 1)
        let mid = p.world.position(p.bodies[0].id) * p.config.scale
        XCTAssertGreaterThan(mid.x, 60)
        let v1 = p.world.linearVelocity(p.bodies[0].id) * p.config.scale
        XCTAssertLessThanOrEqual(Double(length(v1)), 121, "speed stays under the cap")
        run(p, seconds: 4)
        let end = p.world.position(p.bodies[0].id) * p.config.scale
        XCTAssertEqual(Double(end.x), 300, accuracy: 2)
        XCTAssertEqual(Double(end.y), 100, accuracy: 2)
        XCTAssertEqual(p.steerCount, 0)
        v.updateNow()
        XCTAssertEqual(v.runtime.value(of: "arrived"), .string("cow"))
        XCTAssertEqual(p.bodies[0].facing, 1)
        p.perform("p2d.steer", [.string("cow"), .int(100), .null, .int(80)])
        run(p, seconds: 0.5)
        XCTAssertLessThan(p.bodies[0].facing, 0, "a body steered left faces left")
        p.perform("p2d.steer", [.string("cow"), .int(100), .null, .int(0)])
        XCTAssertEqual(p.steerCount, 0, "speed 0 stops steering")
    }

    func testSteeringWalksAKinematicBodyToThePointAndSendsArrive() throws {
        let (v, p) = try game("""
        import p2d
        state arrived = ""
        on arrive(id) { arrived = id }
        Physics(continuous: true, gravity: [0, 0], bounds: true) {
            Rect().frame(width: 20, height: 20).offset(x: 40, y: 190).body(.kinematic).id("lift")
        }.frame(width: 400, height: 400)
        """)
        p.perform("p2d.steer", [.string("lift"), .int(300), .int(100), .int(120)])
        XCTAssertEqual(p.steerCount, 1)
        run(p, seconds: 1)
        let mid = p.world.position(p.bodies[0].id) * p.config.scale
        XCTAssertGreaterThan(mid.x, 60)
        run(p, seconds: 4)
        let end = p.world.position(p.bodies[0].id) * p.config.scale
        XCTAssertEqual(Double(end.x), 300, accuracy: 2)
        XCTAssertEqual(Double(end.y), 100, accuracy: 2)
        XCTAssertEqual(p.steerCount, 0)
        v.updateNow()
        XCTAssertEqual(v.runtime.value(of: "arrived"), .string("lift"))
    }

    func testALaterMotionCancelsAGlideOrSteer() throws {
        let (v, p) = try game("""
        import p2d
        state arrived = ""
        on arrive(id) { arrived = id }
        Physics(continuous: true, gravity: [0, 0], bounds: true) {
            Rect().frame(width: 20, height: 20).offset(x: 40, y: 190).body(.kinematic).id("lift")
        }.frame(width: 400, height: 400)
        """)
        func position() -> V2 { p.world.position(p.bodies[0].id) * p.config.scale }
        p.perform("p2d.glide", [.string("lift"), .int(300), .int(100), .int(2)])
        run(p, seconds: 0.5)
        p.perform("p2d.velocity", [.string("lift"), .int(0), .int(0)])
        let stopped = position()
        run(p, seconds: 3)
        XCTAssertEqual(position(), stopped)
        XCTAssertEqual(p.driveCount, 0)
        v.updateNow()
        XCTAssertEqual(v.runtime.value(of: "arrived"), .string(""))
        p.perform("p2d.glide", [.string("lift"), .int(300), .int(100), .int(2)])
        p.perform("p2d.steer", [.string("lift"), .int(100), .int(300), .int(200)])
        XCTAssertEqual(p.driveCount, 0)
        p.perform("p2d.glide", [.string("lift"), .int(200), .int(200), .int(1)])
        XCTAssertEqual(p.steerCount, 0)
        run(p, seconds: 3)
        XCTAssertEqual(Double(position().x), 200, accuracy: 2)
        XCTAssertEqual(Double(position().y), 200, accuracy: 2)
    }

    func testSeveralContainersRunSeparateWorldsUnderOneBodyCap() throws {
        let (v, p) = try game("""
        import p2d
        state a = range(200)
        state b = range(200)
        VStack {
            Physics(gravity: [0, 600]) {
                for i in a key i { Rect().frame(width: 2, height: 2).offset(x: (i % 100) * 3, y: (i / 100) * 3).body(.dynamic).id("a\\(i)") }
            }.frame(width: 400, height: 200).id("effects")
            Physics(continuous: true, gravity: [0, 0]) {
                Rect().frame(width: 10, height: 10).offset(x: 100, y: 100).body(.dynamic).id("hero")
                for i in b key i { Rect().frame(width: 2, height: 2).offset(x: (i % 100) * 3, y: 20 + (i / 100) * 3).body(.static).id("b\\(i)") }
            }.frame(width: 400, height: 200).id("farm")
        }
        """, budget: .plugin)
        XCTAssertEqual(p.secondaries.count, 1)
        XCTAssertEqual(p.stats.worlds, 2)
        let total = p.worlds.reduce(0) { $0 + $1.bodies.count }
        XCTAssertEqual(total, LoomEffectBudget.plugin.bodies, "every container shares the document's body cap")
        let farm = try XCTUnwrap(p.secondaries.first)
        XCTAssertEqual(farm.container?.style.id, "farm")
        XCTAssertFalse(farm.config.continuous, "a panel or side panel runs the continuous container one-shot")
        let hero = try XCTUnwrap(v.element(withId: "hero"))
        XCTAssertNotNil(p.transform(for: hero), "bodies of every world get their transforms")
        p.perform("p2d.velocity", [.string("hero"), .int(0), .int(0)])
        p.perform("p2d.place", [.string("hero"), .int(200), .int(150)])
        let heroBody = try XCTUnwrap(farm.bodies.first { $0.element.style.id == "hero" })
        XCTAssertEqual(Double(farm.world.position(heroBody.id).x * farm.config.scale), 200, accuracy: 0.5, "an action naming a body reaches the world that holds it")
        p.perform("p2d.burst", [.int(100), .int(100), .int(20), .int(400), .list([]), .string("farm")])
        XCTAssertEqual(farm.particles?.count ?? 0, 20, "a burst naming a container goes there")
        XCTAssertEqual(p.particles?.count ?? 0, 0)
        p.perform("p2d.burst", [.int(100), .int(100), .int(LoomEffectBudget.plugin.particles)])
        XCTAssertEqual((p.particles?.count ?? 0) + (farm.particles?.count ?? 0), LoomEffectBudget.plugin.particles, "particles share one cap too")
        guard case let .record(hero) = p.query("p2d.body", [.string("hero")]) else { return XCTFail("p2d.body finds the hero in its world") }
        XCTAssertEqual(hero["x"]?.asDouble ?? 0, 200, accuracy: 0.5)
    }

    func testRemovingAContainerDropsItsWorld() throws {
        let (v, p) = try game("""
        import p2d
        state two = true
        VStack {
            Physics { Rect().frame(width: 10, height: 10).body(.dynamic).id("x") }.frame(width: 100, height: 100)
            if two { Physics { Rect().frame(width: 10, height: 10).body(.dynamic).id("y") }.frame(width: 100, height: 100) }
        }
        """)
        XCTAssertEqual(p.secondaries.count, 1)
        v.runtime.set("two", .bool(false))
        v.updateNow()
        XCTAssertEqual(p.secondaries.count, 0)
        XCTAssertEqual(p.bodies.count, 1)
    }

    static let cowArt = """
    pixels cowArt(palette: ["w": "#ffffff", "k": "#222222"], size: [8, 4], data: \"\"\"
    wkkw wwww
    wwww wkkw
    kwwk kwwk
    .ww. .ww.
    \"\"\")
    spritesheet cow(image: "cowArt", frame: 4, clips: ["idle": ["frames": [0]], "walk": ["frames": [0, 1], "fps": 8]])
    """

    func testPixelSpritesWalkWithTheirBodyUnderTheBudget() throws {
        let (_, p) = try game("""
        import p2d
        \(ContinuousPhysicsTests.cowArt)
        Physics(continuous: true, gravity: [0, 0]) {
            Sprite("cow").frame(width: 16, height: 16).offset(x: 40, y: 40).body(.dynamic, fixedRotation: true).id("cow")
        }.frame(width: 400, height: 400)
        """)
        XCTAssertEqual(p.game.sprites.count, 1)
        XCTAssertNotNil(p.game.sprites[0].layer.contents, "the sheet is drawn from the document's pixels")
        p.perform("p2d.steer", [.string("cow"), .int(20), .int(40), .int(60)])
        run(p, seconds: 0.3)
        XCTAssertEqual(p.game.sprites[0].sheet.clips[p.game.sprites[0].animator.clip].name, "walk", "a steered sprite plays walk")
        XCTAssertTrue(p.game.sprites[0].layer.transform.m11 < 0, "and faces left")
        run(p, seconds: 2)
        XCTAssertEqual(p.game.sprites[0].sheet.clips[p.game.sprites[0].animator.clip].name, "idle", "and idle once it arrives")
    }

    func testPluginSpritesTakeOnlyPixelsArtAndAreCapped() throws {
        let (_, atlas) = try game("""
        spritesheet hero(image: "hero.png", frame: 16, columns: 4, clips: ["idle": ["frames": [0]]])
        Physics(continuous: true) { Sprite("hero").frame(width: 16, height: 16) }.frame(width: 100, height: 100)
        """)
        XCTAssertEqual(atlas.game.sprites.count, 0, "an image atlas is bytes from outside the document")
        let (_, crowd) = try game("""
        \(ContinuousPhysicsTests.cowArt)
        state herd = range(100)
        Physics(continuous: true, gravity: [0, 0]) {
            for i in herd key i { Sprite("cow").frame(width: 4, height: 4).offset(x: (i % 20) * 5, y: (i / 20) * 5) }
        }.frame(width: 400, height: 400)
        """)
        XCTAssertEqual(crowd.game.sprites.count, LoomContinuousBudget.plugin.sprites)
    }
}
