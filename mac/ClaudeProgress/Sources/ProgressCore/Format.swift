import Foundation

// Pure text helpers (spec 2.1 - 2.3).

/// A number is valid only when it is finite.
public func finite(_ x: Double?) -> Double? {
    guard let v = x, v.isFinite else { return nil }
    return v
}

/// Whole seconds, rounded half to even (like PowerShell's [math]::Round), never negative.
func roundedSeconds(_ ms: Double) -> Int {
    guard ms.isFinite else { return 0 }
    let secs = (ms / 1000.0).rounded(.toNearestOrEven)
    let clamped = max(0.0, min(secs, 1_000_000_000.0))
    return Int(clamped)
}

/// `0s`, `59s`, `1m 00s`, `62m 05s` (no hours).
public func formatDuration(_ ms: Double) -> String {
    let t = roundedSeconds(ms)
    let m = t / 60
    if m > 0 {
        let s = t % 60
        let ss = s < 10 ? "0\(s)" : "\(s)"
        return "\(m)m \(ss)s"
    }
    return "\(t)s"
}

/// Like formatDuration, but `1m 00s` becomes `1m`.
public func formatDurationShort(_ ms: Double) -> String {
    let s = formatDuration(ms)
    if s.hasSuffix(" 00s") {
        return String(s.dropLast(4))
    }
    return s
}

public let nameSeparator = "  ·  "

/// `folder  ·  title`, where folder is the last path component of cwd (either separator).
public func chatName(cwd: String?, title: String?) -> String {
    var folder = ""
    if let raw = cwd {
        var t = raw
        while let last = t.last, last == "/" || last == "\\" {
            t.removeLast()
        }
        let parts = t.split(whereSeparator: { (c: Character) -> Bool in c == "/" || c == "\\" })
        if let lastPart = parts.last {
            folder = String(lastPart)
        }
    }
    folder = folder.trimmingCharacters(in: .whitespaces)
    if folder.isEmpty || folder.hasPrefix("scratch-") {
        folder = "No folder"
    }
    if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
        return folder + nameSeparator + t
    }
    return folder
}

/// The part of a chat name before `  ·  `.
public func chatFolder(_ name: String) -> String {
    if let r = name.range(of: nameSeparator) {
        return String(name[name.startIndex..<r.lowerBound])
    }
    return name
}

/// When Claude started waiting for the user, or nil (spec 2.2).
public func waitSince(_ s: Session, now: Double) -> Double? {
    guard let ny = s.needsYou else { return nil }
    guard let since = finite(ny.since), let t0 = finite(s.turnStartedAt) else { return nil }
    if since < t0 { return nil }
    if since > now + 5000 { return nil }
    return since
}

/// Cut a string to n characters, adding an ellipsis.
public func cutText(_ s: String, _ n: Int) -> String {
    if s.count > n {
        return String(s.prefix(n)) + "…"
    }
    return s
}

public enum Cat: String, CaseIterable, Equatable, Hashable {
    case read, edit, run, render, web, agent, other, think

    public init(raw: String?) {
        if let r = raw, let c = Cat(rawValue: r) {
            self = c
        } else {
            self = .other
        }
    }

    public var displayName: String {
        switch self {
        case .read: return "Reading"
        case .edit: return "Editing"
        case .run: return "Running"
        case .render: return "Rendering"
        case .web: return "Web"
        case .agent: return "Agent"
        case .other: return "Other"
        case .think: return "Thinking"
        }
    }
}

public func categoryName(_ c: Cat) -> String {
    return c.displayName
}

/// Colour roles the views map to the theme.
public enum Tone: Equatable {
    case text, sub, muted, accent, done, fail, wait, failText, noticeText
    case cat(Cat)
}
