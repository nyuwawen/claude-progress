import Foundation

// Job timeline and the segmented bar (spec 2.5, segmentLayout in 2.6).

public struct TimelineItem: Equatable {
    /// The key in `steps` for a running step; nil for log entries and think rows.
    public var id: String?
    public var label: String
    public var detail: String
    public var cat: Cat
    public var start: Double
    public var end: Double
    public var live: Bool
    public var ok: Bool?
    public var paused: Double
    public var base: Double?
    public var helper: Bool
    public var agent: String?
    public var by: String?

    public init(id: String?, label: String, detail: String, cat: Cat, start: Double, end: Double, live: Bool,
                ok: Bool?, paused: Double, base: Double?, helper: Bool, agent: String?, by: String?) {
        self.id = id
        self.label = label
        self.detail = detail
        self.cat = cat
        self.start = start
        self.end = end
        self.live = live
        self.ok = ok
        self.paused = paused
        self.base = base
        self.helper = helper
        self.agent = agent
        self.by = by
    }

    static func think(label: String, start: Double, end: Double, live: Bool) -> TimelineItem {
        return TimelineItem(id: nil, label: label, detail: "", cat: .think, start: start, end: end, live: live,
                            ok: nil, paused: 0, base: nil, helper: false, agent: nil, by: nil)
    }
}

public struct Segment: Equatable {
    public var start: Double
    public var end: Double
    public var cat: Cat

    public init(start: Double, end: Double, cat: Cat) {
        self.start = start
        self.end = end
        self.cat = cat
    }
}

public struct Timeline: Equatable {
    public var segs: [Segment]
    public var rows: [TimelineItem]
    public var items: [TimelineItem]
}

func stepItem(_ st: Step, id: String?, live: Bool, now: Double) -> TimelineItem? {
    guard let start = finite(st.startedAt) else { return nil }
    let end: Double
    if live {
        end = now
    } else {
        end = finite(st.endedAt) ?? start
    }
    let paused = max(0, finite(st.pausedMs) ?? 0)
    let helper = st.by != nil || st.agent != nil
    return TimelineItem(id: id, label: st.label ?? (st.key ?? "Working"), detail: st.detail ?? "",
                        cat: Cat(raw: st.cat), start: start, end: end, live: live, ok: st.ok, paused: paused,
                        base: finite(st.estimateMs), helper: helper, agent: st.agent, by: st.by)
}

public func timeline(session s: Session, startAt: Double, endAt: Double, now: Double, running: Bool) -> Timeline {
    var unsorted: [TimelineItem] = []
    for st in s.log {
        if let it = stepItem(st, id: nil, live: false, now: now) {
            unsorted.append(it)
        }
    }
    if running {
        let keys = s.steps.keys.sorted()
        for k in keys {
            if let st = s.steps[k], let it = stepItem(st, id: k, live: true, now: now) {
                unsorted.append(it)
            }
        }
    }
    let indexed = Array(unsorted.enumerated())
    let sortedPairs = indexed.sorted { (a, b) -> Bool in
        if a.element.start != b.element.start {
            return a.element.start < b.element.start
        }
        return a.offset < b.offset
    }
    let items: [TimelineItem] = sortedPairs.map { $0.element }

    var segs: [Segment] = []
    var rows: [TimelineItem] = []
    var cursor = startAt
    for it in items {
        let gap = it.start - cursor
        if gap > 800 {
            segs.append(Segment(start: cursor, end: it.start, cat: .think))
        }
        if gap > 1500 {
            rows.append(TimelineItem.think(label: "Thinking / planning", start: cursor, end: it.start, live: false))
        }
        let segStart = max(it.start, cursor)
        if it.end > segStart {
            segs.append(Segment(start: segStart, end: it.end, cat: it.cat))
        }
        rows.append(it)
        cursor = max(cursor, it.end)
    }
    let anyLive = items.contains { $0.live }
    if !anyLive && endAt - cursor > 800 {
        segs.append(Segment(start: cursor, end: endAt, cat: .think))
        let label = running ? "Thinking / writing the reply" : "Writing the reply"
        rows.append(TimelineItem.think(label: label, start: cursor, end: endAt, live: running))
    }
    return Timeline(segs: segs, rows: rows, items: items)
}

public struct LaidSegment: Equatable {
    public var x: Double
    public var len: Double
    public var cat: Cat

    public init(x: Double, len: Double, cat: Cat) {
        self.x = x
        self.len = len
        self.cat = cat
    }
}

public func segmentLayout(_ segs: [Segment], startAt: Double, scale: Double, width w: Double, liveAt: Double, lead: Double) -> [LaidSegment] {
    guard scale > 0, w > 0 else { return [] }
    var out: [LaidSegment] = []
    for seg in segs {
        var end = seg.end
        if end >= liveAt - 1 {
            end += lead
        }
        let x = min(w, (seg.start - startAt) / scale * w)
        let len = min(max(2, (end - seg.start) / scale * w), max(0, w - x))
        out.append(LaidSegment(x: max(0, x), len: max(0, len), cat: seg.cat))
    }
    return out
}
