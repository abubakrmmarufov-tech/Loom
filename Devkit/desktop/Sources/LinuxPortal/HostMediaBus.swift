import CLoomHost
import Foundation
import PlatformLinux
import PlatformServices

public final class HostMediaBus: MprisBus {
    private static let lock = NSLock()
    private static var connected: HostMediaBus?

    private let lock = NSLock()
    private let calls = DispatchQueue(label: "loom.player")
    private var lastObserver: UInt64 = 0
    private var handlers: [UInt64: (MprisEvent) -> Void] = [:]
    private weak var player: MprisMediaControls?

    init() {}

    public static func connect() -> HostMediaBus? {
        lock.withLock {
            if let connected { return connected }
            let bus = HostMediaBus()
            guard loom_player_connect(
                { HostMediaBus.current?.position ?? 0 },
                { kind, value, track in HostMediaBus.current?.receive(kind, value: value, track: String(cString: track)) }
            ) else { return nil }
            connected = bus
            return bus
        }
    }

    public func makeControls() -> MprisMediaControls {
        let controls = MprisMediaControls(bus: self)
        lock.withLock { player = controls }
        return controls
    }

    public func observe(_ handler: @escaping (MprisEvent) -> Void) -> PlatformObservation {
        let id = lock.withLock {
            lastObserver += 1
            handlers[lastObserver] = handler
            return lastObserver
        }
        return PlatformBlockObservation { [weak self] in self?.lock.withLock { self?.handlers[id] = nil } }
    }

    public func export(_ player: MprisPlayer, reply: @escaping (Bool) -> Void) {
        calls.async {
            Self.publish(player)
            let accepted = loom_player_register()
            HostMainQueue.async { reply(accepted) }
        }
    }

    public func update(_ player: MprisPlayer, changed: Set<MprisProperty>) {
        calls.async { Self.publish(player) }
    }

    public func seeked(to position: Int64) {
        calls.async { loom_player_seeked(position) }
    }

    public func withdraw() {
        calls.async { loom_player_withdraw() }
    }

    private static var current: HostMediaBus? { lock.withLock { connected } }

    private var position: Int64 { lock.withLock { player }?.position ?? 0 }

    private static func publish(_ player: MprisPlayer) {
        let metadata = player.metadata
        metadata.artists.forEach { loom_player_artist($0) }
        loom_player_publish(player.status.rawValue, player.rate, metadata.trackID, metadata.length ?? -1, metadata.title, player.canGoNext, player.canGoPrevious, player.canSeek)
    }

    func receive(_ kind: UInt32, value: Int64, track: String) {
        let event: MprisEvent = switch kind {
        case 0: .play
        case 1: .pause
        case 2: .playPause
        case 3: .stop
        case 4: .next
        case 5: .previous
        case 6: .seek(offset: value)
        case 7: .setPosition(trackID: track, position: value)
        default: .busLost
        }
        if event == .busLost { Self.lock.withLock { Self.connected = nil } }
        HostMainQueue.async {
            self.lock.withLock { Array(self.handlers.values) }.forEach { $0(event) }
        }
    }
}
