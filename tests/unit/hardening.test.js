// Bugs found in a full debug pass: each test reproduces one, so it can't come back.
const { test } = require('node:test')
const assert = require('node:assert')
const fs = require('fs')
const os = require('os')
const path = require('path')
const { spawnSync } = require('child_process')

const HOOK = path.join(__dirname, '..', '..', 'hook.js')
const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'cp-hard-'))
const sendRaw = (dir, event, raw) => spawnSync(process.execPath, [HOOK, event], {
  input: raw, env: { ...process.env, CLAUDE_PROGRESS_DIR: dir }, encoding: 'utf8',
})
const send = (dir, event, payload = {}) => sendRaw(dir, event, JSON.stringify({ session_id: 'S', ...payload }))
const stateFile = dir => path.join(dir, 'state.json')
const state = dir => JSON.parse(fs.readFileSync(stateFile(dir), 'utf8'))
const history = dir => { try { return JSON.parse(fs.readFileSync(path.join(dir, 'history.json'), 'utf8')) } catch { return {} } }
const edit = (dir, fn) => { const st = state(dir); fn(st); fs.writeFileSync(stateFile(dir), JSON.stringify(st)) }

test('a session entry that is null or a string does not stop later updates', () => {
  const d = tmp()
  fs.writeFileSync(stateFile(d), JSON.stringify({ sessions: { old: null, odd: 'x' } }))
  send(d, 'prompt', { prompt: 'hello' })
  const st = state(d)
  assert.ok(st.sessions.S && st.sessions.S.turnStartedAt, 'the prompt was recorded')
  assert.ok(!('old' in st.sessions) && !('odd' in st.sessions))
})

test('stdin of "null" is ignored without losing the update', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'x' })
  sendRaw(d, 'stop', 'null')
  assert.ok(state(d).sessions.default, 'recorded under the default session')
})

test('a job waiting on a helper that is never heard from again ends when that helper is forgotten', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'go' })
  send(d, 'agent-start', { agent_id: 'A1', agent_type: 'Explore' })
  send(d, 'stop')
  assert.strictEqual(state(d).sessions.S.waiting, true)
  edit(d, st => { for (const v of Object.values(st.sessions.S.steps)) v.startedAt = Date.now() - 3 * 3600000 })
  send(d, 'notify', { notification_type: 'idle_prompt', message: 'x' })
  const s = state(d).sessions.S
  assert.strictEqual(s.waiting, false)
  assert.strictEqual(s.turnStartedAt, null)
  assert.ok(s.finishedAt > 0)
})

test('a helper still at work after 2 hours is not dropped (its own events keep it alive), and the job ends when it stops', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'go' })
  send(d, 'agent-start', { agent_id: 'A1', agent_type: 'Explore' })
  send(d, 'stop')
  edit(d, st => { for (const v of Object.values(st.sessions.S.steps)) v.startedAt = Date.now() - 3 * 3600000 })
  send(d, 'pre', { agent_id: 'A1', tool_name: 'Read', tool_use_id: 'r9', tool_input: { file_path: 'a' } })
  let s = state(d).sessions.S
  assert.strictEqual(s.waiting, true, 'still waiting on the helper')
  assert.ok(Object.values(s.steps).some(v => v.agent === 'A1'), 'helper kept')
  send(d, 'agent-stop', { agent_id: 'A1' })
  s = state(d).sessions.S
  assert.strictEqual(s.turnStartedAt, null)
  assert.strictEqual(s.waiting, false)
})

test("a live helper's long-running step is kept (only a silent helper's steps go)", () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'go' })
  send(d, 'agent-start', { agent_id: 'A1', agent_type: 'Explore' })
  send(d, 'pre', { agent_id: 'A1', tool_name: 'Bash', tool_use_id: 'long', tool_input: { command: 'npm run build' } })
  edit(d, st => { st.sessions.S.steps.long.startedAt = Date.now() - 3 * 3600000 })
  send(d, 'pre', { agent_id: 'A1', tool_name: 'Read', tool_use_id: 'r1', tool_input: { file_path: 'a' } })
  assert.ok(state(d).sessions.S.steps.long, "the helper's long step is still open")
})

test('history keys skip NAME=value settings and stay short', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'go' })
  for (const [id, command] of [['h1', 'TS=123 FOO=bar make all'], ['h2', 'x'.repeat(5000) + ' arg']]) {
    send(d, 'pre', { tool_name: 'Bash', tool_use_id: id, tool_input: { command } })
    edit(d, st => { st.sessions.S.steps[id].startedAt -= 1000 })
    send(d, 'post', { tool_name: 'Bash', tool_use_id: id, tool_input: { command } })
  }
  const keys = Object.keys(history(d))
  assert.ok(keys.includes('Bash:make'), keys.join(','))
  assert.ok(keys.every(k => k.length < 50), 'no huge keys')
})

test('history keeps at most 500 kinds of step, dropping the least recently used', () => {
  const d = tmp()
  const h = { turn: [1000] }
  for (let i = 0; i < 600; i++) h[`Bash:tool${i}`] = [1000]
  fs.writeFileSync(path.join(d, 'history.json'), JSON.stringify(h))
  send(d, 'prompt', { prompt: 'go' })
  send(d, 'pre', { tool_name: 'Read', tool_use_id: 'r', tool_input: { file_path: 'a' } })
  edit(d, st => { st.sessions.S.steps.r.startedAt -= 1000 })
  send(d, 'post', { tool_name: 'Read', tool_use_id: 'r', tool_input: { file_path: 'a' } })
  const keys = Object.keys(history(d))
  assert.strictEqual(keys.length, 500)
  assert.ok(keys.includes('Read') && keys.includes('Bash:tool599') && !keys.includes('Bash:tool0'))
})

test('a step still open when the reply ends (a denied tool) is not learned as a duration', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'go' })
  send(d, 'pre', { tool_name: 'Write', tool_use_id: 'w', tool_input: { file_path: 'a.txt' } })
  edit(d, st => { st.sessions.S.steps.w.startedAt -= 5000 })
  send(d, 'stop')
  assert.ok(!history(d).Write)
})

const OUT = path.join(os.tmpdir(), 'claude', 'x', 'tasks', 'bmoved.output')
test('a command moved to the background later keeps its real start time', () => {
  const d = tmp()
  const input = { command: 'npm run build', description: 'Build' }
  send(d, 'prompt', { prompt: 'go' })
  send(d, 'pre', { tool_name: 'Bash', tool_use_id: 'b', tool_input: input })
  const started = Date.now() - 120000
  edit(d, st => { st.sessions.S.steps.b.startedAt = started })
  send(d, 'post', { tool_name: 'Bash', tool_use_id: 'b', tool_input: input, tool_response: { backgroundTaskId: 'bmoved', backgroundOutputPath: OUT, backgroundedByUser: true } })
  assert.strictEqual(state(d).sessions.S.bg.bmoved.startedAt, started)
})

test('at most 50 background commands are followed (the oldest are dropped)', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'go' })
  edit(d, st => { st.sessions.S.bg = {}; for (let i = 0; i < 55; i++) st.sessions.S.bg[`b${i}`] = { label: 'x', startedAt: Date.now() - 100000 + i, out: OUT } })
  send(d, 'post', { tool_name: 'Bash', tool_use_id: 'n', tool_input: { command: 'sleep 9' }, tool_response: { backgroundTaskId: 'bnew', backgroundOutputPath: OUT } })
  const bg = state(d).sessions.S.bg
  assert.strictEqual(Object.keys(bg).length, 50)
  assert.ok(bg.bnew && !bg.b0)
})

test('the lock is released after each hook (no stale state.lock left behind)', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'go' })
  assert.ok(!fs.existsSync(path.join(d, 'state.lock')))
})
