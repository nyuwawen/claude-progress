# Claude Progress for macOS: build spec (v1)

This document is everything the Mac app needs. You should not have to read the Windows code.
References like `ps1:1653` point at `ClaudeProgress.ps1` and `hook.js:286` at `hook.js`, for reviewers only.

The Mac app is a **read-only viewer**. `hook.js` (Node, unchanged, shared with Windows) is the only writer of the data files. The app reads them on a timer, works out what to show with pure functions, and draws a floating panel.

---

## 1. Data contract

### 1.1 Files

All files live in `~/.claude-progress/` (`hook.js:14`: `os.homedir()/.claude-progress`, or `$CLAUDE_PROGRESS_DIR` when set; the demo sets it to `~/.claude-progress/demo`).

| File | Writer | Reader | Notes |
|---|---|---|---|
| `state.json` | hook.js | **app** | All live data. The only file the app must parse. |
| `history.json` | hook.js | nobody in the app | Past step durations. The hook copies estimates *into* state.json, so the app never reads this. |
| `jobs.jsonl` | hook.js | nobody in the app | One line per finished job, for testers. Ignore. |
| `state.lock` | hook.js | **never touch** | Writer-writer lock. The app must not create, read or delete it. |
| `state.json.<pid>.tmp` | hook.js | ignore | Temp file before atomic rename. |
| `alive` | **app** | hook.js | App touches it every 5 s, deletes it on Quit (see section 5). |
| `crashed` | app (optional) | hook.js | Crash-restart note. Later. |

All timestamps are JavaScript epoch **milliseconds** (`Date.now()`, doubles in JSON). All durations are ms.

### 1.2 `state.json`

```
{ "sessions": { "<sessionId>": Session, ... }, "updatedAt": <ms> }
```

`sessionId` is the Claude Code session UUID. Keys starting with `chat:` are regular desktop chats (Windows-only feeder for now; show them like any other session). Sessions not updated for 24 h are removed by the hook.

**Session**

| Field | Type | Meaning / lifecycle |
|---|---|---|
| `cwd` | string? | Project folder (last seen). |
| `title` | string? | The prompt that started the job, whitespace collapsed, max 60 chars with a trailing `…`. Set on every prompt, kept after the job ends. |
| `updatedAt` | ms | Set on every hook event. |
| `turnStartedAt` | ms \| null | **Non-null means a job is running.** Set when the prompt arrives (or the first tool/helper event if there was none). Set to null when the job ends. |
| `turnEstimateMs` | ms \| null | Expected job length, captured at job start: median of past job lengths. Null when there is no history. |
| `steps` | {id: Step} | Steps running right now. Keyed by `tool_use_id`. |
| `log` | [Step] | Steps finished in this job (each has `endedAt`, `ok`). Max 60. Cleared at job start (helper rows kept if helpers still work). |
| `finishedAt` | ms \| null | When the last job ended. Null while a job runs. |
| `lastTurnStartedAt` | ms | Start of the last finished job. |
| `lastTurnMs` | ms | Working time of the last finished job (waits for the user excluded). |
| `pausedMs` | ms | Total time this job has waited for the user so far (0 at job start). |
| `needsYou` | null \| `{since: ms, message: string}` | Claude is blocked on a permission prompt or a question. Cleared by any later event of this session. `message` max 80 chars. |
| `waiting` | bool | Reply done, but helper agents are still working; the job stays running until they stop. |
| `endedOn` | null \| `{error: string, at: ms}` | The job ended on an API error (`rate_limit`, `server_error`, ...), not a reply. Cleared at job start. |
| `teamDoneAt` | ms \| null | When the last helper finished. Internal; ignore. |
| `promptChars` | int | Prompt length. Ignore. |
| `bg` | {taskId: Bg}? | Commands Claude started in the background. Dropped by the hook after 12 h. Max 50. |

**Step** (in `steps` and `log`)

| Field | Type | Meaning |
|---|---|---|
| `key` | string | History key, e.g. `Read`, `Bash:ffmpeg:render`, `mcp__x__y`. |
| `cat` | string | Category: `read` `edit` `run` `render` `web` `agent` `other`. (The app adds a synthetic `think`.) |
| `label` | string | e.g. `Reading`, `Running npm`, `Rendering (ffmpeg)`, `Helper agent (Explore)`. A helper's own step is prefixed: `Explore › Reading`. |
| `detail` | string | File name, command description, pattern... max 70 chars. May be empty. |
| `startedAt` | ms | |
| `estimateMs` | ms \| null | Median of past durations for this `key`, captured at start. |
| `pausedMs` | ms? | Time this step waited for the user. |
| `by` | string? | Present on steps run *by* a helper agent (its agent id). |
| `agent` | string? | Present on a helper agent's own row (its agent id). |
| `who`, `role` | string? | Helper type name and role (`review`, `build`, ... `other`). Team view only. |
| `done` | int? | Steps a helper finished. Team view only. |
| `endedAt`, `ok` | ms, bool | Log entries only. `ok:false` = the tool call failed. |

**Bg**: `{label, detail, cat, startedAt, out, by?}`. `out` is the absolute path of the file the command's output streams into (Claude Code's `tasks/<id>.output`). Progress and exit code come from reading that file (section 2.8).

### 1.3 Examples (redacted, real shapes)

A job running, with a step in progress:
```json
{"sessions":{"3f1c...-uuid":{
  "cwd":"/Users/me/code/my-app","title":"Fix the login form validation",
  "updatedAt":1796679458408,"turnStartedAt":1796679371505,"turnEstimateMs":28938,
  "steps":{"toolu_01A":{"key":"Bash:npm","cat":"run","label":"Running npm","detail":"Run the test suite",
                        "startedAt":1796679455000,"estimateMs":5200}},
  "log":[{"key":"Edit","cat":"edit","label":"Editing","detail":"login.js","startedAt":1796679440000,
          "estimateMs":2018,"endedAt":1796679441900,"ok":true}],
  "finishedAt":null,"lastTurnMs":23332,"lastTurnStartedAt":1796679335397,
  "pausedMs":0,"needsYou":null,"waiting":false,"endedOn":null,"teamDoneAt":null,"promptChars":31}},
 "updatedAt":1796679458408}
```

A finished job (card shows "Finished", then disappears after 8 s):
```json
{"turnStartedAt":null,"finishedAt":1796679071715,"lastTurnStartedAt":1796679066441,"lastTurnMs":5274,
 "pausedMs":0,"endedOn":null,"needsYou":null,"waiting":false,
 "log":[{"key":"Edit","cat":"edit","label":"Editing","detail":"notes.md","startedAt":1796679069501,
         "estimateMs":2018,"endedAt":1796679069702,"ok":true}], "steps":{}}
```

A helper agent working, plus a background command:
```json
"steps":{"agent-ac13b0":{"key":"agent:general-purpose","cat":"agent","label":"Helper agent (general-purpose)",
  "detail":"","startedAt":1796679139559,"estimateMs":null,"agent":"ac13b0","who":"general-purpose","role":"other","done":15}},
"waiting":true,
"bg":{"bkf69lkx8":{"label":"Sample widget every 30s","detail":"Sample widget every 30s","cat":"run",
  "startedAt":1796678891747,"out":"/private/tmp/claude/<...>/tasks/bkf69lkx8.output","by":"af0d94"}}
```
Needs you: `"needsYou":{"since":1796679500000,"message":"Claude needs your permission to use Bash"}`.

`history.json` (not read by the app): `{"turn":[52162,290444,41153],"Read":[305,341],"Bash:ffmpeg:render":[12000,14000,13000]}`; up to 12 values per key, 500 keys, values under 300 ms are never stored. Median = `sorted[floor(n/2)]` (upper median).

`jobs.jsonl` line: `{"startedAt":..,"endedAt":..,"ms":22607,"waitedMs":0,"kind":"code","project":"my-app","promptChars":42,"steps":2,"helpers":3}`.

### 1.4 Reading safely (`ps1:2633`)

- The hook writes `state.json.<pid>.tmp` then renames it over `state.json` (atomic on APFS). So a read sees a whole file or the previous one. Still: treat any parse error as "keep the last good state", log once to `~/.claude-progress/window-errors.log` (max 200 chars, never the file content: it holds prompt text).
- Refresh every **500 ms**. Skip the re-parse when `(mtime, size)` is unchanged and the last parse is under 2 s old.
- Refuse files over **5 MB** (keep last good state).
- Accept and strip a leading UTF-8 BOM.
- Decode leniently (`JSONSerialization`, not strict `Codable`). Any field may be missing, null, a string, NaN-ish. Rule: a number is valid only if finite (`finite(x)`); otherwise treat as missing. One bad session is skipped; it never hides the others.
- Never take `state.lock`. Readers don't need it.

### 1.5 Session phase (`ps1:2664`, `ps1:2124`)

Evaluated every refresh with `now`:

1. **working**: `turnStartedAt` set **and** `updatedAt` set **and** `now - updatedAt < 30 min`.
   - **needsYou** (a sub-phase): `waitSince(s, now) != nil` (2.2).
2. else **finished**: `finishedAt` set **and** `lastTurnStartedAt` set **and** (`now - finishedAt < DONE_MS` **or** the session has at least one background row shown, 2.8). `DONE_MS = 8000` (demo: `120000`).
   - outcome: **Stopped** if `endedOn` is an object with finite `at >= lastTurnStartedAt`; else **Failed** if Claude's own last step (log entries without `agent` and without `by`, sorted by `endedAt`, last one) has `ok == false`; else **Done**.
   - **Replied** (display only): outcome Done but a background row is still running.
3. else **idle**: no card.

---

## 2. Display logic (pure functions, Swift core)

Every function below is pure: inputs in, value out, `now` passed in. Put them in a `ProgressCore` module with no AppKit/SwiftUI imports.

### 2.1 `formatDuration(ms: Double) -> String` (`ps1:1196`)
`t = max(0, roundHalfEven(ms / 1000))`; `m = floor(t / 60)`; `m > 0 ? "\(m)m \(t%60 two digits)s" : "\(t)s"`. No hours (`62m 05s`).
**Rounding is banker's** (PowerShell `[math]::Round`): use `.toNearestOrEven`. `formatDurationShort` = same, then drop a trailing `" 00s"` (`"1m 00s"` → `"1m"`).

### 2.2 `waitSince(session, now) -> Double?` (`ps1:1205`)
`needsYou` must be an object; `since = finite(needsYou.since)`, `t0 = finite(turnStartedAt)`. Return nil if either is nil, `since < t0`, or `since > now + 5000`. Else `since`.

### 2.3 `chatName(cwd, title) -> String` (`ps1:1213`)
`folder` = last path component of `cwd` after trimming trailing `/` or `\` (split on both separators). If empty or it starts with `scratch-`, use `"No folder"`. With a title: `"\(folder)  ·  \(title)"` (two spaces either side of `·`). `chatFolder(...)` = the part before `  ·  `.

### 2.4 `EstimateStore` (`ps1:1651`, the `$script:est` table)
A mutable dictionary `id -> {value, original, bumps}` that lives in the view model across refreshes. **Clear it whenever no session is working.**

`estimate(id, spent, base, label, now) -> (value: Double?, notice: Notice?)`:
- `base == nil || base < 1500` → `nil` (no estimate; "learning").
- First call for `id`: store `{value: base, original: base, bumps: 0}`.
- If `spent >= value * 0.95`: `old = value`; `value = spent * 1.35 + 3000`; `bumps += 1`; if `label` given, notice text  
  `"↻ \(label) is running long (usually \(fmt(original))). Added +\(fmt(value-old)), about \(fmt(value-spent)) left now."`, shown until `now + 7000`.
- Return `value`.

Step id = the key in `steps`. Job id = `"\(sessionId)-turn-\(Int(turnStartedAt))"`.

### 2.5 `timeline(session, startAt, endAt, now, running) -> (segs, rows, items)` (`ps1:1672`)
- `items` = every log entry (`live=false`, `end=endedAt`) plus, if `running`, every running step (`live=true`, `end=now`, `id`=its key, `base=estimateMs`, `helper = by != nil || agent != nil`). `paused = max(0, finite(pausedMs) ?? 0)`. Sort by `start` ascending.
- `cursor = startAt`. For each item:
  - gap `= item.start - cursor`. If gap > **800**: add segment `{cursor, item.start, "think"}`. If gap > **1500**: also add row `"Thinking / planning"` (cat think).
  - segment `{max(item.start, cursor), item.end, item.cat}` if its end > its start (parallel steps are clipped, never overlapped).
  - add the item as a row; `cursor = max(cursor, item.end)`.
- If no item is live and `endAt - cursor > 800`: add segment think `{cursor, endAt}` and row `running ? "Thinking / writing the reply" : "Writing the reply"` (row is live when running).

### 2.6 `activeCard(sessionId, s, now, store, lead) -> ActiveCardVM` (`ps1:1939`)
```
t0       = turnStartedAt
nySince  = waitSince(s, now)
tnow     = nySince != nil ? min(now, nySince) : now        // clock stops while waiting
waitNow  = nySince != nil ? max(0, now - nySince) : 0
paused   = max(0, pausedMs ?? 0)
spent    = max(0, tnow - t0 - paused)
clock    = fmt(spent)                     // needsYou: "\(fmt(spent))  ·  paused"
```
**Current step** = the live item with the latest `start` (helper steps included). Title text `label`, plus `"   (+N more in parallel)"` when N other items are live. Detail line = `detail`. With no live item: label `"Thinking / writing the reply"`, no step panel.
```
stepSpent = max(0, (helper ? now : tnow) - start - paused)
stepEst   = store.estimate(stepId, stepSpent, estimateMs, label, now)
nil  → step bar pulses; pct text ""; "\(fmt(stepSpent)) elapsed  ·  first time for this kind of step  ·  learning"
else → pct = min(99, stepSpent / stepEst * 100); show floor(pct) + "%"
       stepRemaining = stepEst - stepSpent
       "\(fmt(stepSpent)) elapsed  ·  about \(fmt(stepRemaining)) left" + (bumps>0
         ? "  ·  re-estimated \(bumps)x (usually \(fmt(original)))" : "  ·  usually \(fmt(original))")
```
Step header: `"THIS STEP  ·  " + categoryName(cat).uppercased()` (`PAUSED` instead while needsYou).

**Whole job**:
```
turnEst = store.estimate(jobId, spent, turnEstimateMs, nil, now)
if turnEst != nil && spent + stepRemaining + 2000 > turnEst {
    turnEst = spent + stepRemaining + 2000; store[jobId].value = turnEst   // bumps unchanged
}
nil  → pct nil; "\(fmt(spent)) elapsed  ·  \(log.count) steps done  ·  no estimate yet, it learns from each job"
else → jobPct = min(99, spent / turnEst * 100); jobLeft = turnEst - spent
       "\(fmt(spent)) elapsed  ·  about \(fmt(jobLeft)) left  ·  \(log.count) steps done"
       + ((bumps > 0 || turnEst > original + 1000) ? "  ·  re-estimated (usually \(fmt(original)))" : "")
       jobPctAhead = nySince != nil ? jobPct : min(99, (spent + lead) / turnEst * 100)
```
If `waiting` and K helper rows (`agent` set) are running, append `"  ·  reply done, waiting for 1 helper agent"` / `"K helper agents"`.

**Segment layout** `segmentLayout(segs, startAt, scale, width, liveAt, lead) -> [(x, len, cat)]` (`ps1:1705`):
`scale = turnEst == nil ? max((now - t0 + lead) * 1.15, 1000) : turnEst + paused + waitNow`. For each seg: `end += lead` if `end >= liveAt - 1` (the live one); `x = min(w, (start - startAt)/scale*w)`; `len = min(max(2, (end-start)/scale*w), max(0, w-x))`. Think segments are 6 pt tall, centred; others full 12 pt. Finished cards: `scale = max(finishedAt - lastTurnStartedAt, 1000)`, `liveAt = 0`.

**Card notice** priority (`ps1:2030`): (1) needsYou; (2) Claude's own last log step (`agent` unset, sorted by `endedAt`) failed less than 45 s ago → `"✗ Failed: \(label)  ·  \(detail)"`; (3) an estimate notice whose `until > now`; (4) none.

`needsYouText(message, waitNow)`: strip a leading `"Claude needs your permission"` then a leading `"Claude "` (with surrounding spaces). Bold `"Needs your OK"`, then `" \(msg)"` if msg starts with `"to "`, else `"  ·  \(msg)"` if non-empty, then `"  ·  waiting \(fmt(waitNow))"`. Short form (mini bar, slim row): `"Needs your OK  ·  \(fmtShort(waitNow))"`.

**Activity rows** (`ps1:1755`): rows from `timeline` minus rows with `agent` set, sorted `start` descending, first `maxRows` (8 with one card shown, 4 with more). Text `"\(label)  ·  \(detail)"` or `label`. Mark: live `▶` (cat colour), `ok==false` `✗` (fail colour), think `●` small (think colour), else `✓` (cat colour). Duration = `end - start - paused` (minus `waitNow` too for a live non-helper row), floored at 0; live rows with a stored estimate show `"\(fmt(spent)) / ~\(fmt(est.value))"`.

### 2.7 `finishedCard(s, now, bgRunning, othersShown) -> FinishedCardVM` (`ps1:2106`)
`took = max(0, finishedAt - lastTurnStartedAt - paused)`. Clock = outcome word (`Done`/`Failed`/`Stopped`, or `Replied`). Big label `Finished` / `Failed` / `Stopped` / `Reply done`, coloured done / fail / wait. Job pct `100%`. Text `"Took \(fmt(took))  ·  \(log.count) steps"` + `"  ·  \(f) failed"` if any log entry failed. No step panel, no notice.
**Compact row**: when other cards are shown, no background row runs, the card has shown "Finished" for ≥ 1200 ms, and `DONE_MS - (now - finishedAt) > 2000`, fold to one line: `"\(Outcome)  ·  \(fmt(took))  ·  \(n) steps[  ·  f failed]"`.

### 2.8 Background rows (`ps1:2181` `Get-BgInfo`, `ps1:2232`)
`parseBgOutput(tail: Data, mtime) -> BgInfo{exit: Int64?, pct: Double?, line: String, at: mtime}`:
- Only open `out` if it matches `/tasks/[\w.-]+\.output$`, is not a network path, and (after resolving symlinks) is inside the temp folder (`NSTemporaryDirectory()`, `/tmp`, `/private/tmp`) or `~/.claude/`. Otherwise no row.
- Read the last **8192 bytes** (shared read). Cache by `(size, mtime)`.
- Decode UTF-8 (UTF-16LE if BOM `FF FE` or zero bytes present; the trailing exit marker is still UTF-8). Remove NULs, BOM, OSC (`ESC ] ... BEL|ESC \`) and CSI (`ESC [ [0-9;?]* letter`) sequences.
- Lines: split on `\n`; within each keep text after the last `\r`; trim; drop empty.
- `exit`: text ends with `[exited with code N]` (N may be negative or > Int32). Remove that line.
- `pct`: scan the **last 3** lines newest first; first match wins:
  - percent `(?<![\d.])(\d{1,3}(?:\.\d+)?)\s*%` with value ≤ 100; else
  - count `(?<![\w/:.-])(\d+)\s*/\s*(\d+)(?![\w/:.%-])` with denominator ≥ 10 and numerator ≤ denominator → `100*a/b`.
- `line` = last line, cut at 90 chars + `...`.

`bgShown(s, now)`: per bg entry with readable info: running = `exit == nil`. Skip running ones silent for > 600 000 ms (`now - at`). Skip finished ones older than 90 000 ms. Sort running first, then by `startedAt`.
Row: name `label`; right text running `"\(pct ?? "running")  ·  \(fmt(now - startedAt))"` (pct as `floor` + `%`), finished `"done  ·  \(fmt(at - startedAt))"` or `"failed (code \(exit))  ·  ..."`; 5 pt bar at `pct`, or 15 % at 40 % opacity when unknown, 100 % when finished (done colour if exit 0 else fail); under it the `line` in mono (`"Waiting for output…"` if empty).

### 2.9 Card list (`ps1:2657`)
`working` sorted by `turnStartedAt` ascending, then `finished` sorted by `finishedAt` descending, concatenated, first **10**. Then **display order = first-seen order**: each id gets an increasing number the first time it appears; it keeps it until its card has left. (A card never jumps when its chat finishes or restarts.)

### 2.10 Header (`ps1:2736`)
`needN` = working sessions with a card and `waitSince != nil`; `bgN` = running background rows on cards; `doneN` = finished cards (+ cards still animating out) minus finished cards whose bg still runs.

| Condition (first true) | Dot | Title |
|---|---|---|
| needN > 0 | wait | `Claude needs you` / `Claude needs you in N chats` |
| working > 0 | accent | `Claude is working` / `Claude is working in N chats` |
| bgN > 0 | accent | `Running in the background` / `N running in the background` |
| finished > 0 | done | `Claude finished` |
| else | done | `Claude is idle` (with hide-idle on: `Claude is idle  ·  I'll appear when Claude works`) |

Count (right side): with bgN > 0, join the non-zero parts of `N needs you`, `N working`, `N done`, `N in background` by `"  ·  "`. Otherwise, if any card or doneN > 0: `"[N needs you  ·  ]W working  ·  D done"`, else empty.

### 2.11 Mini bar (`ps1:2760`)
Title: `N need you` / `Needs you` / `Working` / first bg label (cut at 26) / `Finished` / `Idle`. If a note exists and nobody needs you, the title is the newest note's `mini` text (and with nothing working the dot takes the note's colour).
Count + 5 pt bar, first match:
- needs you: bar wait colour at that card's `jobPct`; count `"\(chatFolder)  ·  \(fmt(waitNow))"` or `"longest \(fmt(maxWait))"`.
- working (first working card): `"[N chats  ·  ]\(floor(jobPct))%  ·  ~\(fmt(jobLeft)) left"` (bar accent at jobPct); no estimate: `"\(fmt(spent)) elapsed  ·  learning"`, bar 15 %.
- bg: `floor(pct)%` or label (cut 18), bar at pct or 15 %.
- note only: `"+K"` extra notes, no bar. finished: `done`, bar full. else empty, no bar.
- note in title while working: count `"W working[  ·  P%]"`.

### 2.12 Notes (`ps1:2317`)
Decided from state every refresh (also while hidden). Not in demo mode.
- On a session that is working again: remove its `done` notes (failure/error notes stay).
- For a finished session: only if `finishedAt >= appStartTime` and `now - finishedAt <= 60 000`, once per `"\(id)|\(lastTurnStartedAt)"` (forget keys after 24 h).
- `jobNotice(id, s) -> Note?` (`ps1:2339`): `took = lastTurnMs` if finite and ≥ 0, else `finishedAt - lastTurnStartedAt - pausedMs`. `folder = chatFolder`.
  - error (`endedOn` valid, see 1.5): need `took ≥ 30 000`. kind `error`, line1 `"Stopped  ·  \(folder)"`, line2 `"\(long)  ·  after \(fmt(took))"`, mini `"Stopped  ·  \(folder)  ·  \(short)"`. Names: `rate_limit` Rate limit reached/Rate limit; `authentication_failed` Signed out of Claude/Signed out; `oauth_org_not_allowed` Not allowed by your organization/Not allowed; `account_on_hold` Account on hold/Account on hold; `billing_error` A billing problem/Billing; `invalid_request` The request was refused/Refused; `model_not_found` Model not available/No model; `server_error` Claude's servers had a problem/Server error; `max_output_tokens` The reply got too long/Reply too long; `cloud_credential_error` Cloud sign-in failed/Sign-in; other: Claude hit an error/Error.
  - Claude's own last step failed: need `took ≥ 30 000`. kind `failed`, line1 `"Failed  ·  \(folder)"`, line2 `"Last step failed: \(label)  ·  \(fmt(took))"`, mini `"Failed  ·  \(folder)"`.
  - else need `took ≥ 120 000`. kind `done`, line1 `"Done  ·  \(folder)"`, line2 `"Took \(fmt(took))  ·  \(n) steps"` + `"  ·  1 step failed"` / `"  ·  F steps failed"`, mini `"Done  ·  \(folder)  ·  \(fmt(took))"`.
- A newer note for the same session replaces the older one. Notes arriving within **10 s** of the newest note join it as a group: line1 `"N jobs finished"`, line2 `"\(unique folders joined by ", ")  ·  \(B failed | No problems)"`, mini `line1 + "  ·  B failed"`, kind `failed` if any member isn't `done`.
- Background command that ran ≥ 30 s and ended (seen once per task id): `"Finished in the background  ·  folder"` / `"Failed in the background  ·  folder"`, line2 `"\(label)  ·  \(fmt(took))[  ·  exit code N]"`.
- Show newest 3; then `"Show K more"`/`"Show fewer"` and `"Clear all"` (then `"Notes cleared · Undo"` for 5 s). Click a note or its × to dismiss. `done` notes expire after 1 h; others stay until dismissed.
- While the finished card is still on screen, the note is held and added when the card leaves.
- Sound: play once when a note is added; if no note, a working→finished card that was busy > 30 s chimes.

### 2.13 Test cases (expected outputs from the real logic)

| # | Function | Input | Expected |
|---|---|---|---|
| 1 | formatDuration | 0 / 59 400 / -500 | `0s` / `59s` / `0s` |
| 2 | formatDuration | 2 500 / 3 500 (half-even) | `2s` / `4s` |
| 3 | formatDuration | 59 500 / 90 000 / 3 725 000 | `1m 00s` / `1m 30s` / `62m 05s` |
| 4 | formatDurationShort | 60 000 / 65 000 | `1m` / `1m 05s` |
| 5 | chatName | cwd `C:\Projects\video-project`, title `Render the product intro video in 4K` | `video-project  ·  Render the product intro video in 4K` |
| 6 | chatName | `/Users/me/app/`, nil / `/tmp/scratch-42`, nil / nil, nil | `app` / `No folder` / `No folder` |
| 7 | waitSince | t0=1000, since=900 / since=now+6000 / since=2000 | nil / nil / 2000 |
| 8 | estimate | base 1499 | nil |
| 9 | estimate | base 13 000, spent 12 000 | 13 000, bumps 0 |
| 10 | estimate | base 13 000, spent 12 350, label `Rendering (ffmpeg)` | 19 672.5, bumps 1, notice `↻ Rendering (ffmpeg) is running long (usually 13s). Added +7s, about 7s left now.` |
| 11 | activeCard (fixture "video", 4.1) | now = n | step `65%`, `17s elapsed  ·  about 9s left  ·  re-estimated 1x (usually 13s)`; job `65%`, `26s elapsed  ·  about 14s left  ·  2 steps done`; clock `26s` |
| 12 | activeCard (fixture "form") | now = n | step `50%`, `2s elapsed  ·  about 2s left  ·  usually 5s`; job `37%`, `15s elapsed  ·  about 25s left  ·  4 steps done`; no notice |
| 13 | activeCard job growth | t0=0, now=25 000, turnEst 30 000, step est 10 000 started 4 000 (stepSpent 21 000 → bumped 31 350, remaining 10 350) | turnEst 37 350, pct `66%`, text ends `  ·  re-estimated (usually 30s)` |
| 14 | activeCard | turnEstimateMs null, spent 12 000, 3 log | pct nil, `12s elapsed  ·  3 steps done  ·  no estimate yet, it learns from each job` |
| 15 | activeCard | step estimateMs null, stepSpent 4 000 | step pct `""`, `4s elapsed  ·  first time for this kind of step  ·  learning` |
| 16 | timeline | start 0; log A 900–2 000; B 3 600–4 000; now/end 4 500, running, no steps | segs: think 0–900, A, think 2 000–3 600, B; rows: A, `Thinking / planning`, B; no trailing think (500 ≤ 800) |
| 17 | timeline | not running, log ends 1 000, endAt 3 000 | trailing think 1 000–3 000, row `Writing the reply` |
| 18 | phase | working, updatedAt now−31 min | idle |
| 19 | phase | finishedAt now−7 s / now−9 s / now−9 s with running bg | finished / idle / finished |
| 20 | outcome | endedOn.at ≥ t0 / own last failed / helper (`by`) last failed but own last ok | Stopped / Failed / Done |
| 21 | jobNotice | done, lastTurnMs 119 000 / 120 000, 5 log, folder `app` | nil / `Done  ·  app`, `Took 2m 00s  ·  5 steps` |
| 22 | jobNotice | endedOn `rate_limit`, took 45 000 | `Stopped  ·  app`, `Rate limit reached  ·  after 45s`, mini `Stopped  ·  app  ·  Rate limit` |
| 23 | parseBgOutput | `frame 120/300\n` / `a\rProgress 45%\rProgress 46%` / `done 1000%` / `took 12/34ms` / `3/5` | 40 / 46 / nil / nil / nil |
| 24 | parseBgOutput | `\e[32m50%\e[0m\n[exited with code 1]\n` | pct 50, exit 1, line `50%` |
| 25 | needsYouText | msg `Claude needs your permission to use Bash`, waitNow 65 000 | `Needs your OK to use Bash  ·  waiting 1m 05s`; short `Needs your OK  ·  1m 05s` |
| 26 | header / mini | both fixture sessions working | `Claude is working in 2 chats`, count `2 working  ·  0 done`; mini `Working`, `2 chats  ·  65%  ·  ~14s left` |
| 27 | segmentLayout | w 384, startAt 0, scale 40 000, seg 0–10 000, lead 0 | x 0, len 96 |

---

## 3. UI

### 3.1 Window (`ps1:151`)
Content width **440 pt** (mini: **330**), plus a 14 pt transparent margin for the glow. Shell: corner radius 14, 1 pt border, padding 14 h / 12 v, vertical gradient-ish background (`bg1`→`bg2`, 60°), outer shadow blur 22, colour `glow` at `glowOpacity`. Tabular (monospaced) digits everywhere.

Top to bottom:
1. **Header row**: dot 9 pt (status colour) · title (13 pt semibold, text, truncates) · count (11 pt, muted) · [theme badge, later] · gear button 24 pt · minimize button 24 pt (`minus` / restore). In mini mode with a note: an × (dismiss newest note) left of the count.
2. **Mini track** (mini only): 5 pt, radius 2.5, `track` with `accent` fill.
3. **Notes box** (hidden in mini): each note radius 6, padding 10/6, 3 pt left bar (done / fail / wait colour), icon (`checkmark`, `exclamationmark.circle`, `exclamationmark.triangle`), line1 12 pt semibold text, line2 11 pt sub (failText for failed), × 20 pt. Background: `card` for done, `failBg` for failed, wait colour at alpha 0x2E for error. Then the "Show K more · Clear all" link row (11.5 pt sub, underline on hover).
4. **Session cards** (10 pt apart).
5. **Legend** (when cards are shown and details on): 7 pt rounded squares + name, 10 pt muted, one per category; think is a 3 pt bar.

**Card** (radius 10, `card` bg, `cardBorder` 1 pt, padding 12/10; needs-you: border `wait` 1.5 pt):
1. dot 7 pt · chat name (11.5 pt, sub, truncates) · clock right (12.5 pt semibold, min width 46).
2. Now: label 15 pt semibold in category colour (sub while paused) · detail 11.5 pt **monospace**, muted.
3. `WHOLE JOB` (10 pt semibold muted) + pct right (11 pt semibold) · segmented bar 12 pt, radius 5, `track` · status text 11.5 pt sub, line height 17, wraps only between `·` phrases.
4. Team (later) · `IN THE BACKGROUND` rows.
5. `THIS STEP  ·  CATEGORY` + pct · 7 pt bar (radius 3.5) in category colour, pulses 0.25↔0.75 opacity over 900 ms when there is no estimate · status text.
6. Notice: radius 7, padding 8/5, `noticeBg`/`noticeText` (estimate), `failBg`/`failText` (failure), `waitBg`/`wait` with a 3 pt left `wait` bar (needs you).
7. Details (if on): 1 pt divider, `ACTIVITY`, rows (mark 18 pt wide, text 11.5 pt, duration right 11 pt muted).

### 3.2 Default theme "Normal" (`ps1:115`)
WPF hex is `#AARRGGBB`. Converted to `#RRGGBB @ alpha`:

| Token | Value | Token | Value |
|---|---|---|---|
| bg1 | #242220 @ 96 % | bg2 | #1A1816 @ 96 % |
| border | #FFFFFF @ 20 % | glow | #000000, opacity 0.45 |
| card | #FFFFFF @ 7.8 % | cardBorder | #FFFFFF @ 12 % |
| track | #FFFFFF @ 18 % | divider | #FFFFFF @ 13 % |
| text | #FFFFFF | sub | #C8C3BC |
| muted | #8C867E | accent | #D97757 |
| done | #7FB77E | fail | #E06C6C |
| wait | #E5B94E | waitBg | #E5B94E @ 25 % |
| noticeBg | #E5B94E @ 20 % | noticeText | #F2D58A |
| failBg | #E06C6C @ 18 % | failText | #F59B9B |

Categories: read #6FB3D2 · edit #7FB77E · run #E5B94E · render #D97757 · web #B48EDB · agent #E58FB4 · other #9AA0A6 · think #756F66. Names: Reading, Editing, Running, Rendering, Web, Agent, Other, Thinking.
Fonts: Segoe UI → system font (SF Pro) with `monospacedDigit()`; Consolas/Cascadia Mono → SF Mono. Sizes as above, in points.

### 3.3 Placement (`ps1:710`, `ps1:1175`)
Default: bottom-right of the current screen's `visibleFrame`, 4 pt from the right and bottom edges. The window keeps its **right edge** and **bottom edge** ("home"); it grows upward as cards appear and is clamped to the screen (never taller than it). Dragging anywhere on the panel moves it and saves the new home (only if moved > 2 pt). "Move to bottom-right corner" resets. If the saved place is off every screen, fall back to the corner.

### 3.4 Interaction
Drag to move · double-click toggles mini · minimize button toggles mini · gear opens Settings · click a note or × dismisses · links Show more/fewer, Clear all, Undo · ⌘+scroll scales 60–200 % in 5 % steps (later). The panel never takes focus.

### 3.5 Motion (keep simple in v1)
Progress fills glide linearly toward a target `lead = 600 ms` ahead of now (so they move between 500 ms refreshes); when a value drops (re-estimate) animate back over 350 ms ease-out. Ease-out curve: cubic-bezier(0.23, 1, 0.32, 1). Parts appear/disappear with 240 ms / 180 ms height + fade. Cards leave with ~420 ms fade + scale 0.96 then collapse. Window fades in 200 ms / out 180 ms. Honour Reduce Motion (fades only). Snapshots use `lead = 0`.

### 3.6 v1 scope (MVP)

**v1:**
- `NSPanel` (non-activating, `.floating` level, all Spaces, full-screen auxiliary, no Dock icon: `LSUIElement`), bottom-right, SwiftUI content.
- Menu-bar item: **Show/Hide**, **Run Demo**, **Settings…** (Show activity details, Minimized bar, Hide when idle, Play sounds, Notifications, Move to bottom-right corner), **Quit**. Store prefs in `UserDefaults` (`details`, `mini`, `hideIdle`, `sound`, `notify`, `left/top/right/corner`).
- Session cards (header, now, whole job + segments, this step, notice, activity, background rows), header, legend, mini bar.
- Notes in the window (2.12) **and** macOS notifications (`UNUserNotificationCenter`) for: a new needs-you (once per `sessionId + needsYou.since`), and every note that is added (done / failed / stopped / background). Respect the `notify` and `sound` prefs.
- Hide when idle: hidden when no cards, no notes and the app has been open > 6 s.
- Normal theme only. Neutral performance (500 ms refresh).
- `alive` heartbeat (section 5).

**Later:** DADA and Ren themes, theme badge, "Show only progress" slim rows, Team view (helper pipeline), performance modes, size/zoom, compact finished rows (v1 may just remove finished cards after 8 s), the style picker, crash-restart note, desktop-chat watcher, install-timing note.

---

## 4. Demo mode (`demo.js`, `ps1:2582`)

The Windows window runs `node demo.js hook.js` with `CLAUDE_PROGRESS_DIR=~/.claude-progress/demo` and reads that folder's `state.json` instead. `demo.js` writes `history.json` first (`turn` 38/42/40 s → estimate 40 s; `Read` 1.2/1.5 s; `Grep` 1.5 s; `Edit` 1.8/2.2 s; `Write` 1.5 s; `Bash:ffmpeg:render` 12/14/13 s → 13 s), deletes `state.json`, then plays two sessions by piping events into hook.js:

- `demo-video` (cwd `C:\Projects\video-project`): prompt "Render the product intro video in 4K"; Read 1.5 s; 2 s think; `ffmpeg ...` render **24 s** (estimate 13 s, so it re-estimates twice); Write 1.5 s; 2.5 s; stop. ≈ 33 s.
- `demo-form` (starts at +4 s, cwd `C:\Projects\website`): "Fix the contact form validation"; Grep 1.5 s; Read 1 s; think 1.8 s; Edit 2 s; `npm test` 5 s **fails** (first time: "learning"); Edit 1.5 s; `npm test` 4.5 s (now estimated); stop. ≈ 24 s.

In demo mode: `DONE_MS = 120 000`, no notes, no notifications, prefs never saved, the window minimizes at 22 s and restores at 27 s, idle title "Demo finished - gear > Exit to close".
**Mac:** bundle `hook.js` and `demo.js` in `Contents/Resources`, find `node` (`/opt/homebrew/bin/node`, `/usr/local/bin/node`, then `/usr/bin/env node` via a login shell); if none, show "The demo needs Node.js". Paths in the demo are Windows-style: `chatName` must split on `\` too.

**CI snapshots:** do not depend on timing. Build a fixture state (the Windows `-Snapshot` sample, `ps1:2866`) with a fixed `n = 1_800_000_000_000` and `now = n`, render with `ImageRenderer` at 2x, `lead = 0`, to PNG artifacts (full panel and mini bar):
- `video`: cwd `C:\Projects\video-project`, title as above, `turnStartedAt n-26000`, `turnEstimateMs 40000`, step `v3` {render, `Rendering (ffmpeg)`, `Render frames into intro-4k.mp4`, start n-17000, est 13000}; log Read `timeline.json` n-24500→n-23000 ok; Edit `render-settings.json` n-21000→n-19500 ok.
- `form`: cwd `C:\Projects\website`, title "Fix the contact form validation", `turnStartedAt n-15000`, est 40000, step `f5` {run, `Running npm`, `Run the test suite again`, n-2500, est 5000}; log Searching code `validateEmail` n-13800→n-12300; Editing `contact.js` n-10500→n-8500; Running npm `Run the test suite` n-8500→n-4000 **ok:false**; Editing `contact.js` n-4000→n-2500.
Expected numbers: test cases 11, 12 and 26. Also run `demo.js` end-to-end in CI against a temp `CLAUDE_PROGRESS_DIR` and assert the core decodes every intermediate `state.json`.

---

## 5. Mac integration points

1. **Launch from the hook** (`hook.js:438`). `ensureWindow` already branches: on `darwin` it runs `/usr/bin/open -g -a "Claude Progress"`; elsewhere `schtasks.exe /run /tn "Claude Progress"`. It fires only on `SessionStart` (startup/resume/fork) and only when `~/.claude-progress/alive` is older than 20 s. So the app **must**: be named exactly `Claude Progress.app` and live in `/Applications` or `~/Applications`; touch `alive` every 5 s; delete `alive` on Quit (so a new session reopens it at once). Handle `applicationShouldHandleReopen` / a second launch as "show the panel" (Windows' show signal) and stay single-instance.
2. **Crash restart** (`hook.js:422`): optional later; the app writes `crashed` `{at, tries, launchedAt?}` on a fatal error. `launchedAt` must be refreshed on start.
3. **Background-task paths** (`hook.js:302`): the hook only records `bg` when `backgroundOutputPath` is under `os.tmpdir()` (on macOS `$TMPDIR`, `/var/folders/.../T/`) or `~/.claude`. **Verify on a Mac where Claude Code writes `tasks/*.output`** (often `/tmp/claude-<uid>/...` or `/private/tmp/...`). If it's under `/tmp`, `hook.js` `okPlace` needs `/tmp` and `/private/tmp` added (and `fs.realpathSync`, since `/var` and `/tmp` are symlinks to `/private/...`). The app applies the same rule (2.8).
4. **Install** (Windows: `install.ps1` copies to `~/.claude-progress/app` and runs `settings-hooks.js add <node> <hook.js>`). Mac equivalent: copy `hook.js` to `~/.claude-progress/app/`, then `node settings-hooks.js add "$(command -v node)" ~/.claude-progress/app/hook.js`. It writes the 10 hook events into `~/.claude/settings.json` (SessionStart `session`, UserPromptSubmit `prompt`, PreToolUse `pre`, PostToolUse/PostToolUseFailure `post`, Stop `stop`, StopFailure `stop-error`, SubagentStart/Stop `agent-start`/`agent-stop`, Notification `notify`). It refuses paths containing `$ \` " ! %`. Use an absolute node path (hooks don't get the login-shell `PATH`).
5. **Other Windows-only bits**, ignore on Mac: `PowerShell` tool keys (Mac only sees `Bash`), `chat-watch.ps1` (desktop chats), Task Scheduler, the named mutex/events, `EmptyWorkingSet`, `%USERPROFILE%` (use `FileManager.default.homeDirectoryForCurrentUser`).
6. **Errors**: append one line per new error to `~/.claude-progress/window-errors.log`; never let a refresh error stop the timer.
