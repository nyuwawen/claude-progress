import Foundation

// Notes: what is left in the window after a long job ends (spec 2.12).

public enum NoteKind: String, Equatable, CaseIterable {
    case done, failed, error

    public var tone: Tone {
        switch self {
        case .done: return .done
        case .failed: return .fail
        case .error: return .wait
        }
    }
}

public struct Note: Equatable, Identifiable {
    public var id: String
    public var sessionId: String?
    public var kind: NoteKind
    public var line1: String
    public var line2: String
    public var mini: String
    /// When the note was added (epoch ms).
    public var at: Double
    /// Folder and kind of every job in this note (more than one for a group).
    public var parts: [NotePart]

    public init(id: String, sessionId: String?, kind: NoteKind, line1: String, line2: String, mini: String, at: Double, parts: [NotePart]) {
        self.id = id
        self.sessionId = sessionId
        self.kind = kind
        self.line1 = line1
        self.line2 = line2
        self.mini = mini
        self.at = at
        self.parts = parts
    }
}

public struct NotePart: Equatable {
    public var folder: String
    public var kind: NoteKind

    public init(folder: String, kind: NoteKind) {
        self.folder = folder
        self.kind = kind
    }
}

public func errorNames(_ code: String?) -> (long: String, short: String) {
    switch code ?? "" {
    case "rate_limit": return ("Rate limit reached", "Rate limit")
    case "authentication_failed": return ("Signed out of Claude", "Signed out")
    case "oauth_org_not_allowed": return ("Not allowed by your organization", "Not allowed")
    case "account_on_hold": return ("Account on hold", "Account on hold")
    case "billing_error": return ("A billing problem", "Billing")
    case "invalid_request": return ("The request was refused", "Refused")
    case "model_not_found": return ("Model not available", "No model")
    case "server_error": return ("Claude's servers had a problem", "Server error")
    case "max_output_tokens": return ("The reply got too long", "Reply too long")
    case "cloud_credential_error": return ("Cloud sign-in failed", "Sign-in")
    default: return ("Claude hit an error", "Error")
    }
}

/// The note for a finished job, or nil when the job was too short to need one.
public func jobNotice(id: String, session s: Session) -> Note? {
    var took: Double
    if let l = finite(s.lastTurnMs), l >= 0 {
        took = l
    } else {
        let f = finite(s.finishedAt) ?? 0
        let st = finite(s.lastTurnStartedAt) ?? f
        took = f - st - (finite(s.pausedMs) ?? 0)
    }
    took = max(0, took)
    let folder = chatFolder(chatName(cwd: s.cwd, title: s.title))
    let at = finite(s.finishedAt) ?? 0
    if endedOnValid(s) {
        guard took >= 30_000 else { return nil }
        let names = errorNames(s.endedOn?.error)
        return Note(id: id, sessionId: id, kind: .error,
                    line1: "Stopped" + nameSeparator + folder,
                    line2: names.long + nameSeparator + "after " + formatDuration(took),
                    mini: "Stopped" + nameSeparator + folder + nameSeparator + names.short,
                    at: at, parts: [NotePart(folder: folder, kind: .error)])
    }
    if let failed = ownLastFailedStep(s) {
        guard took >= 30_000 else { return nil }
        let label = failed.label ?? failed.key ?? "a step"
        return Note(id: id, sessionId: id, kind: .failed,
                    line1: "Failed" + nameSeparator + folder,
                    line2: "Last step failed: " + label + nameSeparator + formatDuration(took),
                    mini: "Failed" + nameSeparator + folder,
                    at: at, parts: [NotePart(folder: folder, kind: .failed)])
    }
    guard took >= 120_000 else { return nil }
    let f = s.log.filter { $0.ok == false }.count
    var line2 = "Took " + formatDuration(took) + nameSeparator + "\(s.log.count) steps"
    if f == 1 {
        line2 += nameSeparator + "1 step failed"
    } else if f > 1 {
        line2 += nameSeparator + "\(f) steps failed"
    }
    return Note(id: id, sessionId: id, kind: .done,
                line1: "Done" + nameSeparator + folder,
                line2: line2,
                mini: "Done" + nameSeparator + folder + nameSeparator + formatDuration(took),
                at: at, parts: [NotePart(folder: folder, kind: .done)])
}

/// The note for a background command that ran 30 s or more and ended.
public func bgNotice(sessionId: String, session s: Session, shown x: ShownBg) -> Note? {
    guard !x.running else { return nil }
    let start = finite(x.bg.startedAt) ?? x.info.at
    let took = max(0, x.info.at - start)
    guard took >= 30_000 else { return nil }
    let folder = chatFolder(chatName(cwd: s.cwd, title: s.title))
    let code = x.info.exit ?? 0
    let ok = code == 0
    let label = x.bg.label ?? x.bg.detail ?? "Background command"
    let line1 = (ok ? "Finished in the background" : "Failed in the background") + nameSeparator + folder
    var line2 = label + nameSeparator + formatDuration(took)
    if !ok {
        line2 += nameSeparator + "exit code \(code)"
    }
    let kind: NoteKind = ok ? .done : .failed
    return Note(id: "bg-" + x.id, sessionId: nil, kind: kind, line1: line1, line2: line2, mini: line1,
                at: x.info.at, parts: [NotePart(folder: folder, kind: kind)])
}

/// Keeps the notes shown in the window. Not used in demo mode.
public final class NotesEngine {
    public private(set) var notes: [Note] = []   // newest first
    public let appStart: Double
    private var seen: [String: Double] = [:]
    private var seenBg: Set<String> = []
    private var held: [String: Note] = [:]
    private var counter = 0
    private var cleared: [Note] = []
    public private(set) var clearedUntil: Double = 0

    public init(appStart: Double) {
        self.appStart = appStart
    }

    public func undoAvailable(now: Double) -> Bool {
        return clearedUntil > now && !cleared.isEmpty
    }

    public func dismiss(id: String) {
        notes.removeAll { $0.id == id }
    }

    public func dismissNewest() {
        if !notes.isEmpty {
            notes.removeFirst()
        }
    }

    public func clearAll(now: Double) {
        cleared = notes
        notes = []
        clearedUntil = now + 5000
    }

    public func undoClear(now: Double) {
        if undoAvailable(now: now) {
            notes = cleared + notes
        }
        cleared = []
        clearedUntil = 0
    }

    /// Updates notes from state; returns the notes added in this refresh (ungrouped).
    public func update(state: ProgressState, now: Double, cardIds: Set<String>, shownBg: [String: [ShownBg]]) -> [Note] {
        var added: [Note] = []
        // done notes expire after an hour
        notes.removeAll { $0.kind == .done && now - $0.at > 3_600_000 }
        for (k, t) in seen where now - t > 86_400_000 {
            seen.removeValue(forKey: k)
        }

        for sid in state.sessions.keys.sorted() {
            guard let s = state.sessions[sid] else { continue }
            if isWorking(s, now: now) {
                notes.removeAll { $0.sessionId == sid && $0.kind == .done }
                held.removeValue(forKey: sid)
                continue
            }
            guard let f = finite(s.finishedAt), let lt = finite(s.lastTurnStartedAt) else { continue }
            guard f >= appStart, now - f <= 60_000 else { continue }
            let key = "\(sid)|\(Int64(lt))"
            if seen[key] != nil { continue }
            seen[key] = now
            if let n = jobNotice(id: sid, session: s) {
                held[sid] = n
            }
        }

        for sid in held.keys.sorted() where !cardIds.contains(sid) {
            if let n = held[sid] {
                held.removeValue(forKey: sid)
                add(n, now: now)
                added.append(n)
            }
        }

        for sid in shownBg.keys.sorted() {
            guard let s = state.sessions[sid], let rows = shownBg[sid] else { continue }
            for x in rows where !x.running {
                if seenBg.contains(x.id) { continue }
                if x.info.at < appStart { seenBg.insert(x.id); continue }
                seenBg.insert(x.id)
                if let n = bgNotice(sessionId: sid, session: s, shown: x) {
                    add(n, now: now)
                    added.append(n)
                }
            }
        }
        if seenBg.count > 2000 { seenBg.removeAll() }
        return added
    }

    /// Adds a note: replaces an older one of the same session, and joins notes
    /// that arrive within 10 s of the newest one into a group.
    public func add(_ note: Note, now: Double) {
        counter += 1
        var n = note
        n.id = "note-\(counter)"
        n.at = now
        if let sid = n.sessionId {
            notes.removeAll { $0.sessionId == sid }
        }
        if let newest = notes.first, now - newest.at <= 10_000 {
            let parts = newest.parts + n.parts
            notes.removeFirst()
            notes.insert(groupNote(parts: parts, id: n.id, now: now), at: 0)
        } else {
            notes.insert(n, at: 0)
        }
    }

    func groupNote(parts: [NotePart], id: String, now: Double) -> Note {
        var folders: [String] = []
        for p in parts where !folders.contains(p.folder) {
            folders.append(p.folder)
        }
        let bad = parts.filter { $0.kind != .done }.count
        let line1 = "\(parts.count) jobs finished"
        let line2 = folders.joined(separator: ", ") + nameSeparator + (bad > 0 ? "\(bad) failed" : "No problems")
        let mini = bad > 0 ? line1 + nameSeparator + "\(bad) failed" : line1
        return Note(id: id, sessionId: nil, kind: bad > 0 ? .failed : .done, line1: line1, line2: line2,
                    mini: mini, at: now, parts: parts)
    }
}
