import XCTest
@testable import ProgressCore

/// The 27 test cases of spec section 2.13, in order.
final class SpecCaseTests: XCTestCase {

    // 1
    func testCase01FormatDurationBasics() {
        XCTAssertEqual(formatDuration(0), "0s")
        XCTAssertEqual(formatDuration(59_400), "59s")
        XCTAssertEqual(formatDuration(-500), "0s")
    }

    // 2
    func testCase02FormatDurationHalfEven() {
        XCTAssertEqual(formatDuration(2_500), "2s")
        XCTAssertEqual(formatDuration(3_500), "4s")
    }

    // 3
    func testCase03FormatDurationMinutes() {
        XCTAssertEqual(formatDuration(59_500), "1m 00s")
        XCTAssertEqual(formatDuration(90_000), "1m 30s")
        XCTAssertEqual(formatDuration(3_725_000), "62m 05s")
    }

    // 4
    func testCase04FormatDurationShort() {
        XCTAssertEqual(formatDurationShort(60_000), "1m")
        XCTAssertEqual(formatDurationShort(65_000), "1m 05s")
    }

    // 5
    func testCase05ChatNameWindowsPath() {
        XCTAssertEqual(chatName(cwd: "C:\\Projects\\video-project", title: "Render the product intro video in 4K"),
                       "video-project  ·  Render the product intro video in 4K")
        XCTAssertEqual(chatFolder("video-project  ·  Render the product intro video in 4K"), "video-project")
    }

    // 6
    func testCase06ChatNameFolders() {
        XCTAssertEqual(chatName(cwd: "/Users/me/app/", title: nil), "app")
        XCTAssertEqual(chatName(cwd: "/tmp/scratch-42", title: nil), "No folder")
        XCTAssertEqual(chatName(cwd: nil, title: nil), "No folder")
    }

    // 7
    func testCase07WaitSince() {
        let now: Double = 10_000
        var s = Session()
        s.turnStartedAt = 1000
        s.needsYou = NeedsYou(since: 900, message: "x")
        XCTAssertNil(waitSince(s, now: now))
        s.needsYou = NeedsYou(since: now + 6000, message: "x")
        XCTAssertNil(waitSince(s, now: now))
        s.needsYou = NeedsYou(since: 2000, message: "x")
        XCTAssertEqual(waitSince(s, now: now), 2000)
    }

    // 8
    func testCase08EstimateNoBase() {
        var store = EstimateStore()
        XCTAssertNil(store.estimate(id: "a", spent: 0, base: 1499, label: nil, now: 0))
    }

    // 9
    func testCase09EstimateNoBump() {
        var store = EstimateStore()
        let r = store.estimate(id: "a", spent: 12_000, base: 13_000, label: nil, now: 0)
        XCTAssertEqual(r?.value, 13_000)
        XCTAssertEqual(r?.bumps, 0)
        XCTAssertNil(r?.notice)
    }

    // 10
    func testCase10EstimateBump() {
        var store = EstimateStore()
        let r = store.estimate(id: "a", spent: 12_350, base: 13_000, label: "Rendering (ffmpeg)", now: 0)
        XCTAssertNotNil(r)
        XCTAssertEqual(r?.value ?? 0, 19_672.5, accuracy: 0.0001)
        XCTAssertEqual(r?.bumps, 1)
        XCTAssertEqual(r?.notice?.text, "↻ Rendering (ffmpeg) is running long (usually 13s). Added +7s, about 7s left now.")
        XCTAssertEqual(r?.notice?.until, 7000)
    }

    // 11
    func testCase11ActiveCardVideo() {
        var store = EstimateStore()
        let c = activeCard(id: "demo-video", session: videoSession(), now: n, store: &store, lead: 0,
                           barWidth: 388, maxRows: 4, bgRows: [])
        XCTAssertEqual(c.step?.pctText, "65%")
        XCTAssertEqual(c.step?.text, "17s elapsed  ·  about 9s left  ·  re-estimated 1x (usually 13s)")
        XCTAssertEqual(c.jobPctText, "65%")
        XCTAssertEqual(c.jobText, "26s elapsed  ·  about 14s left  ·  2 steps done")
        XCTAssertEqual(c.clock, "26s")
        XCTAssertEqual(c.nowLabel, "Rendering (ffmpeg)")
        XCTAssertEqual(c.step?.header, "THIS STEP  ·  RENDERING")
    }

    // 12
    func testCase12ActiveCardForm() {
        var store = EstimateStore()
        let c = activeCard(id: "demo-form", session: formSession(), now: n, store: &store, lead: 0,
                           barWidth: 388, maxRows: 4, bgRows: [])
        XCTAssertEqual(c.step?.pctText, "50%")
        XCTAssertEqual(c.step?.text, "2s elapsed  ·  about 2s left  ·  usually 5s")
        XCTAssertEqual(c.jobPctText, "37%")
        XCTAssertEqual(c.jobText, "15s elapsed  ·  about 25s left  ·  4 steps done")
        XCTAssertNil(c.notice)
    }

    // 13
    func testCase13JobGrowsWithStep() {
        var s = Session()
        s.cwd = "/Users/me/app"
        s.updatedAt = 25_000
        s.turnStartedAt = 0
        s.turnEstimateMs = 30_000
        s.steps = ["s1": mkStep(key: "Bash:make", cat: "run", label: "Running make", detail: "", start: 4000, est: 10_000)]
        var store = EstimateStore()
        let c = activeCard(id: "x", session: s, now: 25_000, store: &store, lead: 0, barWidth: 388, maxRows: 4, bgRows: [])
        XCTAssertEqual(store.entry("s1")?.value ?? 0, 31_350, accuracy: 0.0001)
        XCTAssertEqual(store.entry("x-turn-0")?.value ?? 0, 37_350, accuracy: 0.0001)
        XCTAssertEqual(store.entry("x-turn-0")?.bumps, 0)
        XCTAssertEqual(c.jobPctText, "66%")
        XCTAssertTrue(c.jobText.hasSuffix("  ·  re-estimated (usually 30s)"), c.jobText)
    }

    // 14
    func testCase14NoJobEstimate() {
        var s = Session()
        s.updatedAt = 12_000
        s.turnStartedAt = 0
        s.turnEstimateMs = nil
        s.log = [
            mkStep(key: "Read", cat: "read", label: "Reading", detail: "a", start: 1000, end: 2000, ok: true),
            mkStep(key: "Read", cat: "read", label: "Reading", detail: "b", start: 3000, end: 4000, ok: true),
            mkStep(key: "Edit", cat: "edit", label: "Editing", detail: "c", start: 5000, end: 6000, ok: true)
        ]
        var store = EstimateStore()
        let c = activeCard(id: "x", session: s, now: 12_000, store: &store, lead: 0, barWidth: 388, maxRows: 4, bgRows: [])
        XCTAssertNil(c.jobPct)
        XCTAssertEqual(c.jobPctText, "")
        XCTAssertEqual(c.jobText, "12s elapsed  ·  3 steps done  ·  no estimate yet, it learns from each job")
    }

    // 15
    func testCase15NoStepEstimate() {
        var s = Session()
        s.updatedAt = 10_000
        s.turnStartedAt = 0
        s.steps = ["s1": mkStep(key: "Bash:new", cat: "run", label: "Running new", detail: "", start: 6000, est: nil)]
        var store = EstimateStore()
        let c = activeCard(id: "x", session: s, now: 10_000, store: &store, lead: 0, barWidth: 388, maxRows: 4, bgRows: [])
        XCTAssertEqual(c.step?.pctText, "")
        XCTAssertEqual(c.step?.pulsing, true)
        XCTAssertEqual(c.step?.text, "4s elapsed  ·  first time for this kind of step  ·  learning")
    }

    // 16
    func testCase16Timeline() {
        var s = Session()
        s.log = [
            mkStep(key: "A", cat: "read", label: "A", detail: "", start: 900, end: 2000, ok: true),
            mkStep(key: "B", cat: "edit", label: "B", detail: "", start: 3600, end: 4000, ok: true)
        ]
        let t = timeline(session: s, startAt: 0, endAt: 4500, now: 4500, running: true)
        XCTAssertEqual(t.segs, [
            Segment(start: 0, end: 900, cat: .think),
            Segment(start: 900, end: 2000, cat: .read),
            Segment(start: 2000, end: 3600, cat: .think),
            Segment(start: 3600, end: 4000, cat: .edit)
        ])
        XCTAssertEqual(t.rows.map { $0.label }, ["A", "Thinking / planning", "B"])
    }

    // 17
    func testCase17TimelineTrailingThink() {
        var s = Session()
        s.log = [mkStep(key: "A", cat: "read", label: "A", detail: "", start: 200, end: 1000, ok: true)]
        let t = timeline(session: s, startAt: 0, endAt: 3000, now: 3000, running: false)
        XCTAssertEqual(t.segs.last, Segment(start: 1000, end: 3000, cat: .think))
        XCTAssertEqual(t.rows.last?.label, "Writing the reply")
        XCTAssertEqual(t.rows.last?.live, false)
    }

    // 18
    func testCase18StaleWorkingIsIdle() {
        let now: Double = 10_000_000
        var s = Session()
        s.turnStartedAt = now - 40 * 60_000
        s.updatedAt = now - 31 * 60_000
        XCTAssertEqual(phase(s, now: now, doneMs: defaultDoneMs, hasBgShown: false), .idle)
    }

    // 19
    func testCase19FinishedWindow() {
        let now: Double = 10_000_000
        var s = Session()
        s.lastTurnStartedAt = now - 60_000
        s.finishedAt = now - 7000
        XCTAssertEqual(phase(s, now: now, doneMs: defaultDoneMs, hasBgShown: false), .finished(.done))
        s.finishedAt = now - 9000
        XCTAssertEqual(phase(s, now: now, doneMs: defaultDoneMs, hasBgShown: false), .idle)
        XCTAssertEqual(phase(s, now: now, doneMs: defaultDoneMs, hasBgShown: true), .finished(.done))
    }

    // 20
    func testCase20Outcome() {
        var s = Session()
        s.lastTurnStartedAt = 1000
        s.finishedAt = 5000
        s.endedOn = EndedOn(error: "server_error", at: 4000)
        XCTAssertEqual(outcome(s), .stopped)

        var f = Session()
        f.lastTurnStartedAt = 1000
        f.finishedAt = 5000
        f.log = [mkStep(key: "Bash", cat: "run", label: "Running", detail: "", start: 2000, end: 3000, ok: false)]
        XCTAssertEqual(outcome(f), .failed)

        var h = Session()
        h.lastTurnStartedAt = 1000
        h.finishedAt = 5000
        h.log = [
            mkStep(key: "Read", cat: "read", label: "Reading", detail: "", start: 1500, end: 2000, ok: true),
            mkStep(key: "Bash", cat: "run", label: "Explore › Running", detail: "", start: 2500, end: 3000, ok: false, by: "a1")
        ]
        XCTAssertEqual(outcome(h), .done)
    }

    // 21
    func testCase21JobNoticeDone() {
        var s = Session()
        s.cwd = "/Users/me/app"
        s.lastTurnStartedAt = 1_000_000
        s.finishedAt = 1_200_000
        s.lastTurnMs = 119_000
        s.log = (0..<5).map { i in
            mkStep(key: "Read", cat: "read", label: "Reading", detail: "f\(i)", start: 1_000_100 + Double(i) * 1000,
                   end: 1_000_600 + Double(i) * 1000, ok: true)
        }
        XCTAssertNil(jobNotice(id: "s", session: s))
        s.lastTurnMs = 120_000
        let note = jobNotice(id: "s", session: s)
        XCTAssertEqual(note?.kind, .done)
        XCTAssertEqual(note?.line1, "Done  ·  app")
        XCTAssertEqual(note?.line2, "Took 2m 00s  ·  5 steps")
    }

    // 22
    func testCase22JobNoticeRateLimit() {
        var s = Session()
        s.cwd = "/Users/me/app"
        s.lastTurnStartedAt = 1_000_000
        s.finishedAt = 1_045_000
        s.lastTurnMs = 45_000
        s.endedOn = EndedOn(error: "rate_limit", at: 1_045_000)
        let note = jobNotice(id: "s", session: s)
        XCTAssertEqual(note?.kind, .error)
        XCTAssertEqual(note?.line1, "Stopped  ·  app")
        XCTAssertEqual(note?.line2, "Rate limit reached  ·  after 45s")
        XCTAssertEqual(note?.mini, "Stopped  ·  app  ·  Rate limit")
    }

    // 23
    func testCase23BgPercentAndCounts() {
        func pct(_ s: String) -> Double? {
            return parseBgOutput(Data(s.utf8), mtime: 0).pct
        }
        XCTAssertEqual(pct("frame 120/300\n") ?? -1, 40, accuracy: 0.0001)
        XCTAssertEqual(pct("a\rProgress 45%\rProgress 46%") ?? -1, 46, accuracy: 0.0001)
        XCTAssertNil(pct("done 1000%"))
        XCTAssertNil(pct("took 12/34ms"))
        XCTAssertNil(pct("3/5"))
    }

    // 24
    func testCase24BgEscapesAndExit() {
        let info = parseBgOutput(Data("\u{1B}[32m50%\u{1B}[0m\n[exited with code 1]\n".utf8), mtime: 123)
        XCTAssertEqual(info.pct ?? -1, 50, accuracy: 0.0001)
        XCTAssertEqual(info.exit, 1)
        XCTAssertEqual(info.line, "50%")
        XCTAssertEqual(info.at, 123)
    }

    // 25
    func testCase25NeedsYouText() {
        let t = needsYouText(message: "Claude needs your permission to use Bash", waitNow: 65_000)
        XCTAssertEqual(t.bold, "Needs your OK")
        XCTAssertEqual(t.full, "Needs your OK to use Bash  ·  waiting 1m 05s")
        XCTAssertEqual(needsYouShort(waitNow: 65_000), "Needs your OK  ·  1m 05s")
    }

    // 26
    func testCase26HeaderAndMini() {
        let state = ProgressState(sessions: ["demo-video": videoSession(), "demo-form": formSession()], updatedAt: n)
        let engine = ProgressEngine()
        let d = engine.build(state: state, now: n, options: DisplayOptions(), bgInfo: { _ in nil })
        XCTAssertEqual(d.cards.map { $0.id }, ["demo-video", "demo-form"])
        XCTAssertEqual(d.header.title, "Claude is working in 2 chats")
        XCTAssertEqual(d.header.count, "2 working  ·  0 done")
        XCTAssertEqual(d.mini.title, "Working")
        XCTAssertEqual(d.mini.count, "2 chats  ·  65%  ·  ~14s left")
    }

    // 27
    func testCase27SegmentLayout() {
        let laid = segmentLayout([Segment(start: 0, end: 10_000, cat: .read)], startAt: 0, scale: 40_000, width: 384, liveAt: 0, lead: 0)
        XCTAssertEqual(laid.count, 1)
        XCTAssertEqual(laid.first?.x ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(laid.first?.len ?? -1, 96, accuracy: 0.0001)
    }
}
