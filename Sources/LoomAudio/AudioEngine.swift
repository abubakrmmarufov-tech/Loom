import AVFoundation
import LoomUI
import QuartzCore
import LoomSIMD

struct LoomAudioInputs {
    private var free: [AVAudioNodeBus]
    private var count: Int

    init(count: Int) {
        free = Array(0..<count)
        self.count = count
    }

    var isFull: Bool { free.isEmpty }

    mutating func takeHighest() -> AVAudioNodeBus {
        if free.isEmpty {
            free = Array(count..<count * 2)
            count *= 2
        }
        return free.removeLast()
    }

    mutating func giveBack(_ bus: AVAudioNodeBus) {
        free.append(bus)
    }
}

public final class LoomAudioEngine {
    public static let sampleRate = 48000.0
    static let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
    static let monoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!

    public static var shared = LoomAudioEngine(offline: false)

    public let engine = AVAudioEngine()
    public let offline: Bool
    public private(set) var renderedFrames: Int = 0
    public private(set) var starts = 0
    public var idleStopSeconds = 4.0
    private struct Member { weak var session: LoomAudioSession? }
    private var members: [ObjectIdentifier: Member] = [:]
    var sessionCount: Int { members.count }
    private var idleTimer: DispatchSourceTimer?
    private var observer: NSObjectProtocol?
    private var renderBuffer: AVAudioPCMBuffer?
    var failed = false
    private var mainInputs = LoomAudioInputs(count: LoomAudioEngine.mainInputCount)
    private var serviced: [ObjectIdentifier: () -> Void] = [:]
    private var renderBaseline: UInt64?
    private struct PendingStart {
        let player: AVAudioPlayerNode
        let persists: Bool
        let began: Double
        let wanted: () -> Bool
    }
    private var pendingStarts: [PendingStart] = []
    private var startPoll: DispatchSourceTimer?
    private var pollsSlowly = false
    private var restarted = 0.0
    public private(set) var droppedStarts = 0
    static let mainInputCount = 32
    static let offlineChunk = 1024
    static let renderStallSeconds = 0.25
    static let startWaitSeconds = 2.0
    static let startRetrySeconds = 1.0

    func join(_ session: LoomAudioSession) {
        members[ObjectIdentifier(session)] = Member(session: session)
    }

    func leave(_ session: LoomAudioSession) {
        members[ObjectIdentifier(session)] = nil
        noteIdle()
    }

    private var isNeeded: Bool { members.values.contains { $0.session?.needsOutput == true } }

    func addService(_ owner: AnyObject, _ service: @escaping () -> Void) {
        guard offline else { return }
        serviced[ObjectIdentifier(owner)] = service
    }

    func removeService(_ owner: AnyObject) {
        serviced[ObjectIdentifier(owner)] = nil
    }

    private func serviceStreams() {
        for service in serviced.values { service() }
    }

    func connectToMain(_ mixer: AVAudioMixerNode) -> AVAudioNodeBus {
        let growsWhileRendering = mainInputs.isFull && !offline && engine.isRunning
        if growsWhileRendering { engine.pause() }
        let bus = mainInputs.takeHighest()
        engine.connect(mixer, to: engine.mainMixerNode, fromBus: 0, toBus: bus, format: Self.stereoFormat)
        if growsWhileRendering { ensureRunning() }
        return bus
    }

    func releaseMainBus(_ bus: AVAudioNodeBus) {
        mainInputs.giveBack(bus)
    }

    public init(offline: Bool) {
        self.offline = offline
        if offline {
            do {
                try engine.enableManualRenderingMode(.offline, format: Self.stereoFormat, maximumFrameCount: 4096)
            } catch {
                failed = true
            }
        }
        _ = engine.mainMixerNode
        if !offline {
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                self?.reconfigure()
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        idleTimer?.cancel()
        startPoll?.cancel()
        engine.stop()
    }

    public var now: Double {
        offline ? Double(renderedFrames) / Self.sampleRate : CACurrentMediaTime()
    }

    public var isRunning: Bool { engine.isRunning }

    @discardableResult
    func ensureRunning() -> Bool {
        idleTimer?.cancel()
        idleTimer = nil
        if engine.isRunning { return true }
        guard !failed else { return false }
        engine.prepare()
        do {
            try engine.start()
            starts += 1
            renderBaseline = engine.outputNode.lastRenderTime.flatMap { $0.isHostTimeValid ? $0.hostTime : nil }
            return true
        } catch {
            return false
        }
    }

    func outputIsRendering() -> Bool {
        guard engine.isRunning, let time = engine.outputNode.lastRenderTime, time.isHostTimeValid, time.hostTime != renderBaseline else {
            return false
        }
        renderBaseline = nil
        return AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: time.hostTime) < Self.renderStallSeconds
    }

    func start(_ player: AVAudioPlayerNode, persists: Bool, wanted: @escaping () -> Bool) {
        if offline || (pendingStarts.isEmpty && outputIsRendering()) {
            player.play()
            return
        }
        pendingStarts.append(PendingStart(player: player, persists: persists, began: CACurrentMediaTime(), wanted: wanted))
        pollStarts(slowly: false)
    }

    private func pollStarts(slowly: Bool) {
        guard startPoll == nil || pollsSlowly != slowly else { return }
        startPoll?.cancel()
        pollsSlowly = slowly
        let interval = slowly ? Self.startRetrySeconds : 0.004
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in self?.servicePendingStarts() }
        startPoll = timer
        timer.resume()
    }

    private func servicePendingStarts() {
        pendingStarts.removeAll { $0.player.engine !== engine || !$0.wanted() }
        if outputIsRendering() {
            let ready = pendingStarts
            pendingStarts.removeAll()
            for start in ready where start.wanted() { start.player.play() }
        }
        let now = CACurrentMediaTime(), stopped = !engine.isRunning
        let waiting = pendingStarts.count
        pendingStarts.removeAll { !$0.persists && (stopped || now - $0.began > Self.startWaitSeconds) }
        droppedStarts += waiting - pendingStarts.count
        guard !pendingStarts.isEmpty else {
            startPoll?.cancel()
            startPoll = nil
            return
        }
        if stopped, ensureRunning() { restarted = now }
        let latest = pendingStarts.reduce(restarted) { max($0, $1.began) }
        pollStarts(slowly: !engine.isRunning || now - latest > Self.startWaitSeconds)
    }

    func noteIdle() {
        guard !offline, engine.isRunning, idleTimer == nil, !isNeeded else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + idleStopSeconds)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.idleTimer = nil
            if !self.isNeeded { self.engine.pause() }
        }
        idleTimer = timer
        timer.resume()
    }

    func noteBusy() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    func reconfigure() {
        let current = engine.isRunning ? starts : .max
        if isNeeded { ensureRunning() }
        for member in members.values { member.session?.restartSounds(startedBefore: current) }
    }

    @discardableResult
    public func pump(frames: Int) -> Bool {
        guard offline, !failed else { return false }
        if !engine.isRunning {
            engine.prepare()
            guard (try? engine.start()) != nil else { return false }
        }
        let chunk = renderBuffer ?? AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: engine.manualRenderingMaximumFrameCount)!
        renderBuffer = chunk
        var done = 0
        while done < frames {
            let n = min(Int(engine.manualRenderingMaximumFrameCount), Self.offlineChunk, frames - done)
            guard (try? engine.renderOffline(AVAudioFrameCount(n), to: chunk)) == .success, chunk.frameLength > 0 else { return false }
            done += Int(chunk.frameLength)
            renderedFrames += Int(chunk.frameLength)
            serviceStreams()
        }
        return true
    }

    public func render(frames: Int) -> AVAudioPCMBuffer? {
        guard offline, !failed else { return nil }
        if !engine.isRunning {
            engine.prepare()
            guard (try? engine.start()) != nil else { return nil }
        }
        let capacity = engine.manualRenderingMaximumFrameCount
        let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: AVAudioFrameCount(frames))!
        let chunk = renderBuffer ?? AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: capacity)!
        renderBuffer = chunk
        var done = 0
        while done < frames {
            let n = min(Int(capacity), Self.offlineChunk, frames - done)
            guard (try? engine.renderOffline(AVAudioFrameCount(n), to: chunk)) == .success else { return nil }
            let got = Int(chunk.frameLength)
            for c in 0..<Int(out.format.channelCount) {
                let src = chunk.floatChannelData![c], dst = out.floatChannelData![c]
                for i in 0..<got { dst[done + i] = src[i] }
            }
            done += got
            renderedFrames += got
            serviceStreams()
            if got == 0 { break }
        }
        out.frameLength = AVAudioFrameCount(done)
        return out
    }
}

public struct LoomAudioStats {
    public var plays = 0
    public var steals = 0
    public var drops = 0
    public var voicesCreated = 0
    public var activeVoices = 0
    public var updates = 0
    public var lastUpdateMicros = 0.0
    public var maxUpdateMicros = 0.0
    public init() {}
}

final class LoomAudioVoice {
    let player = AVAudioPlayerNode()
    let stream: LoomAudioStream
    let spatial: Bool
    var is3D = false
    var active = false
    var loop = false
    var clip: LoomAudioClip?
    var key = ""
    weak var element: AnyObject?
    var position: SIMD3<Float>?
    var positional = false
    var volume: Float = 1
    var pan: Float = 0
    var pitch: Float = 1
    var gain: Float = 1
    var ends = 0.0
    var began = 0.0
    var remaining = 0.0
    var serial = 0
    var fadeStart = 0.0
    var fadeLength = 0.0
    var fadeFrom: Float = 1
    var fading = false
    var range: Float = 0
    var appliedVolume: Float = -1
    var appliedPan: Float = -2
    var appliedPoint = SIMD3<Float>(.nan, .nan, .nan)
    var startRequest = 0
    var engineStart = 0

    init(spatial: Bool, format: AVAudioFormat, offline: Bool) {
        self.spatial = spatial
        stream = LoomAudioStream(player: player, format: format, offline: offline)
    }

    func halt() {
        startRequest += 1
        stream.stop()
    }
}

public final class LoomAudioSession {
    public struct Settings: Equatable {
        public var master: Float = 1
        public var music: Float = 1
        public var effects: Float = 1
        public var maxVoices = 32
        public var maxVolume: Float = 1
        public var range: Float = 0
        public var rolloff: Float = 1
        public var hrtf = false
        public var allowsMusic = true
        public init() {}
    }

    public let engine: LoomAudioEngine
    public internal(set) var settings = Settings()
    public private(set) var stats = LoomAudioStats()
    public private(set) var paused = false
    private(set) var userPaused = false
    private(set) var gamePaused = false
    private(set) var hidden = false
    let mixer = AVAudioMixerNode()
    let effects = AVAudioMixerNode()
    let musicMixer = AVAudioMixerNode()
    var environment: AVAudioEnvironmentNode?
    var voices: [LoomAudioVoice] = []
    var decks: [LoomAudioVoice] = []
    var deck = 0
    var musicName = ""
    var musicTarget: Float = 1
    var musicLoop = true
    var musicFade: (start: Double, length: Double, from: [Float], to: [Float])?
    var listener2D = SIMD3<Float>(0, 0, 0)
    var listener3D = LoomAudioListener(position: .zero, forward: SIMD3(0, 0, -1), up: SIMD3(0, 1, 0))
    var serial = 0
    var attached = false
    var closed = false
    var mainBus: AVAudioNodeBus = 0
    var mixerLinked = false
    var effectsLinked = false
    var musicLinked = false
    static let voiceLimit = 32
    static let deckCount = 2
    private var mixerInputs = LoomAudioInputs(count: 2)
    private var effectsInputs = LoomAudioInputs(count: LoomAudioSession.voiceLimit + 1)
    private var musicInputs = LoomAudioInputs(count: LoomAudioSession.deckCount)
    private var environmentInputs = LoomAudioInputs(count: LoomAudioSession.voiceLimit)
    var pausedAt = 0.0
    private var timelineNow: Double { paused ? pausedAt : engine.now }
    public var position: ((AnyObject) -> SIMD3<Float>?)?
    public var is3D: ((AnyObject) -> Bool)?

    public init(engine: LoomAudioEngine = .shared) {
        self.engine = engine
        engine.join(self)
        engine.addService(self) { [weak self] in self?.serviceStreams() }
    }

    private func load(_ v: LoomAudioVoice, _ clip: LoomAudioClip, loop: Bool, from offset: Double = 0) {
        v.engineStart = engine.starts
        v.stream.start(clip, loop: loop, from: offset)
    }

    private func startPlayer(_ v: LoomAudioVoice) {
        v.startRequest += 1
        let request = v.startRequest
        engine.start(v.player, persists: v.loop || decks.contains { $0 === v }) { [weak self, weak v] in
            guard let self, let v else { return false }
            return !self.closed && !self.paused && v.active && v.startRequest == request
        }
    }

    private func serviceStreams() {
        for v in voices where v.active { v.stream.service() }
        for d in decks where d.active { d.stream.service() }
    }

    public var streamBufferBytes: Int {
        (voices + decks).reduce(0) { $0 + $1.stream.bufferBytes }
    }

    deinit {
        if !closed { teardown() }
    }

    public func close() {
        guard !closed else { return }
        teardown()
    }

    private func teardown() {
        closed = true
        defer { engine.leave(self) }
        engine.removeService(self)
        guard attached else { return }
        let e = engine.engine
        for v in voices + decks {
            v.halt()
            e.detach(v.player)
        }
        if let environment { e.detach(environment) }
        e.detach(effects)
        e.detach(musicMixer)
        e.detach(mixer)
        if mixerLinked { engine.releaseMainBus(mainBus) }
        voices.removeAll()
        decks.removeAll()
        attached = false
    }

    func attach() -> Bool {
        guard !closed else { return false }
        if !attached {
            let e = engine.engine
            e.attach(mixer)
            e.attach(effects)
            e.attach(musicMixer)
            attached = true
            applyVolumes()
        }
        return engine.ensureRunning()
    }

    private func linkEffects() {
        guard !effectsLinked else { return }
        effectsLinked = true
        engine.engine.connect(effects, to: mixer, fromBus: 0, toBus: mixerInputs.takeHighest(), format: LoomAudioEngine.stereoFormat)
        linkMixer()
    }

    private func linkMusic() {
        guard !musicLinked else { return }
        musicLinked = true
        engine.engine.connect(musicMixer, to: mixer, fromBus: 0, toBus: mixerInputs.takeHighest(), format: LoomAudioEngine.stereoFormat)
        linkMixer()
    }

    private func linkMixer() {
        guard !mixerLinked else { return }
        mixerLinked = true
        mainBus = engine.connectToMain(mixer)
    }

    func applyVolumes() {
        mixer.outputVolume = paused ? 0 : min(settings.master, settings.maxVolume)
        effects.outputVolume = settings.effects
        musicMixer.outputVolume = settings.music
    }

    public func update(settings new: Settings) {
        let old = settings
        settings = new
        if attached { applyVolumes() }
        if let environment, old.range != new.range || old.rolloff != new.rolloff { configure(environment) }
        if old.hrtf != new.hrtf {
            for v in voices where v.spatial && v.is3D { v.player.renderingAlgorithm = new.hrtf ? .HRTFHQ : .equalPowerPanning }
        }
    }

    private func configure(_ env: AVAudioEnvironmentNode) {
        let p = env.distanceAttenuationParameters
        p.distanceAttenuationModel = .inverse
        p.referenceDistance = 1
        p.maximumDistance = settings.range > 0 ? settings.range : 60
        p.rolloffFactor = max(0, settings.rolloff)
        env.reverbParameters.enable = false
    }

    private func connectSpatial(_ player: AVAudioPlayerNode) {
        let e = engine.engine
        if let environment {
            e.connect(player, to: environment, fromBus: 0, toBus: environmentInputs.takeHighest(), format: LoomAudioEngine.monoFormat)
            return
        }
        let env = AVAudioEnvironmentNode()
        e.attach(env)
        e.connect(player, to: env, fromBus: 0, toBus: environmentInputs.takeHighest(), format: LoomAudioEngine.monoFormat)
        e.connect(env, to: effects, fromBus: 0, toBus: effectsInputs.takeHighest(), format: LoomAudioEngine.stereoFormat)
        linkEffects()
        configure(env)
        environment = env
        applyListener()
    }

    private func makeVoice(spatial: Bool) -> LoomAudioVoice {
        let v = LoomAudioVoice(spatial: spatial, format: spatial ? LoomAudioEngine.monoFormat : LoomAudioEngine.stereoFormat, offline: engine.offline)
        let e = engine.engine
        e.attach(v.player)
        if spatial {
            connectSpatial(v.player)
            v.player.renderingAlgorithm = .equalPowerPanning
        } else {
            e.connect(v.player, to: effects, fromBus: 0, toBus: effectsInputs.takeHighest(), format: LoomAudioEngine.stereoFormat)
            linkEffects()
        }
        voices.append(v)
        stats.voicesCreated += 1
        return v
    }

    private func reap(_ now: Double) {
        for v in voices where v.active && !v.loop && !paused && v.ends <= now {
            v.halt()
            v.active = false
            v.element = nil
            v.clip = nil
        }
    }

    private func acquire(spatial: Bool, clip: LoomAudioClip, limit: Int, now: Double) -> LoomAudioVoice? {
        reap(now)
        var same = 0
        var oldestSame: LoomAudioVoice?
        var free: LoomAudioVoice?
        var oldestOneShot: LoomAudioVoice?
        var active = 0
        for v in voices {
            if v.active {
                active += 1
                if v.clip === clip, !v.loop {
                    same += 1
                    if oldestSame == nil || v.serial < oldestSame!.serial { oldestSame = v }
                }
                if !v.loop, v.spatial == spatial, oldestOneShot == nil || v.serial < oldestOneShot!.serial { oldestOneShot = v }
            } else if v.spatial == spatial, free == nil {
                free = v
            }
        }
        let maxVoices = min(settings.maxVoices, Self.voiceLimit)
        if same >= max(1, limit), let victim = oldestSame {
            stats.steals += 1
            if victim.spatial == spatial { return victim }
            victim.halt()
            victim.active = false
            active -= 1
        }
        if active < maxVoices { return free ?? makeVoice(spatial: spatial) }
        if let victim = oldestOneShot {
            stats.steals += 1
            return victim
        }
        stats.drops += 1
        return nil
    }

    @discardableResult
    public func play(_ clip: LoomAudioClip, key: String = "", volume: Float = 1, pan: Float = 0, pitch: Float = 1, loop: Bool = false,
                     limit: Int = 4, element: AnyObject? = nil, at point: SIMD3<Float>? = nil, spatial3D: Bool = false, range: Float = 0, pitched: Bool? = nil) -> Bool {
        guard attach() || engine.offline else { return false }
        let now = timelineNow
        let mono = spatial3D || (pitched ?? (abs(pitch - 1) > 0.001))
        guard let v = acquire(spatial: mono, clip: clip, limit: limit, now: now) else { return false }
        engine.noteBusy()
        serial += 1
        v.serial = serial
        v.active = true
        v.loop = loop
        v.clip = clip
        v.key = key
        v.element = element
        v.position = point
        v.positional = element != nil || point != nil
        v.volume = clamp(volume, 0, 1)
        v.pan = clamp(pan, -1, 1)
        v.pitch = clamp(pitch, 0.25, 4)
        v.range = range
        v.fading = false
        v.gain = 1
        v.appliedVolume = -1
        v.appliedPan = -2
        v.appliedPoint = SIMD3(.nan, .nan, .nan)
        let rate = Double(v.pitch)
        v.ends = loop ? .infinity : now + clip.duration / rate + 0.05
        v.remaining = v.ends - now
        if v.spatial {
            let algorithm: AVAudio3DMixingRenderingAlgorithm = spatial3D && settings.hrtf ? .HRTFHQ : .equalPowerPanning
            if v.is3D != spatial3D || v.player.renderingAlgorithm != algorithm { v.player.renderingAlgorithm = algorithm }
            v.is3D = spatial3D
            v.player.rate = v.pitch
        } else {
            v.is3D = false
        }
        load(v, clip, loop: loop)
        place(v)
        if !paused { startPlayer(v) }
        stats.plays += 1
        return true
    }

    public func stop(key: String, fade: Double = 0.05) {
        let now = engine.now
        for v in voices where v.active && (v.key == key || (v.clip?.name == key)) {
            stopVoice(v, fade: fade, now: now)
        }
    }

    public func stopAll(fade: Double = 0.05) {
        let now = engine.now
        for v in voices where v.active { stopVoice(v, fade: fade, now: now) }
    }

    func stopVoice(_ v: LoomAudioVoice, fade: Double, now: Double) {
        if fade <= 0 || paused {
            v.halt()
            v.active = false
            v.element = nil
            v.clip = nil
            v.fading = false
            return
        }
        v.fading = true
        v.fadeStart = now
        v.fadeLength = fade
        v.fadeFrom = v.gain
        v.loop = false
        v.ends = now + fade
    }

    public func set(key: String, volume: Float?, pitch: Float?) {
        for v in voices where v.active && v.key == key {
            if let volume { v.volume = clamp(volume, 0, 1) }
            if let pitch {
                let old = v.pitch
                v.pitch = clamp(pitch, 0.25, 4)
                if v.spatial {
                    v.player.rate = v.pitch
                    let now = timelineNow
                    if !v.loop, !v.fading, v.ends > now {
                        v.ends = now + max(0, v.ends - 0.05 - now) * Double(old) / Double(v.pitch) + 0.05
                    }
                }
            }
            place(v)
        }
    }

    public func isPlaying(_ key: String) -> Bool {
        let now = engine.now
        for v in voices where v.active && (v.key == key || v.clip?.name == key) {
            if v.loop || paused || v.ends > now { return true }
        }
        if !musicName.isEmpty, musicName == key { return true }
        return false
    }

    public var activeVoices: Int {
        let now = engine.now
        var n = 0
        for v in voices where v.active && (v.loop || paused || v.ends > now) { n += 1 }
        return n
    }

    public var needsUpdates: Bool {
        if musicFade != nil { return true }
        for v in voices where v.active && (v.positional || v.fading) { return true }
        return false
    }

    public var hasActivity: Bool {
        if !musicName.isEmpty { return true }
        let now = timelineNow
        for v in voices where v.active && (v.loop || v.ends > now) { return true }
        return false
    }

    var needsOutput: Bool { !closed && !paused && (musicFade != nil || hasActivity) }

    public func setListener2D(_ p: SIMD3<Float>) {
        listener2D = p
    }

    public func setListener3D(_ l: LoomAudioListener) {
        guard l != listener3D else { return }
        listener3D = l
        applyListener()
    }

    private func applyListener() {
        guard let environment else { return }
        let l = listener3D
        environment.listenerPosition = AVAudio3DPoint(x: l.position.x, y: l.position.y, z: l.position.z)
        environment.listenerVectorOrientation = AVAudio3DVectorOrientation(
            forward: AVAudio3DVector(x: l.forward.x, y: l.forward.y, z: l.forward.z),
            up: AVAudio3DVector(x: l.up.x, y: l.up.y, z: l.up.z))
        for v in voices where v.active && v.spatial && !v.is3D { place(v) }
    }

    func place(_ v: LoomAudioVoice) {
        var p = v.position
        if let e = v.element, let resolve = position { p = resolve(e) }
        if v.is3D {
            apply(v, point: p ?? listener3D.position)
            apply(v, volume: v.volume * v.gain)
            return
        }
        var pan = v.pan
        var att: Float = 1
        if v.positional, let p {
            let range = v.range > 0 ? v.range : settings.range
            let d = p - listener2D
            if range > 0 {
                pan = clamp(pan + d.x / (range * 0.5), -1, 1)
                let dist = simd_length(SIMD2(d.x, d.y))
                let t = clamp(1 - dist / range, 0, 1)
                att = t * t * (3 - 2 * t)
                if settings.rolloff != 1, settings.rolloff > 0 { att = pow(att, settings.rolloff) }
            }
        }
        if v.spatial {
            let l = listener3D
            let right = simd_normalize(simd_cross(l.forward, l.up))
            let angle = pan * .pi / 2
            apply(v, point: l.position + right * sin(angle) + simd_normalize(l.forward) * cos(angle))
        } else if abs(v.appliedPan - pan) > 0.0005 {
            v.appliedPan = pan
            v.player.pan = pan
        }
        apply(v, volume: v.volume * v.gain * att)
    }

    @inline(__always) private func apply(_ v: LoomAudioVoice, volume: Float) {
        guard abs(v.appliedVolume - volume) > 0.0005 else { return }
        v.appliedVolume = volume
        v.player.volume = volume
    }

    @inline(__always) private func apply(_ v: LoomAudioVoice, point: SIMD3<Float>) {
        let d = point - v.appliedPoint
        guard !(simd_length_squared(d) < 1e-8) else { return }
        v.appliedPoint = point
        v.player.position = AVAudio3DPoint(x: point.x, y: point.y, z: point.z)
    }

    public func update() {
        let start = CACurrentMediaTime()
        let now = engine.now
        if !paused {
            for v in voices where v.active {
                if v.fading {
                    let k = Float(clamp((now - v.fadeStart) / max(0.001, v.fadeLength), 0, 1))
                    v.gain = v.fadeFrom * (1 - k)
                    if k >= 1 {
                        v.halt()
                        v.active = false
                        v.element = nil
                        v.clip = nil
                        v.fading = false
                        continue
                    }
                    place(v)
                } else if v.positional {
                    place(v)
                }
            }
            stepMusic(now)
        }
        let us = (CACurrentMediaTime() - start) * 1e6
        stats.updates += 1
        stats.lastUpdateMicros = us
        stats.maxUpdateMicros = max(stats.maxUpdateMicros, us)
    }

    private func makeDeck() -> LoomAudioVoice {
        let v = LoomAudioVoice(spatial: true, format: LoomAudioEngine.stereoFormat, offline: engine.offline)
        engine.engine.attach(v.player)
        engine.engine.connect(v.player, to: musicMixer, fromBus: 0, toBus: musicInputs.takeHighest(), format: LoomAudioEngine.stereoFormat)
        linkMusic()
        decks.append(v)
        return v
    }

    public func playMusic(_ clip: LoomAudioClip, fade: Double = 1, volume: Float = 1, loop: Bool = true) {
        guard settings.allowsMusic else { return }
        let vol = clamp(volume, 0, 1)
        endFinishedMusic(engine.now)
        if musicName == clip.name, !decks.isEmpty, decks[deck].active {
            musicTarget = vol
            if musicFade == nil { decks[deck].player.volume = vol } else { musicFade?.to[deck] = vol }
            setMusicLoop(loop)
            return
        }
        guard attach() || engine.offline else { return }
        engine.noteBusy()
        while decks.count < Self.deckCount { _ = makeDeck() }
        let now = timelineNow
        let next = decks[deck].active ? 1 - deck : deck
        let incoming = decks[next]
        incoming.clip = clip
        incoming.active = true
        incoming.loop = loop
        incoming.began = now
        incoming.ends = loop ? .infinity : now + clip.duration + 0.05
        load(incoming, clip, loop: loop)
        var from = decks.map { $0.player.volume }
        from[next] = 0
        var to: [Float] = [0, 0]
        to[next] = vol
        deck = next
        musicName = clip.name
        musicTarget = vol
        musicLoop = loop
        if fade <= 0 {
            for (i, d) in decks.enumerated() {
                d.player.volume = to[i]
                if i != next { d.halt(); d.active = false; d.clip = nil }
            }
            musicFade = nil
        } else {
            incoming.player.volume = 0
            musicFade = (now, fade, from, to)
        }
        if !paused { startPlayer(incoming) }
    }

    func setMusicLoop(_ loop: Bool) {
        endFinishedMusic(engine.now)
        guard loop != musicLoop, !musicName.isEmpty, !decks.isEmpty, let clip = decks[deck].clip, clip.duration > 0 else { return }
        let d = decks[deck]
        let now = timelineNow
        let offset = max(0, now - d.began).truncatingRemainder(dividingBy: clip.duration)
        musicLoop = loop
        d.loop = loop
        d.began = now - offset
        d.ends = loop ? .infinity : now + clip.duration - offset + 0.05
        load(d, clip, loop: loop, from: offset)
        if !paused { startPlayer(d) }
    }

    public func stopMusic(fade: Double = 1) {
        guard !decks.isEmpty, !musicName.isEmpty else { return }
        musicName = ""
        if fade <= 0 || paused {
            for d in decks { d.halt(); d.active = false; d.clip = nil; d.player.volume = 0 }
            musicFade = nil
            return
        }
        musicFade = (engine.now, fade, decks.map { $0.player.volume }, [0, 0])
    }

    public var musicVolumes: [Float] { decks.map { $0.player.volume } }

    public var currentMusic: String { musicName }

    private func stepMusic(_ now: Double) {
        if let fade = musicFade {
            let k = Float(clamp((now - fade.start) / max(0.001, fade.length), 0, 1))
            let s = k * k * (3 - 2 * k)
            for (i, d) in decks.enumerated() where i < fade.from.count {
                d.player.volume = fade.from[i] + (fade.to[i] - fade.from[i]) * s
            }
            if k >= 1 {
                musicFade = nil
                for (i, d) in decks.enumerated() where fade.to[i] == 0 && (i != deck || musicName.isEmpty) {
                    d.halt()
                    d.active = false
                    d.clip = nil
                }
            }
        }
        endFinishedMusic(now)
    }

    private func endFinishedMusic(_ now: Double) {
        if !paused, !musicName.isEmpty, !musicLoop, !decks.isEmpty, decks[deck].ends <= now {
            decks[deck].halt()
            decks[deck].active = false
            decks[deck].clip = nil
            musicName = ""
        }
    }

    public func setUserPaused(_ value: Bool) {
        userPaused = value
        refreshPause()
    }

    public func setGamePaused(_ value: Bool) {
        guard gamePaused != value else { return }
        gamePaused = value
        refreshPause()
    }

    public func setHidden(_ value: Bool) {
        guard hidden != value else { return }
        hidden = value
        refreshPause()
    }

    private func refreshPause() {
        let want = userPaused || gamePaused || hidden
        guard want != paused else { return }
        let now = engine.now
        paused = want
        if want {
            pausedAt = now
            for v in voices + decks where v.active {
                v.startRequest += 1
                v.player.pause()
            }
            engine.noteIdle()
        } else {
            let shift = now - pausedAt
            if attached { engine.ensureRunning() }
            for v in voices + decks where v.active {
                if !v.loop { v.ends += shift }
                v.began += shift
                if v.fading { v.fadeStart += shift }
                startPlayer(v)
            }
            if var fade = musicFade {
                fade.start += shift
                musicFade = fade
            }
        }
        if attached { applyVolumes() }
    }

    func restartSounds(startedBefore start: Int) {
        guard attached, !closed else { return }
        let now = timelineNow
        for v in voices where v.active && v.engineStart < start {
            if v.loop, let clip = v.clip {
                load(v, clip, loop: true)
                if !paused { startPlayer(v) }
            } else {
                v.halt()
                v.active = false
                v.clip = nil
            }
        }
        if !musicName.isEmpty, !decks.isEmpty, decks[deck].engineStart < start, let clip = decks[deck].clip {
            let d = decks[deck]
            load(d, clip, loop: musicLoop)
            d.began = now
            d.ends = musicLoop ? .infinity : now + clip.duration
            if !paused { startPlayer(d) }
        }
    }

    public func reapIdle() {
        let now = engine.now
        reap(now)
        endFinishedMusic(now)
        stats.activeVoices = activeVoices
        engine.noteIdle()
    }
}

@inline(__always) func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }
