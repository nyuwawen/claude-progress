import Foundation
@testable import ProgressCore

// The spec's snapshot sample (section 4): n = 1_800_000_000_000, now = n.
let n: Double = 1_800_000_000_000

func mkStep(key: String, cat: String, label: String, detail: String, start: Double,
            end: Double? = nil, est: Double? = nil, ok: Bool? = nil, by: String? = nil, agent: String? = nil) -> Step {
    var s = Step()
    s.key = key
    s.cat = cat
    s.label = label
    s.detail = detail
    s.startedAt = start
    s.endedAt = end
    s.estimateMs = est
    s.ok = ok
    s.by = by
    s.agent = agent
    return s
}

func videoSession() -> Session {
    var s = Session()
    s.cwd = "C:\\Projects\\video-project"
    s.title = "Render the product intro video in 4K"
    s.updatedAt = n
    s.turnStartedAt = n - 26000
    s.turnEstimateMs = 40000
    s.pausedMs = 0
    s.steps = ["v3": mkStep(key: "Bash:ffmpeg:render", cat: "render", label: "Rendering (ffmpeg)",
                            detail: "Render frames into intro-4k.mp4", start: n - 17000, est: 13000)]
    s.log = [
        mkStep(key: "Read", cat: "read", label: "Reading", detail: "timeline.json", start: n - 24500, end: n - 23000, est: 1350, ok: true),
        mkStep(key: "Edit", cat: "edit", label: "Editing", detail: "render-settings.json", start: n - 21000, end: n - 19500, est: 2018, ok: true)
    ]
    return s
}

func formSession() -> Session {
    var s = Session()
    s.cwd = "C:\\Projects\\website"
    s.title = "Fix the contact form validation"
    s.updatedAt = n
    s.turnStartedAt = n - 15000
    s.turnEstimateMs = 40000
    s.pausedMs = 0
    s.steps = ["f5": mkStep(key: "Bash:npm", cat: "run", label: "Running npm", detail: "Run the test suite again",
                            start: n - 2500, est: 5000)]
    s.log = [
        mkStep(key: "Grep", cat: "read", label: "Searching code", detail: "validateEmail", start: n - 13800, end: n - 12300, est: 1500, ok: true),
        mkStep(key: "Edit", cat: "edit", label: "Editing", detail: "contact.js", start: n - 10500, end: n - 8500, est: 2018, ok: true),
        mkStep(key: "Bash:npm", cat: "run", label: "Running npm", detail: "Run the test suite", start: n - 8500, end: n - 4000, ok: false),
        mkStep(key: "Edit", cat: "edit", label: "Editing", detail: "contact.js", start: n - 4000, end: n - 2500, est: 2018, ok: true)
    ]
    return s
}

/// The first example in spec 1.3, verbatim apart from the session key.
let specExampleJSON = #"""
{"sessions":{"3f1c-uuid":{
  "cwd":"/Users/me/code/my-app","title":"Fix the login form validation",
  "updatedAt":1796679458408,"turnStartedAt":1796679371505,"turnEstimateMs":28938,
  "steps":{"toolu_01A":{"key":"Bash:npm","cat":"run","label":"Running npm","detail":"Run the test suite",
                        "startedAt":1796679455000,"estimateMs":5200}},
  "log":[{"key":"Edit","cat":"edit","label":"Editing","detail":"login.js","startedAt":1796679440000,
          "estimateMs":2018,"endedAt":1796679441900,"ok":true}],
  "finishedAt":null,"lastTurnMs":23332,"lastTurnStartedAt":1796679335397,
  "pausedMs":0,"needsYou":null,"waiting":false,"endedOn":null,"teamDoneAt":null,"promptChars":31}},
 "updatedAt":1796679458408}
"""#

/// The finished-job and helper/background examples in spec 1.3, wrapped into sessions.
let specFinishedAndHelperJSON = #"""
{"sessions":{
 "done-1":{"turnStartedAt":null,"finishedAt":1796679071715,"lastTurnStartedAt":1796679066441,"lastTurnMs":5274,
 "pausedMs":0,"endedOn":null,"needsYou":null,"waiting":false,
 "log":[{"key":"Edit","cat":"edit","label":"Editing","detail":"notes.md","startedAt":1796679069501,
         "estimateMs":2018,"endedAt":1796679069702,"ok":true}], "steps":{}},
 "helper-1":{"cwd":"/Users/me/code/app","updatedAt":1796679140000,"turnStartedAt":1796679100000,
 "steps":{"agent-ac13b0":{"key":"agent:general-purpose","cat":"agent","label":"Helper agent (general-purpose)",
  "detail":"","startedAt":1796679139559,"estimateMs":null,"agent":"ac13b0","who":"general-purpose","role":"other","done":15}},
 "waiting":true,
 "needsYou":{"since":1796679500000,"message":"Claude needs your permission to use Bash"},
 "bg":{"bkf69lkx8":{"label":"Sample widget every 30s","detail":"Sample widget every 30s","cat":"run",
  "startedAt":1796678891747,"out":"/private/tmp/claude/x/tasks/bkf69lkx8.output","by":"af0d94"}}}
},"updatedAt":1796679140000}
"""#
