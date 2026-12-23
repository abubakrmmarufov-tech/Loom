import CLoomHost
import Foundation
import PlatformLinux

enum HostMainQueue {
    static var wake: () -> Void = { loom_host_signal() }

    static func async(_ work: @escaping () -> Void) {
        DispatchQueue.main.async(execute: work)
        wake()
    }
}

extension PortalFilePanels {
    convenience init(bus: PortalBus) { self.init(bus: bus, deliver: HostMainQueue.async) }
}

extension PortalLocation {
    convenience init(bus: PortalLocationBus) { self.init(bus: bus, deliver: HostMainQueue.async) }
}

extension PortalCapturePermissions {
    convenience init(bus: PortalCameraBus) { self.init(bus: bus, deliver: HostMainQueue.async) }
}

extension DesktopNotificationCenter {
    convenience init(bus: DesktopNotificationBus) { self.init(bus: bus, deliver: HostMainQueue.async) }
}
