import Foundation

// Session phase and the card view models (spec 1.5, 2.6, 2.7).

public enum Outcome: String, Equatable {
    case done, failed, stopped

    public var word: String {
        switch self {
        case .done: return "Done"
        case .failed: return "Failed"
        case .stopped: return "Stopped"
        }
    }
}

public enum Phase: Equatable {
    case working
    case finished(Outcome)
    case idle
}

public let workingStaleMs: Double = 30 * 60 * 1000
public let defaultDoneMs: Double = 8000
public let demoDoneMs: Double = 120_000

/// endedOn is an object with a finite `at` at or after the last job start.
public func endedOnValid(_ s: Session) -> Bool {
    guard let e = s.endedOn, let at = finite(e.at) else { return false }
    guard let t0 = finite(s.lastTurnStartedAt) ?? finite(s.turnStartedAt) else { return true }
    return at >= t0
}

func sortedByEnd(_ steps: [Step]) -> [Step] {
    let indexed = Array(steps.enumerated())
    let sorted = indexed.sorted { (a, b) -> Bool in
        let ea = finite(a.element.endedAt) ?? finite(a.element.startedAt) ?? 0
        let eb = finite(b.element.endedAt) ?? finite(b.element.startedAt) ?? 0
        if ea != eb { return ea < eb }
        return a.offset < b.offset
    }
    return sorted.map { $0.element }
}

/// Claude's own last finished step (no `agent`, no `by`), when it failed.
public func ownLastFailedStep(_ s: Session) -> Step? {
    let own = s.log.filter { $0.agent == nil && $0.by == nil }
    guard let last = sortedByEnd(own).last else { return nil }
    return last.ok == false ? last : nil
}

public func outcome(_ s: Session) -> Outcome {
    if endedOnValid(s) { return .stopped }
    if ownLastFailedStep(s) != nil { return .failed }
    return .done
}

public func isWorking(_ s: Session, now: Double) -> Bool {
    guard finite(s.turnStartedAt) != nil, let u = finite(s.updatedAt) else { return false }
    return now - u < workingStaleMs
}

public func phase(_ s: Session, now: Double, doneMs: Double, hasBgShown: Bool) -> Phase {
    if isWorking(s, now: now) { return .working }
    if let f = finite(s.finishedAt), finite(s.lastTurnStartedAt) != nil {
        if now - f < doneMs || hasBgShown {
            return .finished(outcome(s))
        }
    }
    return .idle
}

// MARK: - Needs you

public struct RichText: Equatable {
    public var bold: String
    public var rest: String
    public var full: String { return bold + rest }

    public init(bold: String, rest: String) {
        self.bold = bold
        self.rest = rest
    }
}

public func needsYouText(message: String?, waitNow: Double) -> RichText {
    var m = (message ?? "").trimmingCharacters(in: .whitespaces)
    let p1 = "Claude needs your permission"
    if m.hasPrefix(p1) {
        m = String(m.dropFirst(p1.count)).trimmingCharacters(in: .whitespaces)
    }
    if m.hasPrefix("Claude ") {
        m = String(m.dropFirst(7)).trimmingCharacters(in: .whitespaces)
    }
    var rest = ""
    if m.hasPrefix("to ") {
        rest = " " + m
    } else if !m.isEmpty {
        rest = nameSeparator + m
    }
    rest += nameSeparator + "waiting " + formatDuration(waitNow)
    return RichText(bold: "Needs your OK", rest: rest)
}

public func needsYouShort(waitNow: Double) -> String {
    return "Needs your OK" + nameSeparator + formatDurationShort(waitNow)
}

// MARK: - Card view model

public struct StepPanel: Equatable {
    public var header: String
    public var pct: Double?
    public var pctText: String
    public var text: String
    public var cat: Cat
    public var pulsing: Bool
    public var paused: Bool
}

public enum NoticeKind: Equatable {
    case estimate, failure, needsYou
}

public struct CardNotice: Equatable {
    public var kind: NoticeKind
    public var bold: String
    public var text: String
}

public struct ActivityRow: Equatable {
    public var mark: String
    public var markTone: Tone
    public var small: Bool
    public var text: String
    public var duration: String
    public var live: Bool
}

public struct BgRow: Equatable {
    public var id: String
    public var name: String
    public var right: String
    public var pct: Double
    public var barTone: Tone
    public var barOpacity: Double
    public var line: String
    public var running: Bool
}

public enum CardKind: Equatable {
    case working
    case needsYou
    case finished(Outcome, replied: Bool)
}

public struct CardVM: Equatable, Identifiable {
    public var id: String
    public var kind: CardKind
    public var name: String
    public var dotTone: Tone
    public var clock: String
    public var nowLabel: String
    public var nowTone: Tone
    public var nowDetail: String
    public var jobPct: Double?
    public var jobPctAhead: Double?
    public var jobPctText: String
    public var jobLeft: Double?
    public var spent: Double
    public var waitNow: Double
    public var jobText: String
    public var segments: [LaidSegment]
    public var step: StepPanel?
    public var notice: CardNotice?
    public var bgRows: [BgRow]
    public var activity: [ActivityRow]
    public var helpersWaiting: Int

    public var isNeedsYou: Bool { return kind == .needsYou }
    public var isWorking: Bool { return kind == .working || kind == .needsYou }
    public var isFinished: Bool {
        if case .finished = kind { return true }
        return false
    }
}

func pctText(_ pct: Double) -> String {
    guard pct.isFinite else { return "" }
    return "\(Int(floor(max(0, pct))))%"
}

/// Activity rows (spec 2.6, "Activity rows").
func activityRows(_ rows: [TimelineItem], store: EstimateStore, waitNow: Double, maxRows: Int) -> [ActivityRow] {
    let visible = rows.filter { $0.agent == nil }
    let indexed = Array(visible.enumerated())
    let sorted = indexed.sorted { (a, b) -> Bool in
        if a.element.start != b.element.start { return a.element.start > b.element.start }
        return a.offset > b.offset
    }
    var out: [ActivityRow] = []
    for pair in sorted.prefix(max(0, maxRows)) {
        let r = pair.element
        var mark = "✓"
        var tone: Tone = .cat(r.cat)
        var small = false
        if r.live {
            mark = "▶"
        } else if r.ok == false {
            mark = "✗"
            tone = .fail
        } else if r.cat == .think {
            mark = "●"
            small = true
        }
        var dur = r.end - r.start - r.paused
        if r.live && !r.helper {
            dur -= waitNow
        }
        dur = max(0, dur)
        var durText = formatDuration(dur)
        if r.live, let id = r.id, let e = store.entry(id) {
            durText = "\(formatDuration(dur)) / ~\(formatDuration(e.value))"
        }
        let text = r.detail.isEmpty ? r.label : r.label + nameSeparator + r.detail
        out.append(ActivityRow(mark: mark, markTone: tone, small: small, text: text, duration: durText, live: r.live))
    }
    return out
}

public func activeCard(id: String, session s: Session, now: Double, store: inout EstimateStore, lead: Double,
                       barWidth: Double, maxRows: Int, bgRows: [BgRow]) -> CardVM {
    let t0 = finite(s.turnStartedAt) ?? now
    let nySince = waitSince(s, now: now)
    var tnow = now
    var waitNow: Double = 0
    if let since = nySince {
        tnow = min(now, since)
        waitNow = max(0, now - since)
    }
    let paused = max(0, finite(s.pausedMs) ?? 0)
    let spent = max(0, tnow - t0 - paused)
    var clock = formatDuration(spent)
    if nySince != nil {
        clock += nameSeparator + "paused"
    }

    let tl = timeline(session: s, startAt: t0, endAt: now, now: now, running: true)
    let live = tl.items.filter { $0.live }
    var current: TimelineItem? = nil
    for it in live {
        if let c = current {
            if it.start >= c.start { current = it }
        } else {
            current = it
        }
    }

    var nowLabel = "Thinking / writing the reply"
    var nowTone: Tone = .sub
    var nowDetail = ""
    var stepRemaining: Double = 0
    var stepPanel: StepPanel? = nil
    if let cur = current {
        nowLabel = cur.label
        if live.count > 1 {
            nowLabel += "   (+\(live.count - 1) more in parallel)"
        }
        nowTone = nySince != nil ? .sub : .cat(cur.cat)
        nowDetail = cur.detail
        let clockBase = cur.helper ? now : tnow
        let stepSpent = max(0, clockBase - cur.start - cur.paused)
        let stepId = cur.id ?? "\(id)-step"
        let header = "THIS STEP" + nameSeparator + (nySince != nil ? "PAUSED" : categoryName(cur.cat).uppercased())
        if let r = store.estimate(id: stepId, spent: stepSpent, base: cur.base, label: cur.label, now: now, group: id) {
            let pct = min(99, stepSpent / r.value * 100)
            stepRemaining = r.value - stepSpent
            var text = "\(formatDuration(stepSpent)) elapsed" + nameSeparator + "about \(formatDuration(stepRemaining)) left"
            if r.bumps > 0 {
                text += nameSeparator + "re-estimated \(r.bumps)x (usually \(formatDuration(r.original)))"
            } else {
                text += nameSeparator + "usually \(formatDuration(r.original))"
            }
            stepPanel = StepPanel(header: header, pct: pct, pctText: pctText(pct), text: text, cat: cur.cat,
                                  pulsing: false, paused: nySince != nil)
        } else {
            let text = "\(formatDuration(stepSpent)) elapsed" + nameSeparator + "first time for this kind of step" + nameSeparator + "learning"
            stepPanel = StepPanel(header: header, pct: nil, pctText: "", text: text, cat: cur.cat,
                                  pulsing: true, paused: nySince != nil)
        }
    }

    // Whole job.
    let jobId = "\(id)-turn-\(Int64(t0))"
    let logCount = s.log.count
    var jobPct: Double? = nil
    var jobAhead: Double? = nil
    var jobLeft: Double? = nil
    var jobText = ""
    var turnEstOut: Double? = nil
    if let r = store.estimate(id: jobId, spent: spent, base: s.turnEstimateMs, label: nil, now: now, group: nil) {
        var turnEst = r.value
        if spent + stepRemaining + 2000 > turnEst {
            turnEst = spent + stepRemaining + 2000
            store.setValue(id: jobId, value: turnEst)
        }
        turnEstOut = turnEst
        let pct = min(99, spent / turnEst * 100)
        jobPct = pct
        jobLeft = turnEst - spent
        jobText = "\(formatDuration(spent)) elapsed" + nameSeparator + "about \(formatDuration(turnEst - spent)) left"
            + nameSeparator + "\(logCount) steps done"
        if r.bumps > 0 || turnEst > r.original + 1000 {
            jobText += nameSeparator + "re-estimated (usually \(formatDuration(r.original)))"
        }
        jobAhead = nySince != nil ? pct : min(99, (spent + lead) / turnEst * 100)
    } else {
        jobText = "\(formatDuration(spent)) elapsed" + nameSeparator + "\(logCount) steps done"
            + nameSeparator + "no estimate yet, it learns from each job"
    }
    var helpersWaiting = 0
    if s.waiting == true {
        helpersWaiting = live.filter { $0.agent != nil }.count
        if helpersWaiting == 1 {
            jobText += nameSeparator + "reply done, waiting for 1 helper agent"
        } else if helpersWaiting > 1 {
            jobText += nameSeparator + "reply done, waiting for \(helpersWaiting) helper agents"
        }
    }

    // Segments.
    let scale: Double
    if let te = turnEstOut {
        scale = te + paused + waitNow
    } else {
        scale = max((now - t0 + lead) * 1.15, 1000)
    }
    let segments = segmentLayout(tl.segs, startAt: t0, scale: scale, width: barWidth, liveAt: now, lead: lead)

    // Notice, in priority order.
    var notice: CardNotice? = nil
    if nySince != nil {
        let t = needsYouText(message: s.needsYou?.message, waitNow: waitNow)
        notice = CardNotice(kind: .needsYou, bold: t.bold, text: t.rest)
    } else {
        let own = sortedByEnd(s.log.filter { $0.agent == nil })
        if let last = own.last, last.ok == false, let e = finite(last.endedAt), now - e < 45_000 {
            var text = "✗ Failed: " + (last.label ?? last.key ?? "a step")
            if let d = last.detail, !d.isEmpty {
                text += nameSeparator + d
            }
            notice = CardNotice(kind: .failure, bold: "", text: text)
        } else if let n = store.notice(group: id, now: now) {
            notice = CardNotice(kind: .estimate, bold: "", text: n.text)
        }
    }

    let activity = activityRows(tl.rows, store: store, waitNow: waitNow, maxRows: maxRows)
    let jobPctTextValue: String
    if let p = jobPct {
        jobPctTextValue = pctText(p)
    } else {
        jobPctTextValue = ""
    }

    return CardVM(id: id, kind: nySince != nil ? .needsYou : .working,
                  name: chatName(cwd: s.cwd, title: s.title),
                  dotTone: nySince != nil ? .wait : .accent,
                  clock: clock, nowLabel: nowLabel, nowTone: nowTone, nowDetail: nowDetail,
                  jobPct: jobPct, jobPctAhead: jobAhead, jobPctText: jobPctTextValue, jobLeft: jobLeft,
                  spent: spent, waitNow: waitNow, jobText: jobText, segments: segments,
                  step: stepPanel, notice: notice, bgRows: bgRows, activity: activity,
                  helpersWaiting: helpersWaiting)
}

public func finishedCard(id: String, session s: Session, now: Double, outcome o: Outcome, barWidth: Double,
                         maxRows: Int, bgRows: [BgRow]) -> CardVM {
    let start = finite(s.lastTurnStartedAt) ?? now
    let end = finite(s.finishedAt) ?? now
    let paused = max(0, finite(s.pausedMs) ?? 0)
    let took = max(0, end - start - paused)
    let bgRunning = bgRows.contains { $0.running }
    let replied = o == .done && bgRunning
    let clock = replied ? "Replied" : o.word
    var big = "Finished"
    var tone: Tone = .done
    switch o {
    case .done:
        big = replied ? "Reply done" : "Finished"
        tone = .done
    case .failed:
        big = "Failed"
        tone = .fail
    case .stopped:
        big = "Stopped"
        tone = .wait
    }
    let failedCount = s.log.filter { $0.ok == false }.count
    var text = "Took \(formatDuration(took))" + nameSeparator + "\(s.log.count) steps"
    if failedCount > 0 {
        text += nameSeparator + "\(failedCount) failed"
    }
    let tl = timeline(session: s, startAt: start, endAt: end, now: now, running: false)
    let scale = max(end - start, 1000)
    let segments = segmentLayout(tl.segs, startAt: start, scale: scale, width: barWidth, liveAt: 0, lead: 0)
    let activity = activityRows(tl.rows, store: EstimateStore(), waitNow: 0, maxRows: maxRows)
    return CardVM(id: id, kind: .finished(o, replied: replied), name: chatName(cwd: s.cwd, title: s.title),
                  dotTone: tone, clock: clock, nowLabel: big, nowTone: tone, nowDetail: "",
                  jobPct: 100, jobPctAhead: 100, jobPctText: "100%", jobLeft: 0, spent: took, waitNow: 0,
                  jobText: text, segments: segments, step: nil, notice: nil, bgRows: bgRows,
                  activity: activity, helpersWaiting: 0)
}
