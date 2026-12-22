import Foundation
import LoomBenchScenes
@testable import LoomLayoutBenchCore
import XCTest

final class LayoutBenchTests: XCTestCase {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private var executable: URL { Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("LoomLayoutBench") }

    func testScenariosAreUniqueAndCompile() throws {
        XCTAssertEqual(Set(Scenario.all.map(\.name)).count, Scenario.all.count)
        XCTAssertTrue((20...60).contains(Scenario.all.count))
        for scenario in Scenario.all { XCTAssertNoThrow(try scenario.document(), scenario.name) }
    }

    func testBaselinesCoverEveryScenario() throws {
        let names = Set(Scenario.all.map(\.name))
        for baseline in ["work", "ca", "gpui"] {
            XCTAssertEqual(Set(try BenchReport.load(Self.baseline(baseline)).scenarios.keys), names, baseline)
        }
    }

    func testWorkStaysUnderTwiceTheBaseline() throws {
        try check(["--work-only", "--runs", "1", "--frames", "120"], against: "work")
    }

    func testOptimizedCoreAnimationTimesStayUnderTwiceTheBaseline() throws {
        guard ProcessInfo.processInfo.environment["LOOM_LAYOUT_TIMES"] == "1" else {
            throw XCTSkip("set LOOM_LAYOUT_TIMES=1 to build the bench in Release and check times")
        }
        try check(["--runs", "3"], against: "ca")
    }

    func testMirrorStagesReportEachStageOnItsOwn() {
        let frames = (1...100).map { FrameSample(copying: Double($0), recording: Double($0) / 10) }
        XCTAssertEqual(MirrorStages(frames, encodingTimes: (1...60).map(Double.init)).lines("chat still").map { $0.split(separator: " ").joined(separator: " ") }, [
            "chat still copying 50000.0 95000.0 99000.0",
            "chat still recording 5000.0 9500.0 9900.0",
            "chat still encoding 10000.0 55000.0 59000.0 drew 60 of 100 frames",
        ])
        XCTAssertNil(MirrorStages(frames, encodingTimes: nil).encodingMicros)
    }

    private static func baseline(_ name: String) -> URL { folder.appendingPathComponent("Baselines/\(name).json") }

    private func check(_ arguments: [String], against baseline: String) throws {
        let names = Scenario.all.map(\.name)
        let lanes = baseline == "work" ? 4 : 1
        let running = try (0..<lanes).map { lane -> (Process, URL) in
            let chosen = names.enumerated().filter { $0.offset % lanes == lane }.map(\.element)
            let log = FileManager.default.temporaryDirectory.appendingPathComponent("layout-bench-\(UUID().uuidString).txt")
            XCTAssertTrue(FileManager.default.createFile(atPath: log.path, contents: nil))
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments + ["--scenario", chosen.joined(separator: ","), "--check", Self.baseline(baseline).path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = try FileHandle(forWritingTo: log)
            try process.run()
            return (process, log)
        }
        for (process, log) in running {
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, (try? String(contentsOf: log, encoding: .utf8)) ?? "")
            try? FileManager.default.removeItem(at: log)
        }
    }
}
