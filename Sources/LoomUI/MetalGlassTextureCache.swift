struct LoomTextureCache<Value> {
    struct Entry {
        var value: Value
        var bytes: Int
        var used: Int
        var order: Int
    }

    let floor: Int
    private(set) var entries: [String: Entry] = [:]
    private(set) var bytes = 0
    private var serial = 0
    private var pending: Set<Int> = []
    private var order = 0
    private var passBytes = 0
    private var lastPassBytes = 0
    private var passStart = 0

    init(floor: Int) { self.floor = floor }

    var budget: Int { max(floor, 2 * max(passBytes, lastPassBytes)) }

    var count: Int { entries.count }

    mutating func beginPass() {
        if passBytes > 0 { lastPassBytes = passBytes }
        passBytes = 0
        passStart = order
    }

    mutating func value(_ key: String) -> Value? {
        guard var e = entries[key] else { return nil }
        if e.order <= passStart { passBytes += e.bytes }
        order += 1
        e.order = order
        e.used = serial
        entries[key] = e
        return e.value
    }

    mutating func insert(_ key: String, _ value: Value, bytes size: Int) -> [Value] {
        var evicted: [Value] = []
        if let old = entries.removeValue(forKey: key) {
            bytes -= old.bytes
            evicted.append(old.value)
        }
        order += 1
        entries[key] = Entry(value: value, bytes: size, used: serial, order: order)
        bytes += size
        passBytes += size
        guard bytes > budget else { return evicted }
        let idle = pending.min() ?? serial
        for (k, e) in entries.filter({ $0.value.used < idle }).sorted(by: { $0.value.order < $1.value.order }) {
            entries[k] = nil
            bytes -= e.bytes
            evicted.append(e.value)
            if bytes <= budget { break }
        }
        return evicted
    }

    mutating func submit() -> Int {
        let s = serial
        pending.insert(s)
        serial += 1
        return s
    }

    mutating func complete(_ s: Int) {
        pending.remove(s)
    }

    mutating func removeIdle() -> [Value] {
        let idle = pending.min() ?? serial
        var evicted: [Value] = []
        for (k, e) in entries where e.used < idle {
            entries[k] = nil
            bytes -= e.bytes
            evicted.append(e.value)
        }
        if entries.isEmpty {
            passBytes = 0
            lastPassBytes = 0
        }
        return evicted
    }
}
