import CLoomHost
import Foundation
import PlatformLinux
import PlatformServices

public final class HostStatusBus: StatusNotifierBus {
    private static let lock = NSLock()
    private static var connected: HostStatusBus?

    private let lock = NSLock()
    private let calls = DispatchQueue(label: "loom.tray")
    private var lastObserver: UInt64 = 0
    private var handlers: [UInt64: (StatusNotifierEvent) -> Void] = [:]
    private var numbers: [String: Int32] = [:]
    private var names: [Int32: String] = [:]

    init() {}

    public static func connect() -> HostStatusBus? {
        lock.withLock {
            if let connected { return connected }
            let bus = HostStatusBus()
            guard loom_tray_connect({ kind, id in HostStatusBus.lock.withLock { HostStatusBus.connected }?.receive(kind, id: id) }) else { return nil }
            connected = bus
            return bus
        }
    }

    public func observe(_ handler: @escaping (StatusNotifierEvent) -> Void) -> PlatformObservation {
        let id = lock.withLock {
            lastObserver += 1
            handlers[lastObserver] = handler
            return lastObserver
        }
        return PlatformBlockObservation { [weak self] in self?.lock.withLock { self?.handlers[id] = nil } }
    }

    public func register(_ item: StatusNotifierItemDescriptor, reply: @escaping (Bool) -> Void) {
        calls.async {
            self.publish(item)
            let accepted = loom_tray_register()
            HostMainQueue.async { reply(accepted) }
        }
    }

    public func update(_ item: StatusNotifierItemDescriptor) {
        calls.async { self.publish(item) }
    }

    public func remove() {
        calls.async { loom_tray_withdraw() }
    }

    private func publish(_ item: StatusNotifierItemDescriptor) {
        var separators = 0
        add(item.menu, to: 0, separators: &separators)
        loom_tray_publish(item.id, item.title, item.iconName ?? "", item.tooltip)
    }

    private func add(_ items: [PlatformStatusMenuItem], to parent: Int32, separators: inout Int) {
        for item in items {
            if item.isSeparator {
                separators += 1
                loom_tray_separator(number("separator \(separators)", nil), parent)
            } else {
                let id = number("\(parent) item \(item.id)", item.id)
                loom_tray_command(id, parent, item.title.replacingOccurrences(of: "_", with: "__"), item.isChecked, item.isEnabled)
                add(item.children, to: id, separators: &separators)
            }
        }
    }

    private func number(_ key: String, _ name: String?) -> Int32 {
        lock.withLock {
            if let number = numbers[key] { return number }
            let number = Int32(numbers.count + 1)
            numbers[key] = number
            names[number] = name
            return number
        }
    }

    func receive(_ kind: UInt32, id: Int32) {
        if kind == 5 { Self.lock.withLock { Self.connected = nil } }
        let event: StatusNotifierEvent? = switch kind {
        case 0: .watcherAvailable
        case 1, 5: .watcherLost
        case 2: .activated
        case 3: .secondaryActivated
        default: lock.withLock { names[id] }.map { .menuItem($0) }
        }
        guard let event else { return }
        HostMainQueue.async {
            self.lock.withLock { Array(self.handlers.values) }.forEach { $0(event) }
        }
    }
}
