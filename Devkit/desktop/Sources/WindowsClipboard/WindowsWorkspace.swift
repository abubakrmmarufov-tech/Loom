#if LOOM_PLATFORM_SERVICES
import Foundation
import PlatformServices
#if os(Windows)
import CLoomHost
#endif

public final class WindowsWorkspace: PlatformWorkspace {
    private let base: PlatformWorkspace
    private let select: ([String], String) -> Bool
    private let openFolder: (String) -> Void

    public init(base: PlatformWorkspace,
                select: @escaping ([String], String) -> Bool = WindowsWorkspace.explorerSelect,
                openFolder: @escaping (String) -> Void = WindowsWorkspace.explorerOpen) {
        self.base = base
        self.select = select
        self.openFolder = openFolder
    }

    public func activateFileViewerSelecting(_ urls: [URL]) {
        var order: [String] = []
        var folders: [String: (path: String, files: [String])] = [:]
        for url in urls where url.isFileURL && !url.path.isEmpty {
            let file = url.standardizedFileURL
            let parent = file.deletingLastPathComponent()
            let key = parent.path.lowercased()
            if folders[key] == nil {
                order.append(key)
                folders[key] = (parent.path, [])
            }
            folders[key]?.files.append(file.path)
        }
        for key in order {
            guard let group = folders[key], !group.files.isEmpty else { continue }
            if !select(group.files, group.path) {
                openFolder(group.path)
            }
        }
    }

    public static func explorerSelect(_ files: [String], folder: String) -> Bool {
        guard !files.isEmpty else { return false }
        return shellReveal(files, folder: folder)
    }

    public static func explorerOpen(_ folder: String) {
        _ = shellReveal([], folder: folder)
    }

    private static func shellReveal(_ files: [String], folder: String) -> Bool {
#if os(Windows)
        return loom_workspace_reveal(folder, files.joined(separator: "\n"))
#else
        return false
#endif
    }

    public func runningApplication(processIdentifier: Int32) -> PlatformRunningApplication? { base.runningApplication(processIdentifier: processIdentifier) }
    public var frontmostApplication: PlatformRunningApplication? { base.frontmostApplication }
    @discardableResult public func open(_ url: URL) -> Bool { base.open(url) }
    public func open(_ urls: [URL], withApplicationAt application: URL) { base.open(urls, withApplicationAt: application) }
    @discardableResult public func openFile(_ path: String) -> Bool { base.openFile(path) }
    public func setIcon(_ image: PlatformApplicationIcon?, forFile path: String) -> Bool { base.setIcon(image, forFile: path) }
    public func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? { base.urlForApplication(withBundleIdentifier: bundleIdentifier) }
    public func urlForApplication(toOpen url: URL) -> URL? { base.urlForApplication(toOpen: url) }
    public func iconImage(forFile path: String, pixelSize: CGSize) -> PlatformImage? { base.iconImage(forFile: path, pixelSize: pixelSize) }
    public func iconImage(forFileExtension fileExtension: String, pixelSize: CGSize) -> PlatformImage? { base.iconImage(forFileExtension: fileExtension, pixelSize: pixelSize) }
    public func recycle(_ urls: [URL], completion: (([URL: URL], Error?) -> Void)?) { base.recycle(urls, completion: completion) }
    public func launchApplication(at url: URL, activates: Bool, addsToRecentItems: Bool) { base.launchApplication(at: url, activates: activates, addsToRecentItems: addsToRecentItems) }
    public func observe(_ event: PlatformWorkspaceEvent, _ handler: @escaping () -> Void) -> PlatformObservation { base.observe(event, handler) }
}
#endif
