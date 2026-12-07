// Commands Claude starts in the background (run_in_background): hook.js keeps them, with the file their
// output streams into, so the window can follow them after the call itself has returned.
const { test } = require('node:test')
const assert = require('node:assert')
const fs = require('fs')
const os = require('os')
const path = require('path')
const { spawnSync } = require('child_process')

const HOOK = path.join(__dirname, '..', '..', 'hook.js')
const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'cp-bg-'))
const send = (dir, event, payload = {}) => spawnSync(process.execPath, [HOOK, event], {
  input: JSON.stringify({ session_id: 'S', ...payload }),
  env: { ...process.env, CLAUDE_PROGRESS_DIR: dir }, encoding: 'utf8',
})
const sess = dir => JSON.parse(fs.readFileSync(path.join(dir, 'state.json'), 'utf8')).sessions.S
const history = dir => { try { return JSON.parse(fs.readFileSync(path.join(dir, 'history.json'), 'utf8')) } catch { return {} } }
const OUT = path.join(os.tmpdir(), 'claude', 'x', 'y', 'tasks', 'b8tz88g5x.output')
const input = { command: 'npx remotion render src/index.ts Reel out/reel.mp4', description: 'Render the reel', run_in_background: true }
const launch = (d, response = { stdout: '', stderr: '', interrupted: false, backgroundTaskId: 'b8tz88g5x', backgroundOutputPath: OUT }) => {
  send(d, 'pre', { tool_name: 'Bash', tool_use_id: 'r1', tool_input: input })
  send(d, 'post', { tool_name: 'Bash', tool_use_id: 'r1', tool_input: input, tool_response: response })
}

test('a background command is kept with its output file, its description and a render category', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'render it' })
  launch(d)
  const b = sess(d).bg.b8tz88g5x
  assert.strictEqual(b.out, OUT)
  assert.strictEqual(b.label, 'Render the reel')
  assert.strictEqual(b.cat, 'render')
  assert.ok(b.startedAt > 0)
})

test("the launch call's few milliseconds are not learned as that step's time", () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'render it' })
  launch(d)
  const learned = Object.keys(history(d)).filter(k => k !== 'turn')
  assert.deepStrictEqual(learned, [])
  assert.strictEqual(Object.keys(sess(d).steps).length, 0, 'the call itself is closed')
})

test('only an output file in a tasks folder is followed (anything else is ignored)', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'go' })
  launch(d, { backgroundTaskId: 'evil', backgroundOutputPath: 'C:\\Windows\\System32\\config\\SAM' })
  launch(d, { backgroundTaskId: 'nopath' })
  assert.ok(!sess(d).bg || Object.keys(sess(d).bg).length === 0)
})

test('it is kept across the next prompt, and forgotten after 12 hours', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'render it' })
  launch(d)
  send(d, 'stop')
  send(d, 'prompt', { prompt: 'next thing' })
  assert.ok(sess(d).bg.b8tz88g5x, 'still followed after a new prompt')
  const f = path.join(d, 'state.json'); const st = JSON.parse(fs.readFileSync(f, 'utf8'))
  st.sessions.S.bg.b8tz88g5x.startedAt = Date.now() - 13 * 3600000
  fs.writeFileSync(f, JSON.stringify(st))
  send(d, 'pre', { tool_name: 'Read', tool_use_id: 'x', tool_input: { file_path: 'a.txt' } })
  assert.ok(!sess(d).bg || !sess(d).bg.b8tz88g5x)
})

test('an ordinary (foreground) command records no background entry', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'go' })
  send(d, 'pre', { tool_name: 'Bash', tool_use_id: 'f1', tool_input: { command: 'ls' } })
  send(d, 'post', { tool_name: 'Bash', tool_use_id: 'f1', tool_input: { command: 'ls' }, tool_response: { stdout: 'a', stderr: '', interrupted: false } })
  assert.ok(!sess(d).bg)
})

test('an output file outside the temp folder and ~/.claude, or on a network share, is not followed', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'go' })
  launch(d, { backgroundTaskId: 'unc', backgroundOutputPath: '\\\\host\\share\\tasks\\x.output' })
  launch(d, { backgroundTaskId: 'other', backgroundOutputPath: 'D:\\elsewhere\\tasks\\x.output' })
  assert.ok(!sess(d).bg || Object.keys(sess(d).bg).length === 0)
})

test('Claude stopping a background command (TaskStop) forgets it', () => {
  const d = tmp()
  send(d, 'prompt', { prompt: 'render it' })
  launch(d)
  send(d, 'pre', { tool_name: 'TaskStop', tool_use_id: 's1', tool_input: { task_id: 'b8tz88g5x' } })
  send(d, 'post', { tool_name: 'TaskStop', tool_use_id: 's1', tool_input: { task_id: 'b8tz88g5x' }, tool_response: { message: 'stopped' } })
  assert.ok(!sess(d).bg.b8tz88g5x)
})