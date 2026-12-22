import CLoomHost
import Foundation
import PlatformLinux
import PlatformServices

final class HostMonitors: LinuxDisplaySource {
    private static let lock = NSLock()
    private static var listed: [LinuxMonitor] = []
    private static var changed: (() -> Void)?

    private init() {}

    static func connect() -> HostMonitors? {
        loom_monitors_observe { HostMonitors.lock.withLock { HostMonitors.changed }?() } ? HostMonitors() : nil
    }

    func currentMonitors() -> [LinuxMonitor] {
        Self.lock.withLock {
            Self.listed = []
            loom_monitors_list { name, found in
                HostMonitors.listed.append(LinuxMonitor(
                    name: String(cString: name), geometry: LinuxRect(found.bounds), workArea: LinuxRect(found.work),
                    scale: found.scale, refreshRate: found.refresh, isPrimary: found.primary))
            }
            return Self.listed
        }
    }

    func observeDisplayChanges(_ handler: @escaping () -> Void) -> PlatformObservation {
        Self.lock.withLock { Self.changed = handler }
        return PlatformBlockObservation { HostMonitors.lock.withLock { HostMonitors.changed = nil } }
    }
}

private extension LinuxRect {
    init(_ area: LoomArea) { self.init(x: area.x, y: area.y, width: area.width, height: area.height) }
}
