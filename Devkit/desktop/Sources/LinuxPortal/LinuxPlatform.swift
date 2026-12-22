import Foundation
import PlatformLinux
import PlatformServices

public final class LinuxPlatform: PlatformServicing {
    private let base: PlatformServicing
    public let filePanels: PlatformFilePanels
    public let notifications: PlatformNotifications
    public let workspace: PlatformWorkspace
    public let screens: PlatformScreens
    public var accessibility: PlatformAccessibility { base.accessibility }
    public var pasteboard: PlatformPasteboard { base.pasteboard }
    public var cursor: PlatformCursor { base.cursor }
    public var haptics: PlatformHaptics { base.haptics }
    public var sounds: PlatformSounds { base.sounds }
    public var sharing: PlatformSharing { base.sharing }
    public var application: PlatformApplication { base.application }
    public var input: PlatformInput { base.input }
    public var glass: PlatformGlassFactory { base.glass }
    public var mapSnapshots: PlatformMapSnapshots { base.mapSnapshots }
    public var mediaControls: PlatformMediaControls { base.mediaControls }
    public var location: PlatformLocation { base.location }
    public var userVerification: PlatformUserVerification { base.userVerification }
    public var fonts: PlatformFonts { base.fonts }
    public var compositor: PlatformCompositor { base.compositor }
    public var geocoder: PlatformGeocoder { base.geocoder }
    public var biometricsAvailable: Bool { base.biometricsAvailable }
    public var passkeys: PlatformPasskeys { base.passkeys }

    init(portal: (PortalBus & PortalWorkspaceBus)?, notifications: DesktopNotificationBus?, monitors: LinuxDisplaySource?) {
        base = Platform.current
        workspace = portal.map { [base] in PortalWorkspace(bus: $0, base: base.workspace) } ?? base.workspace
        filePanels = portal.map { PortalFilePanels(bus: $0) } ?? base.filePanels
        self.notifications = notifications.map { DesktopNotificationCenter(bus: $0) } ?? base.notifications
        screens = monitors.map { LinuxScreens(source: $0) } ?? base.screens
    }

    public func pasteboard(named name: String) -> PlatformPasteboard { base.pasteboard(named: name) }
    public func isolatedService(_ helper: IsolatedHelper) -> IsolatedService { base.isolatedService(helper) }
    public func distanceString(meters: Double) -> String { base.distanceString(meters: meters) }

    @discardableResult public static func install() -> Bool {
        let portal = HostPortalBus.connect()
        let notifications = HostNotificationBus.connect()
        let monitors = HostMonitors.connect()
        guard portal != nil || notifications != nil || monitors != nil else { return false }
        Platform.install(LinuxPlatform(portal: portal, notifications: notifications, monitors: monitors))
        return true
    }
}
