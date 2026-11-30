// When the hook opens the window by itself: only when a Claude Code session starts (or is resumed)
// and the window isn't running. Closing it (or ending it in Task Manager) keeps it closed while
// Claude keeps working. CLAUDE_PROGRESS_LAUNCH_LOG makes the hook write "launch ..." to a file
// instead of starting anything.
const { test } = require('node:test')
const assert = require('node:assert')
const fs = require('fs')
const os = require('os')
const path = require('path')
const { spawnSync } = require('child_process')

const HOOK = path.join(__dirname, '..', '..', 'hook.js')
const setup = () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cp-reopen-'))
  return { dir, log: path.join(dir, 'launch.log') }
}
const send = (t, event, payload = {}) => spawnSync(process.execPath, [HOOK, event], {
  input: JSON.stringify({ session_id: 'S', ...payload }),
  env: { ...process.env, CLAUDE_PROGRESS_DIR: t.dir, CLAUDE_PROGRESS_LAUNCH_LOG: t.log }, encoding: 'utf8',
})
const launches = t => { try { return fs.readFileSync(t.log, 'utf8').trim().split('\n').filter(Boolean) } catch { return [] } }
// The window was closed a while ago: its heartbeat file is old.
const closedLongAgo = t => { const f = path.join(t.dir, 'alive'); fs.writeFileSync(f, ''); const old = new Date(Date.now() - 600000); fs.utimesSync(f, old, old) }
const running = t => fs.writeFileSync(path.join(t.dir, 'alive'), '')

test('closed window: Claude working (prompt, steps, stop) never reopens it', () => {
  const t = setup(); closedLongAgo(t)
  send(t, 'prompt', { prompt: 'go' })
  send(t, 'pre', { tool_name: 'Bash', tool_use_id: 'b1', tool_input: { command: 'ls' } })
  send(t, 'post', { tool_name: 'Bash', tool_use_id: 'b1', tool_input: { command: 'ls' } })
  send(t, 'notify', { notification_type: 'permission_prompt', message: 'Claude needs your permission to use Bash' })
  send(t, 'stop')
  assert.deepStrictEqual(launches(t), [])
})

test('a new Claude session opens a closed window', () => {
  const t = setup(); closedLongAgo(t)
  send(t, 'session', { source: 'startup' })
  assert.deepStrictEqual(launches(t), ['launch startup'])
})

test('resuming or forking a session opens it too; /clear and compaction do not', () => {
  const t = setup(); closedLongAgo(t)
  send(t, 'session', { source: 'clear' })
  send(t, 'session', { source: 'compact' })
  assert.deepStrictEqual(launches(t), [])
  send(t, 'session', { source: 'resume' })
  assert.deepStrictEqual(launches(t), ['launch resume'])
  closedLongAgo(t)
  send(t, 'session', { source: 'fork' })
  assert.deepStrictEqual(launches(t), ['launch resume', 'launch fork'])
})

test('a session start while the window is running starts nothing', () => {
  const t = setup(); running(t)
  send(t, 'session', { source: 'startup' })
  assert.deepStrictEqual(launches(t), [])
})

test('a second session start right after the first opens it only once (the first marks it as starting)', () => {
  const t = setup(); closedLongAgo(t)
  send(t, 'session', { source: 'startup' })
  send(t, 'session', { source: 'startup' })
  assert.deepStrictEqual(launches(t), ['launch startup'])
})

test('older Claude Code without a source field: a session start still opens it', () => {
  const t = setup(); closedLongAgo(t)
  send(t, 'session', {})
  assert.deepStrictEqual(launches(t), ['launch unknown'])
})

test('session events still never touch the job state; other events still record it', () => {
  const t = setup(); closedLongAgo(t)
  send(t, 'session', { source: 'startup' })
  assert.ok(!fs.existsSync(path.join(t.dir, 'state.json')))
  send(t, 'prompt', { prompt: 'go' })
  const s = JSON.parse(fs.readFileSync(path.join(t.dir, 'state.json'), 'utf8')).sessions.S
  assert.ok(s.turnStartedAt > 0)
})

const crashedAgo = (t, ms, tries = 0) => fs.writeFileSync(path.join(t.dir, 'crashed'), JSON.stringify({ at: Date.now() - ms, tries }))

// What the window's error handler writes when it stops on an error (it keeps tries and the last restart).
const trapWrites = t => {
  const f = path.join(t.dir, 'crashed'); let old = {}; try { old = JSON.parse(fs.readFileSync(f, 'utf8')) } catch {}
  fs.writeFileSync(f, JSON.stringify({ at: Date.now() + 5, tries: old.tries || 0, ...(old.launchedAt ? { launchedAt: old.launchedAt } : {}) }))
  closedLongAgo(t)
}
const step = (t, i) => send(t, 'pre', { tool_name: 'Bash', tool_use_id: `b${i}`, tool_input: { command: 'ls' } })

test("the window stopped on an error: Claude's next step brings it back, once per crash, at most 3 an hour", () => {
  const t = setup(); trapWrites(t)
  for (let i = 0; i < 5; i++) { step(t, i); step(t, i + 100); trapWrites(t) }   // two steps per crash: only one restart each
  assert.deepStrictEqual(launches(t), ['launch crash', 'launch crash', 'launch crash'])
})

test('closed on purpose after a crash restart: stays closed', () => {
  const t = setup(); trapWrites(t)
  step(t, 1)
  assert.deepStrictEqual(launches(t), ['launch crash'])
  closedLongAgo(t)   // you closed it (or ended it in Task Manager): no new crash note
  step(t, 2); send(t, 'prompt', { prompt: 'go' }); send(t, 'stop')
  assert.deepStrictEqual(launches(t), ['launch crash'])
})
test('an old crash note (over an hour) brings nothing back; closing on purpose leaves no note', () => {
  const t = setup(); closedLongAgo(t); crashedAgo(t, 2 * 3600000)
  send(t, 'prompt', { prompt: 'go' })
  assert.deepStrictEqual(launches(t), [])
})

test('session starts are noted locally (time and kind only), capped', () => {
  const t = setup(); running(t)
  send(t, 'session', { source: 'startup' }); send(t, 'session', { source: 'compact' })
  const lines = fs.readFileSync(path.join(t.dir, 'sessions.log'), 'utf8').trim().split('\n')
  assert.strictEqual(lines.length, 2)
  assert.match(lines[0], /^\d{4}-\d\d-\d\dT\S+ startup$/)
  assert.match(lines[1], / compact \(no open\)$/)
})
test('a session start that opens it after a crash also settles the crash: a later close stays closed', () => {
  const t = setup(); trapWrites(t)
  send(t, 'session', { source: 'startup' })
  assert.deepStrictEqual(launches(t), ['launch startup'])
  closedLongAgo(t)   // you closed it
  step(t, 1); send(t, 'stop')
  assert.deepStrictEqual(launches(t), ['launch startup'])
})