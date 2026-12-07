import XCTest
@testable import ProgressCore

/// state.json decoding: the spec's examples, tolerance rules (1.4) and the fixture files.
final class DecodeTests: XCTestCase {

    func decode(_ s: String) throws -> ProgressState {
        return try StateDecoder.decode(Data(s.utf8))
    }

    func testSpecExampleRunningJob() throws {
        let state = try decode(specExampleJSON)
        XCTAssertEqual(state.updatedAt, 1796679458408)
        let s = try XCTUnwrap(state.sessions["3f1c-uuid"])
        XCTAssertEqual(s.cwd, "/Users/me/code/my-app")
        XCTAssertEqual(s.title, "Fix the login form validation")
        XCTAssertEqual(s.turnStartedAt, 1796679371505)
        XCTAssertEqual(s.turnEstimateMs, 28938)
        XCTAssertNil(s.finishedAt)
        XCTAssertNil(s.needsYou)
        XCTAssertNil(s.endedOn)
        XCTAssertEqual(s.waiting, false)
        XCTAssertEqual(s.promptChars, 31)
        let st = try XCTUnwrap(s.steps["toolu_01A"])
        XCTAssertEqual(st.key, "Bash:npm")
        XCTAssertEqual(st.cat, "run")
        XCTAssertEqual(st.label, "Running npm")
        XCTAssertEqual(st.estimateMs, 5200)
        XCTAssertEqual(s.log.count, 1)
        XCTAssertEqual(s.log.first?.ok, true)
        XCTAssertEqual(s.log.first?.endedAt, 1796679441900)
        XCTAssertEqual(phase(s, now: 1796679458408, doneMs: defaultDoneMs, hasBgShown: false), .working)
    }

    func testSpecExampleFinishedHelperAndBackground() throws {
        let state = try decode(specFinishedAndHelperJSON)
        XCTAssertEqual(state.sessions.count, 2)
        let done = try XCTUnwrap(state.sessions["done-1"])
        XCTAssertNil(done.turnStartedAt)
        XCTAssertEqual(done.lastTurnMs, 5274)
        XCTAssertTrue(done.steps.isEmpty)
        XCTAssertEqual(phase(done, now: 1796679071715 + 1000, doneMs: defaultDoneMs, hasBgShown: false), .finished(.done))

        let helper = try XCTUnwrap(state.sessions["helper-1"])
        let agent = try XCTUnwrap(helper.steps["agent-ac13b0"])
        XCTAssertEqual(agent.agent, "ac13b0")
        XCTAssertEqual(agent.who, "general-purpose")
        XCTAssertEqual(agent.done, 15)
        XCTAssertNil(agent.estimateMs)
        XCTAssertEqual(helper.waiting, true)
        XCTAssertEqual(helper.needsYou?.since, 1796679500000)
        XCTAssertEqual(helper.needsYou?.message, "Claude needs your permission to use Bash")
        let bg = try XCTUnwrap(helper.bg["bkf69lkx8"])
        XCTAssertEqual(bg.label, "Sample widget every 30s")
        XCTAssertEqual(bg.by, "af0d94")
        XCTAssertEqual(bg.out, "/private/tmp/claude/x/tasks/bkf69lkx8.output")
    }

    func testOneBadSessionDoesNotHideOthers() throws {
        let json = #"""
        {"sessions":{
          "good":{"cwd":"/a/b","turnStartedAt":1000,"updatedAt":2000,"steps":{},"log":[]},
          "string":"not a session",
          "nullish":null,
          "weird":{"cwd":42,"turnStartedAt":"soon","updatedAt":2000,"steps":[1,2],"log":{"x":1},
                   "needsYou":"yes","endedOn":7,"waiting":"no","bg":"none","extra":{"deep":[1,2,3]}}
        },"updatedAt":"later","unknownTopLevel":true}
        """#
        let state = try decode(json)
        XCTAssertNotNil(state.sessions["good"])
        XCTAssertNil(state.sessions["string"])
        XCTAssertNil(state.sessions["nullish"])
        let w = try XCTUnwrap(state.sessions["weird"])
        XCTAssertNil(w.cwd)
        XCTAssertNil(w.turnStartedAt)
        XCTAssertEqual(w.updatedAt, 2000)
        XCTAssertTrue(w.steps.isEmpty)
        XCTAssertTrue(w.log.isEmpty)
        XCTAssertNil(w.needsYou)
        XCTAssertNil(w.endedOn)
        XCTAssertNil(w.waiting)
        XCTAssertTrue(w.bg.isEmpty)
        XCTAssertNil(state.updatedAt)
    }

    func testBadStepsAndLogEntriesAreSkipped() throws {
        let json = #"""
        {"sessions":{"s":{"turnStartedAt":1000,"updatedAt":2000,
          "steps":{"ok":{"key":"Read","cat":"read","label":"Reading","detail":"a","startedAt":1500},
                   "bad":"x","null":null},
          "log":[null,"x",{"key":"Edit","label":"Editing","startedAt":1100,"endedAt":1200,"ok":true},42,
                 {"key":"Read","startedAt":"nope","ok":"yes"}]}}}
        """#
        let state = try decode(json)
        let s = try XCTUnwrap(state.sessions["s"])
        XCTAssertEqual(Array(s.steps.keys), ["ok"])
        XCTAssertEqual(s.log.count, 2)
        XCTAssertEqual(s.log[0].label, "Editing")
        XCTAssertNil(s.log[1].startedAt)
        XCTAssertNil(s.log[1].ok)
    }

    func testBOMIsAccepted() throws {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(#"{"sessions":{}}"#.utf8))
        let state = try StateDecoder.decode(data)
        XCTAssertTrue(state.sessions.isEmpty)
    }

    func testInvalidJSONThrows() {
        XCTAssertThrowsError(try decode("{\"sessions\":{"))
        XCTAssertThrowsError(try decode("[1,2,3]"))
    }

    func testEmptyObjectDecodes() throws {
        let state = try decode("{}")
        XCTAssertTrue(state.sessions.isEmpty)
        XCTAssertNil(state.updatedAt)
    }

    func testReaderKeepsLastGoodStateOnPartialWrite() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cp-reader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("state.json")
        try Data(specExampleJSON.utf8).write(to: file)
        let reader = StateFileReader(url: file)
        var errors: [String] = []
        reader.onError = { errors.append($0) }
        XCTAssertTrue(reader.refresh())
        XCTAssertEqual(reader.state.sessions.count, 1)
        try Data("{\"sessions\":{\"a\":".utf8).write(to: file)
        reader.refresh(now: Date().addingTimeInterval(5))
        XCTAssertEqual(reader.state.sessions.count, 1)
        XCTAssertEqual(errors.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("state.lock").path))
    }

    func testFixtureFilesDecode() throws {
        // Tests/ProgressCoreTests/DecodeTests.swift -> mac/ClaudeProgress/Fixtures
        let here = URL(fileURLWithPath: #filePath)
        let fixtures = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
        let files = try FileManager.default.contentsOfDirectory(atPath: fixtures.path).filter { $0.hasSuffix(".json") }
        XCTAssertGreaterThanOrEqual(files.count, 4)
        for f in files {
            let data = try Data(contentsOf: fixtures.appendingPathComponent(f))
            let state = try StateDecoder.decode(data)
            XCTAssertFalse(state.sessions.isEmpty, "\(f) has no sessions")
            let engine = ProgressEngine()
            let d = engine.build(state: state, now: n, options: DisplayOptions(), bgInfo: { _ in nil })
            XCTAssertFalse(d.cards.isEmpty, "\(f) shows no cards at now = n")
        }
    }

    func testWorkingFixtureMatchesSpecNumbers() throws {
        let here = URL(fileURLWithPath: #filePath)
        let file = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures").appendingPathComponent("working-two-sessions.json")
        let state = try StateDecoder.decode(try Data(contentsOf: file))
        let d = ProgressEngine().build(state: state, now: n, options: DisplayOptions(), bgInfo: { _ in nil })
        XCTAssertEqual(d.header.title, "Claude is working in 2 chats")
        XCTAssertEqual(d.mini.count, "2 chats  ·  65%  ·  ~14s left")
    }
}

/// Notes engine, background rows and the card list order.
final class BehaviourTests: XCTestCase {

    func testNotesGroupWithinTenSeconds() {
        let engine = NotesEngine(appStart: 0)
        let a = Note(id: "a", sessionId: "a", kind: .done, line1: "Done  ·  app", line2: "x", mini: "m", at: 0,
                     parts: [NotePart(folder: "app", kind: .done)])
        let b = Note(id: "b", sessionId: "b", kind: .failed, line1: "Failed  ·  site", line2: "y", mini: "m", at: 0,
                     parts: [NotePart(folder: "site", kind: .failed)])
        engine.add(a, now: 1000)
        engine.add(b, now: 5000)
        XCTAssertEqual(engine.notes.count, 1)
        XCTAssertEqual(engine.notes.first?.line1, "2 jobs finished")
        XCTAssertEqual(engine.notes.first?.line2, "app, site  ·  1 failed")
        XCTAssertEqual(engine.notes.first?.kind, .failed)
        let c = Note(id: "c", sessionId: "c", kind: .done, line1: "Done  ·  x", line2: "z", mini: "m", at: 0,
                     parts: [NotePart(folder: "x", kind: .done)])
        engine.add(c, now: 60_000)
        XCTAssertEqual(engine.notes.count, 2)
        XCTAssertEqual(engine.notes.first?.line1, "Done  ·  x")
        engine.clearAll(now: 61_000)
        XCTAssertTrue(engine.notes.isEmpty)
        XCTAssertTrue(engine.undoAvailable(now: 62_000))
        engine.undoClear(now: 62_000)
        XCTAssertEqual(engine.notes.count, 2)
    }

    func testNoteHeldWhileCardShown() {
        let engine = NotesEngine(appStart: 0)
        var s = Session()
        s.cwd = "/Users/me/app"
        s.lastTurnStartedAt = 1_000_000
        s.finishedAt = 1_150_000
        s.lastTurnMs = 150_000
        let state = ProgressState(sessions: ["s": s])
        XCTAssertTrue(engine.update(state: state, now: 1_152_000, cardIds: ["s"], shownBg: [:]).isEmpty)
        let added = engine.update(state: state, now: 1_159_000, cardIds: [], shownBg: [:])
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(engine.notes.first?.line1, "Done  ·  app")
        // seen once only
        XCTAssertTrue(engine.update(state: state, now: 1_160_000, cardIds: [], shownBg: [:]).isEmpty)
    }

    func testBackgroundRowKeepsFinishedCard() {
        var s = Session()
        s.cwd = "/Users/me/app"
        s.lastTurnStartedAt = n - 60_000
        s.finishedAt = n - 20_000
        var b = Bg()
        b.label = "Render video"
        b.cat = "render"
        b.startedAt = n - 50_000
        b.out = "/private/tmp/x/tasks/b1.output"
        s.bg = ["b1": b]
        let state = ProgressState(sessions: ["s": s])
        let info = BgInfo(exit: nil, pct: 40, line: "frame 120/300", at: n - 1000)
        let d = ProgressEngine().build(state: state, now: n, options: DisplayOptions(), bgInfo: { _ in info })
        XCTAssertEqual(d.cards.count, 1)
        XCTAssertEqual(d.cards.first?.clock, "Replied")
        XCTAssertEqual(d.cards.first?.nowLabel, "Reply done")
        XCTAssertEqual(d.cards.first?.bgRows.first?.right, "40%  ·  50s")
        XCTAssertEqual(d.header.title, "Running in the background")
        XCTAssertEqual(d.bgN, 1)
    }

    func testFirstSeenOrderIsKept() {
        let engine = ProgressEngine()
        var a = videoSession()
        let b = formSession()
        _ = engine.build(state: ProgressState(sessions: ["b": b]), now: n, options: DisplayOptions(), bgInfo: { _ in nil })
        a.turnStartedAt = n - 30_000
        let d = engine.build(state: ProgressState(sessions: ["a": a, "b": b]), now: n, options: DisplayOptions(), bgInfo: { _ in nil })
        XCTAssertEqual(d.cards.map { $0.id }, ["b", "a"])
    }

    func testNeedsYouHeaderAndNotice() {
        var s = videoSession()
        s.needsYou = NeedsYou(since: n - 10_000, message: "Claude needs your permission to use Bash")
        let d = ProgressEngine().build(state: ProgressState(sessions: ["v": s]), now: n, options: DisplayOptions(), bgInfo: { _ in nil })
        XCTAssertEqual(d.header.title, "Claude needs you")
        XCTAssertEqual(d.mini.title, "Needs you")
        XCTAssertEqual(d.cards.first?.notice?.kind, .needsYou)
        XCTAssertEqual(d.cards.first?.notice?.text, " to use Bash  ·  waiting 10s")
        XCTAssertEqual(d.cards.first?.clock, "16s  ·  paused")
        XCTAssertTrue(d.cards.first?.clock.hasSuffix("  ·  paused") ?? false)
    }
}
