import XCTest
import AVFoundation
@testable import LoomAudio
import LoomAudioPayload

final class AudioMemoryTests: XCTestCase {
    static func farmPayloads() -> [(String, Data)] {
        func payload(seconds: Double, rate: Int, channels: Int, freq: Double) -> Data {
            let frames = Int(seconds * Double(rate))
            var samples = [Float](repeating: 0, count: frames * channels)
            for c in 0..<channels {
                for i in 0..<frames { samples[c * frames + i] = Float(sin(Double(i) * 2 * .pi * freq / Double(rate))) * 0.3 }
            }
            return LoomAudioPayload(sampleRate: rate, channels: channels, frames: frames, samples: samples).encoded()
        }
        var out: [(String, Data)] = [("farm-music", payload(seconds: 60, rate: 48000, channels: 2, freq: 220)),
                                     ("farm-music-dusk", payload(seconds: 60, rate: 48000, channels: 2, freq: 196))]
        for i in 0..<11 { out.append(("amb-\(i)", payload(seconds: 7.3, rate: 48000, channels: 1, freq: 300 + Double(i)))) }
        for i in 0..<2 { out.append(("thunder-\(i)", payload(seconds: 4.8, rate: 24000, channels: 1, freq: 80 + Double(i)))) }
        for i in 0..<17 { out.append(("sfx-\(i)", payload(seconds: 0.8, rate: 44100, channels: 1, freq: 600 + Double(i)))) }
        return out
    }

    static func loadAll(_ payloads: [(String, Data)], scope: String) -> [String: LoomAudioClip] {
        var clips: [String: LoomAudioClip] = [:]
        let done = DispatchGroup()
        for (name, data) in payloads {
            done.enter()
            LoomAudioLibrary.load(scope: scope, name: name, data: data, limits: .plugin) { clip in
                clips[name] = clip
                done.leave()
            }
        }
        while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        return clips
    }

    func testFarmShapedClipsAddNoCopiesAndLeaveWithTheirScope() {
        LoomAudioLibrary.clearCache()
        let payloads = Self.farmPayloads()
        let payloadBytes = payloads.reduce(0) { $0 + $1.1.count }
        let scope = "farm-" + UUID().uuidString
        LoomAudioLibrary.hold(scope: scope)
        let clips = Self.loadAll(payloads, scope: scope)
        XCTAssertEqual(clips.count, payloads.count)
        let legacyBytes = clips.values.reduce(0) { $0 + $1.frames * 4 * $1.channels }
        let owned = LoomAudioLibrary.cachedByteCount
        let referenced = LoomAudioLibrary.cachedReferencedByteCount
        XCTAssertEqual(owned, 0)
        XCTAssertEqual(referenced, payloadBytes)
        XCTAssertEqual(clips.values.reduce(0) { $0 + $1.byteCost }, payloadBytes)

        let engine = LoomAudioEngine(offline: true)
        let session = LoomAudioSession(engine: engine)
        session.playMusic(clips["farm-music"]!, fade: 0)
        for i in 0..<6 { session.play(clips["amb-\(i)"]!, key: "amb\(i)", loop: true, limit: 16) }
        session.play(clips["thunder-0"]!, at: SIMD3(1, 0, 0))
        for i in 0..<8 { session.play(clips["sfx-\(i)"]!, pitch: 1.2) }
        XCTAssertTrue(engine.render(frames: 48000) != nil)
        session.playMusic(clips["farm-music-dusk"]!, fade: 2)
        XCTAssertTrue(engine.render(frames: 48000 * 3) != nil)
        let streams = session.streamBufferBytes
        XCTAssertLessThan(streams, 8 << 20)
        print("audio-memory legacy-float-48k=\(legacyBytes) owned=\(owned) referenced=\(referenced) host-payload=\(payloadBytes) stream-buffers=\(streams)")
        session.close()

        LoomAudioLibrary.release(scope: scope)
        XCTAssertNil(LoomAudioLibrary.cached(scope: scope, name: "farm-music"))
        XCTAssertEqual(LoomAudioLibrary.cachedReferencedByteCount, 0)
    }

    func testUnheldScopesAreNotCachedAndPressureClears() {
        LoomAudioLibrary.clearCache()
        let data = LoomAudioPayload(sampleRate: 48000, channels: 1, frames: 4800, samples: [Float](repeating: 0.1, count: 4800)).encoded()
        var clip: LoomAudioClip?
        LoomAudioLibrary.load(scope: "gone", name: "a", data: data, limits: .plugin) { clip = $0 }
        XCTAssertNotNil(clip)
        XCTAssertNil(LoomAudioLibrary.cached(scope: "gone", name: "a"))
        LoomAudioLibrary.hold(scope: "kept")
        LoomAudioLibrary.hold(scope: "kept")
        LoomAudioLibrary.load(scope: "kept", name: "a", data: data, limits: .plugin) { clip = $0 }
        LoomAudioLibrary.release(scope: "kept")
        XCTAssertNotNil(LoomAudioLibrary.cached(scope: "kept", name: "a"))
        LoomAudioLibrary.release(scope: "kept")
        XCTAssertNil(LoomAudioLibrary.cached(scope: "kept", name: "a"))
        LoomAudioLibrary.build(scope: "builtin", name: "builtin:coin", make: { LoomAudioSynth.make("builtin:coin") }, async: false) { _ in }
        XCTAssertGreaterThan(LoomAudioLibrary.cachedByteCount, 0)
        LoomAudioLibrary.clearCache()
        XCTAssertEqual(LoomAudioLibrary.cachedByteCount, 0)
    }

    func testStreamedMusicLoopsWithoutGapsOrClicks() throws {
        let engine = LoomAudioEngine(offline: true)
        let session = LoomAudioSession(engine: engine)
        defer { session.close() }
        let frames = 10_000
        var samples = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let v = Float(sin(Double(i) * 2 * .pi * 12 / Double(frames))) * 0.5
            samples[i] = v
            samples[frames + i] = v
        }
        let data = LoomAudioPayload(sampleRate: 48000, channels: 2, frames: frames, samples: samples).encoded()
        let clip = try LoomAudioClip(name: "loop", data: data, limits: .plugin)
        session.playMusic(clip, fade: 0)
        let out = try XCTUnwrap(engine.render(frames: 48000))
        let left = try XCTUnwrap(out.floatChannelData)[0]
        var jump: Float = 0
        var silent = 0
        for i in 1..<Int(out.frameLength) {
            jump = max(jump, abs(left[i] - left[i - 1]))
            if i > 2000, abs(left[i]) < 1e-6, abs(left[i - 1]) < 1e-6 { silent += 1 }
        }
        XCTAssertLessThan(jump, 0.01)
        XCTAssertLessThan(silent, 4)
    }

    func testResampledClipStreamsAtEngineRate() throws {
        let engine = LoomAudioEngine(offline: true)
        let session = LoomAudioSession(engine: engine)
        defer { session.close() }
        let rate = 22050
        let frames = rate * 2
        let samples = (0..<frames).map { i in
            let phase = Double(i) * 2 * Double.pi * 441 / Double(rate)
            return Float(sin(phase)) * 0.5
        }
        let clip = try LoomAudioClip(name: "r", data: LoomAudioPayload(sampleRate: rate, channels: 1, frames: frames, samples: samples).encoded(), limits: .plugin)
        XCTAssertEqual(clip.ownedByteCost, 0)
        session.play(clip, loop: true)
        let out = try XCTUnwrap(engine.render(frames: 48000 * 3))
        let left = try XCTUnwrap(out.floatChannelData)[0]
        var crossings = 0
        for i in 48000..<96000 where left[i - 1] < 0 && left[i] >= 0 { crossings += 1 }
        XCTAssertEqual(crossings, 441, accuracy: 2)
        var jump: Float = 0
        for i in 1..<Int(out.frameLength) { jump = max(jump, abs(left[i] - left[i - 1])) }
        XCTAssertLessThan(jump, 0.05)
    }
}
