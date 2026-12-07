import Foundation

// The estimate table (spec 2.4). Lives in the view model across refreshes;
// cleared whenever no session is working.

public struct EstimateEntry: Equatable {
    public var value: Double
    public var original: Double
    public var bumps: Int
}

public struct Notice: Equatable {
    public var text: String
    public var until: Double
}

public struct EstimateResult: Equatable {
    public var value: Double
    public var original: Double
    public var bumps: Int
    public var notice: Notice?
}

public struct EstimateStore {
    public private(set) var entries: [String: EstimateEntry] = [:]
    /// The latest "running long" notice per group (a session id).
    public private(set) var notices: [String: Notice] = [:]

    public init() {}

    public mutating func clear() {
        entries.removeAll()
        notices.removeAll()
    }

    public func entry(_ id: String) -> EstimateEntry? {
        return entries[id]
    }

    /// Overwrites the value of an entry (bumps unchanged).
    public mutating func setValue(id: String, value: Double) {
        if var e = entries[id] {
            e.value = value
            entries[id] = e
        }
    }

    public func notice(group: String, now: Double) -> Notice? {
        guard let n = notices[group], n.until > now else { return nil }
        return n
    }

    /// nil when there is no usable base ("learning").
    public mutating func estimate(id: String, spent: Double, base: Double?, label: String?, now: Double, group: String? = nil) -> EstimateResult? {
        guard let b = finite(base), b >= 1500 else { return nil }
        var e: EstimateEntry
        if let existing = entries[id] {
            e = existing
        } else {
            e = EstimateEntry(value: b, original: b, bumps: 0)
        }
        var notice: Notice? = nil
        if spent >= e.value * 0.95 {
            let old = e.value
            e.value = spent * 1.35 + 3000
            e.bumps += 1
            if let l = label {
                let text = "↻ \(l) is running long (usually \(formatDuration(e.original))). Added +\(formatDuration(e.value - old)), about \(formatDuration(e.value - spent)) left now."
                let n = Notice(text: text, until: now + 7000)
                notice = n
                if let g = group {
                    notices[g] = n
                }
            }
        }
        entries[id] = e
        return EstimateResult(value: e.value, original: e.original, bumps: e.bumps, notice: notice)
    }
}
