import Foundation

// The card list, header and mini bar (spec 2.9 - 2.11).

public struct DisplayOptions: Equatable {
    public var doneMs: Double = defaultDoneMs
    public var lead: Double = 0
    public var barWidth: Double = 388
    public var hideIdle: Bool = false
    public var demo: Bool = false

    public init() {}
}

public struct Header: Equatable {
    public var dot: Tone
    public var title: String
    public var count: String

    public init(dot: Tone, title: String, count: String) {
        self.dot = dot
        self.title = title
        self.count = count
    }
}

public struct MiniBar: Equatable {
    public var title: String
    public var count: String
    public var barPct: Double?
    public var barTone: Tone
    public var barOpacity: Double
    public var dot: Tone

    public init(title: String, count: String, barPct: Double?, barTone: Tone, barOpacity: Double, dot: Tone) {
        self.title = title
        self.count = count
        self.barPct = barPct
        self.barTone = barTone
        self.barOpacity = barOpacity
        self.dot = dot
    }
}

public struct Display: Equatable {
    public var cards: [CardVM] = []
    public var header: Header = Header(dot: .done, title: "Claude is idle", count: "")
    public var mini: MiniBar = MiniBar(title: "Idle", count: "", barPct: nil, barTone: .accent, barOpacity: 1, dot: .done)
    public var workingCount: Int = 0
    public var needN: Int = 0
    public var bgN: Int = 0
    public var finishedCount: Int = 0
    public var doneN: Int = 0
    /// Background rows per session id (for notes).
    public var shownBg: [String: [ShownBg]] = [:]

    public init() {}
}

public func headerFor(workingCount: Int, needN: Int, bgN: Int, finishedCount: Int, doneN: Int, cardCount: Int,
                      hideIdle: Bool, demo: Bool) -> Header {
    var dot: Tone = .done
    var title: String
    if needN > 0 {
        dot = .wait
        title = needN == 1 ? "Claude needs you" : "Claude needs you in \(needN) chats"
    } else if workingCount > 0 {
        dot = .accent
        title = workingCount == 1 ? "Claude is working" : "Claude is working in \(workingCount) chats"
    } else if bgN > 0 {
        dot = .accent
        title = bgN == 1 ? "Running in the background" : "\(bgN) running in the background"
    } else if finishedCount > 0 {
        title = "Claude finished"
    } else if demo {
        title = "Demo finished"
    } else if hideIdle {
        title = "Claude is idle" + nameSeparator + "I'll appear when Claude works"
    } else {
        title = "Claude is idle"
    }
    let w = max(0, workingCount - needN)
    var count = ""
    if bgN > 0 {
        var parts: [String] = []
        if needN > 0 { parts.append("\(needN) needs you") }
        if w > 0 { parts.append("\(w) working") }
        if doneN > 0 { parts.append("\(doneN) done") }
        parts.append("\(bgN) in background")
        count = parts.joined(separator: nameSeparator)
    } else if cardCount > 0 || doneN > 0 {
        count = (needN > 0 ? "\(needN) needs you" + nameSeparator : "") + "\(w) working" + nameSeparator + "\(doneN) done"
    }
    return Header(dot: dot, title: title, count: count)
}

func miniFor(cards: [CardVM], header: Header, workingCount: Int, needN: Int) -> MiniBar {
    let working = cards.filter { $0.isWorking }
    let needs = cards.filter { $0.isNeedsYou }
    var runningBg: [BgRow] = []
    for c in cards {
        for r in c.bgRows where r.running {
            runningBg.append(r)
        }
    }
    let finished = cards.filter { $0.isFinished }

    var title = "Idle"
    if needN > 1 {
        title = "\(needN) need you"
    } else if needN == 1 {
        title = "Needs you"
    } else if !working.isEmpty {
        title = "Working"
    } else if let b = runningBg.first {
        title = cutText(b.name, 26)
    } else if !finished.isEmpty {
        title = "Finished"
    }

    if let first = needs.first {
        var count: String
        if needs.count == 1 {
            count = chatFolder(first.name) + nameSeparator + formatDuration(first.waitNow)
        } else {
            let maxWait = needs.map { $0.waitNow }.max() ?? 0
            count = "longest " + formatDuration(maxWait)
        }
        return MiniBar(title: title, count: count, barPct: first.jobPct ?? 15, barTone: .wait, barOpacity: 1, dot: header.dot)
    }
    if let first = working.first {
        if let pct = first.jobPct, let left = first.jobLeft {
            let prefix = workingCount > 1 ? "\(workingCount) chats" + nameSeparator : ""
            let count = prefix + pctText(pct) + nameSeparator + "~" + formatDuration(left) + " left"
            return MiniBar(title: title, count: count, barPct: first.jobPctAhead ?? pct, barTone: .accent, barOpacity: 1, dot: header.dot)
        }
        let count = formatDuration(first.spent) + " elapsed" + nameSeparator + "learning"
        return MiniBar(title: title, count: count, barPct: 15, barTone: .accent, barOpacity: 0.4, dot: header.dot)
    }
    if let b = runningBg.first {
        let isUnknown = b.barOpacity < 1
        let count = isUnknown ? cutText(b.name, 18) : pctText(b.pct)
        return MiniBar(title: title, count: count, barPct: b.pct, barTone: .accent, barOpacity: isUnknown ? 0.4 : 1, dot: header.dot)
    }
    if !finished.isEmpty {
        return MiniBar(title: title, count: "done", barPct: 100, barTone: .done, barOpacity: 1, dot: header.dot)
    }
    return MiniBar(title: title, count: "", barPct: nil, barTone: .accent, barOpacity: 1, dot: header.dot)
}

/// The mini bar with the newest note folded in (spec 2.11).
public func miniWithNotes(_ d: Display, notes: [Note]) -> MiniBar {
    var m = d.mini
    guard let newest = notes.first, d.needN == 0 else { return m }
    m.title = newest.mini
    if d.workingCount == 0 {
        m.dot = newest.kind.tone
    }
    if d.workingCount > 0 {
        var c = "\(d.workingCount) working"
        if let first = d.cards.first(where: { $0.isWorking }), let p = first.jobPct {
            c += nameSeparator + pctText(p)
        }
        m.count = c
    } else if d.bgN == 0 && d.finishedCount == 0 {
        m.count = notes.count > 1 ? "+\(notes.count - 1)" : ""
        m.barPct = nil
    }
    return m
}

/// Builds the display every refresh. Holds the estimate table and the first-seen order.
public final class ProgressEngine {
    public private(set) var store = EstimateStore()
    private var order: [String: Int] = [:]
    private var nextOrder = 0

    public init() {}

    public func build(state: ProgressState, now: Double, options: DisplayOptions, bgInfo: (Bg) -> BgInfo?) -> Display {
        var working: [(String, Session)] = []
        var finished: [(String, Session, Outcome)] = []
        var shown: [String: [ShownBg]] = [:]
        for sid in state.sessions.keys.sorted() {
            guard let s = state.sessions[sid] else { continue }
            let bgs = bgShown(s, now: now, info: bgInfo)
            shown[sid] = bgs
            switch phase(s, now: now, doneMs: options.doneMs, hasBgShown: !bgs.isEmpty) {
            case .working:
                working.append((sid, s))
            case .finished(let o):
                finished.append((sid, s, o))
            case .idle:
                break
            }
        }
        if working.isEmpty {
            store.clear()
        }
        working.sort { (a, b) -> Bool in
            let ta = finite(a.1.turnStartedAt) ?? 0
            let tb = finite(b.1.turnStartedAt) ?? 0
            if ta != tb { return ta < tb }
            return a.0 < b.0
        }
        finished.sort { (a, b) -> Bool in
            let fa = finite(a.1.finishedAt) ?? 0
            let fb = finite(b.1.finishedAt) ?? 0
            if fa != fb { return fa > fb }
            return a.0 < b.0
        }
        var picked: [String] = working.map { $0.0 } + finished.map { $0.0 }
        if picked.count > 10 {
            picked = Array(picked.prefix(10))
        }
        let pickedSet = Set(picked)

        // First-seen order: a card keeps its place until it leaves.
        for k in Array(order.keys) where !pickedSet.contains(k) {
            order.removeValue(forKey: k)
        }
        for id in picked where order[id] == nil {
            order[id] = nextOrder
            nextOrder += 1
        }
        let ordered = picked.sorted { (a, b) -> Bool in (order[a] ?? 0) < (order[b] ?? 0) }

        let maxRows = ordered.count <= 1 ? 8 : 4
        var workingById: [String: Session] = [:]
        for (sid, s) in working { workingById[sid] = s }
        var finishedById: [String: (Session, Outcome)] = [:]
        for (sid, s, o) in finished { finishedById[sid] = (s, o) }

        var cards: [CardVM] = []
        for id in ordered {
            let rows = (shown[id] ?? []).map { bgRow($0, now: now) }
            if let s = workingById[id] {
                cards.append(activeCard(id: id, session: s, now: now, store: &store, lead: options.lead,
                                        barWidth: options.barWidth, maxRows: maxRows, bgRows: rows))
            } else if let f = finishedById[id] {
                cards.append(finishedCard(id: id, session: f.0, now: now, outcome: f.1, barWidth: options.barWidth,
                                          maxRows: maxRows, bgRows: rows))
            }
        }

        var d = Display()
        d.cards = cards
        d.shownBg = shown
        d.workingCount = cards.filter { $0.isWorking }.count
        d.needN = cards.filter { $0.isNeedsYou }.count
        var bgN = 0
        for c in cards {
            bgN += c.bgRows.filter { $0.running }.count
        }
        d.bgN = bgN
        let finishedCards = cards.filter { $0.isFinished }
        d.finishedCount = finishedCards.count
        d.doneN = finishedCards.filter { c in !c.bgRows.contains(where: { $0.running }) }.count
        d.header = headerFor(workingCount: d.workingCount, needN: d.needN, bgN: d.bgN, finishedCount: d.finishedCount,
                             doneN: d.doneN, cardCount: cards.count, hideIdle: options.hideIdle, demo: options.demo)
        d.mini = miniFor(cards: cards, header: d.header, workingCount: d.workingCount, needN: d.needN)
        return d
    }
}
