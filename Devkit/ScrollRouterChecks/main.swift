import Foundation

private struct CaseResult {
    let name: String
    var passed = true
    var failures: [String] = []

    mutating func check(_ condition: Bool, _ message: String) {
        if !condition {
            passed = false
            failures.append(message)
        }
    }

    mutating func checkApprox(_ actual: Double, _ expected: Double, tol: Double = 1e-6, _ label: String) {
        check(abs(actual - expected) <= tol, "\(label): expected \(expected), got \(actual)")
    }
}

private func checkAxisLockAndDiagonal() -> CaseResult {
    var r = CaseResult(name: "axis_lock_diagonal")
    var router = ScrollRouter()
    let chain = [
        ScrollTarget(id: "tabs", axis: .horizontal, offset: 0, maxOffset: 300),
        ScrollTarget(id: "feed", axis: .vertical, offset: 0, maxOffset: 1000),
    ]

    // Start precise horizontal gesture on tab strip
    let s1 = router.route(chain: chain, dx: -30, dy: -5, precise: true, time: 0.0)
    r.check(s1.lockedAxis == .horizontal, "expected initial horizontal lock")
    r.check(s1.steps.first?.targetID == "tabs", "expected tabs to scroll")
    r.checkApprox(s1.steps.first?.newOffset ?? -1, 30, "tabs offset after first step")

    // Diagonal follow-up with larger |dy| must stay locked to horizontal
    let chain2 = [
        ScrollTarget(id: "tabs", axis: .horizontal, offset: 30, maxOffset: 300),
        ScrollTarget(id: "feed", axis: .vertical, offset: 0, maxOffset: 1000),
    ]
    let s2 = router.route(chain: chain2, dx: -10, dy: -40, precise: true, time: 0.016)
    r.check(s2.lockedAxis == .horizontal, "expected axis lock to stay horizontal during gesture")
    r.check(s2.steps.first?.targetID == "tabs", "expected tabs to remain owner")
    r.checkApprox(s2.steps.first?.newOffset ?? -1, 40, "tabs offset after locked diagonal step")

    // After timeout, a new vertical gesture switches cleanly to feed
    let s3 = router.route(chain: chain2, dx: -2, dy: -50, precise: true, time: 0.5)
    r.check(s3.lockedAxis == .vertical, "expected vertical lock after gesture timeout")
    r.check(s3.steps.first?.targetID == "feed", "expected feed to scroll")
    return r
}

private func checkDefaultStripWheel() -> CaseResult {
    var r = CaseResult(name: "default_strip_wheel")
    var router = ScrollRouter()
    var strip = ScrollTarget(id: "strip", axis: .horizontal, offset: 0, maxOffset: 80)
    strip.mapsVerticalWheel = true
    let list = ScrollTarget(id: "list", axis: .vertical, offset: 0, maxOffset: 500)
    let wheel = router.route(chain: [strip, list], dx: 0, dy: -40, precise: false, time: 0)
    r.check(wheel.steps.count == 1 && wheel.steps.first?.targetID == "strip", "the strip takes the wheel")
    r.checkApprox(wheel.steps.first?.newOffset ?? -1, 40, "wheel moves the strip")
    strip.offset = 40
    let diagonal = router.route(chain: [strip], dx: 50, dy: -10, precise: true, time: 1)
    r.checkApprox(diagonal.steps.first?.newOffset ?? -1, 50, "vertical delta takes precedence")
    strip.offset = 50
    let edge = router.route(chain: [strip, list], dx: 0, dy: -70, precise: true, time: 1.01)
    r.check(edge.steps.count == 1 && edge.steps.first?.newOffset == 80, "no spill into the list")
    strip.offset = 80
    let reverse = router.route(chain: [strip], dx: 20, dy: 0, precise: true, time: 1.02)
    r.checkApprox(reverse.steps.first?.newOffset ?? -1, 60, "horizontal delta still works")

    var inner = ScrollTarget(id: "inner", axis: .horizontal, offset: 0, maxOffset: 80)
    inner.mapsVerticalWheel = true
    strip.offset = 60
    let nested = router.route(chain: [inner, strip], dx: 0, dy: 10, precise: true, time: 1.03)
    r.check(nested.steps.first?.targetID == "strip" && nested.steps.first?.newOffset == 50, "the outer strip keeps its gesture")

    var fitting = ScrollTarget(id: "strip", axis: .horizontal, offset: 0, maxOffset: 0)
    fitting.mapsVerticalWheel = true
    let start = router.route(chain: [fitting, list], dx: 0, dy: -10, precise: true, time: 2)
    r.check(start.steps.first?.targetID == "list", "a fitting strip yields to its list")
    let continued = router.route(chain: [strip, list], dx: 0, dy: -10, precise: true, time: 2.01)
    r.check(continued.steps.first?.targetID == "list", "the captured list keeps the gesture")
    return r
}

private func checkParentHandoffNoDoubling() -> CaseResult {
    var r = CaseResult(name: "parent_handoff_no_doubling")
    var router = ScrollRouter()
    let chain = [
        ScrollTarget(id: "inner", axis: .vertical, offset: 80, maxOffset: 100),
        ScrollTarget(id: "outer", axis: .vertical, offset: 10, maxOffset: 500),
    ]

    // Delta of -50 scrolls +50 total: 20 consumed by inner (80->100), 30 handed to outer (10->40)
    let res = router.route(chain: chain, dx: 0, dy: -50, precise: false, time: 0.0)
    r.check(res.steps.count == 2, "expected 2 handoff steps, got \(res.steps.count)")
    r.check(res.steps[0].targetID == "inner" && res.steps[0].newOffset == 100, "inner should clamp at 100")
    r.checkApprox(res.steps[0].consumed, 20, "inner consumed")
    r.check(res.steps[1].targetID == "outer" && res.steps[1].newOffset == 40, "outer should receive exact remainder")
    r.checkApprox(res.steps[1].consumed, 30, "outer consumed")
    let totalConsumed = res.steps.reduce(0.0) { $0 + $1.consumed }
    r.checkApprox(totalConsumed, 50, "total consumed must not double momentum")
    r.checkApprox(res.unconsumed, 0, "no unconsumed remainder expected")
    return r
}

private func checkShrunkTargetHandoff() -> CaseResult {
    var r = CaseResult(name: "shrunk_target_does_not_inflate_handoff")
    var router = ScrollRouter()
    let chain = [
        ScrollTarget(id: "inner", axis: .vertical, offset: 120, maxOffset: 100),
        ScrollTarget(id: "outer", axis: .vertical, offset: 0, maxOffset: 500),
    ]
    let res = router.route(chain: chain, dx: 0, dy: -10, precise: true, time: 0.0)
    r.check(res.steps.count == 1, "expected only outer step, got \(res.steps.count)")
    r.check(res.steps.first?.targetID == "outer", "expected outer target")
    r.checkApprox(res.steps.first?.newOffset ?? -1, 10, "outer should receive exactly 10")
    r.checkApprox(res.steps.first?.consumed ?? -1, 10, "outer consumed should be exactly 10")
    r.checkApprox(res.unconsumed, 0, "no unconsumed remainder expected")
    return r
}

private func checkRemovedChildAndReset() -> CaseResult {
    var r = CaseResult(name: "removed_child_and_reset")
    var router = ScrollRouter()
    let initial = [
        ScrollTarget(id: "child", axis: .vertical, offset: 0, maxOffset: 200),
        ScrollTarget(id: "parent", axis: .vertical, offset: 0, maxOffset: 800),
    ]
    let _ = router.route(chain: initial, dx: 0, dy: -20, precise: true, time: 0.0)
    r.check(router.ownerID == "child", "child should own gesture")

    // Child removed mid-gesture -> capture released, parent scrolls cleanly
    let afterRemoval = [ScrollTarget(id: "parent", axis: .vertical, offset: 0, maxOffset: 800)]
    let res = router.route(chain: afterRemoval, dx: 0, dy: -30, precise: true, time: 0.016)
    r.check(res.steps.first?.targetID == "parent", "parent should take over after child removal")
    r.check(router.ownerID == "parent", "owner should update to parent")

    // Explicit reset (focus loss / cancel) clears lock and owner
    router.reset()
    r.check(router.lockedAxis == nil && router.ownerID == nil && router.lastEventTime == nil, "reset must clear capture state")
    return r
}

private func checkPaginationAndPaging() -> CaseResult {
    var r = CaseResult(name: "pagination_and_paging")
    r.checkApprox(ScrollRouter.pageOffset(offset: 0, maxOffset: 1000, viewportHeight: 500, direction: 1), 450, "page down")
    r.checkApprox(ScrollRouter.pageOffset(offset: 100, maxOffset: 1000, viewportHeight: 500, direction: -1), 0, "page up clamps at 0")
    r.checkApprox(ScrollRouter.pageOffset(offset: 800, maxOffset: 1000, viewportHeight: 500, direction: 1), 1000, "page down clamps at max")
    return r
}

private func checkHighVolumeReplayLatency() -> CaseResult {
    var r = CaseResult(name: "replay_10000_events")
    var router = ScrollRouter()
    var innerOffset = 0.0
    var outerOffset = 0.0
    var maxStepNs: UInt64 = 0
    var times: [Double] = []
    times.reserveCapacity(10_000)

    for i in 0..<10_000 {
        let t = Double(i) * 0.008
        let dy = (i % 50 < 25) ? -12.0 : 12.0
        let chain = [
            ScrollTarget(id: "inner", axis: .vertical, offset: innerOffset, maxOffset: 200),
            ScrollTarget(id: "outer", axis: .vertical, offset: outerOffset, maxOffset: 2000),
        ]
        let t0 = DispatchTime.now().uptimeNanoseconds
        let res = router.route(chain: chain, dx: -1.0, dy: dy, precise: true, time: t)
        let dt = DispatchTime.now().uptimeNanoseconds - t0
        if dt > maxStepNs { maxStepNs = dt }
        times.append(Double(dt) / 1_000_000.0)
        for step in res.steps {
            if step.targetID == "inner" { innerOffset = step.newOffset }
            if step.targetID == "outer" { outerOffset = step.newOffset }
        }
    }

    times.sort()
    let p95 = times[Int(Double(times.count - 1) * 0.95)]
    r.check(p95 < 1.0, String(format: "p95 routing %.4f ms must be < 1.0 ms", p95))
    r.check(innerOffset.isFinite && outerOffset.isFinite, "offsets remained finite")
    print(String(format: "  10,000 events p95=%.4f ms max=%.4f ms", p95, Double(maxStepNs) / 1_000_000.0))
    return r
}

private let results = [
    checkAxisLockAndDiagonal(),
    checkDefaultStripWheel(),
    checkParentHandoffNoDoubling(),
    checkShrunkTargetHandoff(),
    checkRemovedChildAndReset(),
    checkPaginationAndPaging(),
    checkHighVolumeReplayLatency(),
]

var failed = 0
for res in results {
    if res.passed {
        print("PASS \(res.name)")
    } else {
        print("FAIL \(res.name)")
        for f in res.failures {
            print("  - \(f)")
        }
        failed += 1
    }
}
print("Summary: \(results.count - failed)/\(results.count) cases passed, \(failed) failing.")
exit(failed == 0 ? 0 : 1)
