// Claude Progress - hook script.
// Claude Code runs this on: UserPromptSubmit (turn starts), PreToolUse (step starts),
// PostToolUse / PostToolUseFailure (step ends), SubagentStart / SubagentStop (a helper agent
// starts / finishes) and Stop (turn ends). It reads the event
// JSON from stdin and updates two files in %USERPROFILE%\.claude-progress:
//   state.json   - what is running now plus this turn's activity log (the window reads it)
//   history.json - how long past steps took (used for the time estimates)
// It never prints anything and always exits 0, so it can never block Claude.

const fs = require('fs')
const path = require('path')
const os = require('os')

const DIR = process.env.CLAUDE_PROGRESS_DIR || path.join(os.homedir(), '.claude-progress')
const STATE = path.join(DIR, 'state.json')
const HISTORY = path.join(DIR, 'history.json')
const KEEP = 12
const LOG_MAX = 60
const HISTORY_MAX = 500 // kinds of step remembered
const BG_MAX = 50 // background commands followed at once
const RENDER = /render|ffmpeg|blender|remotion|magick|export|build|puppeteer|playwright|convert/i

const readJson = (file, fallback) => {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')) } catch { return fallback }
}
const pause = ms => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms)
// Write to a temp file, then swap it in. The window may be reading the file at that instant
// (Windows then refuses the rename), so retry briefly, and never leave temp files behind.
const writeJson = (file, value) => {
  const tmp = `${file}.${process.pid}.tmp`
  fs.writeFileSync(tmp, JSON.stringify(value))
  for (let i = 0; ; i++) {
    try { fs.renameSync(tmp, file); return } catch (err) {
      if (i >= 20 || !['EPERM', 'EBUSY', 'EACCES'].includes(err.code)) { try { fs.unlinkSync(tmp) } catch {} throw err }
      pause(25)
    }
  }
}
const median = xs => {
  if (!Array.isArray(xs) || xs.length === 0) return null
  const s = [...xs].sort((a, b) => a - b)
  return s[Math.floor(s.length / 2)]
}
// Display text: no control or text-direction characters (they can make a title read
// differently from what it is), whitespace collapsed, cut by whole characters (never half an emoji).
const cut = (s, n) => {
  s = String(s || '').replace(/[‪-‮⁦-⁩‎‏]/g, '').replace(/[\s\p{Cc}]+/gu, ' ').trim()
  const chars = Array.from(s)
  return chars.length > n ? `${chars.slice(0, n - 1).join('')}…` : s
}
// Keys taken from input must never be special object names.
const safeKey = k => (k === '__proto__' || k in Object.prototype) ? `_${k}` : k
// What a helper agent is doing, for the window's Team view. Its type decides first
// ("UI Finish-Gate Reviewer" is checking, even though it is about UI), then its task.
// The order matters: the first match wins, so specific roles come before broad ones.
const ROLES = [
  ['security', /secur|pen.?test|vuln|threat|exploit|harden|encrypt|privacy|red.?team|\bsoc\b|\bcve/i],
  ['review', /review|check|verif|audit|gate|\bqa\b|critic|inspect|align|approv|guardian|complian/i],
  ['test', /\btest|fuzz|\be2e\b|regression/i],
  ['manage', /project.?manag|program.?manag|product.?manag|\bpm\b|producer|scrum|sprint|coordinat|roadmap|backlog|stand.?up|stakeholder|\bmanag(er|ement)\b|orchestrat/i],
  ['game', /\bgame|gameplay|unity|unreal|godot|level.?design|sprite|\bnpc|\brpg\b/i],
  ['academic', /academ|scholar|thesis|dissertation|literature|citation|peer.?review|journal|scientific|\bpaper/i],
  ['teach', /teach|tutor|educat|lesson|course|curricul|lectur|quiz|flashcard|student|mentor|coach|explain to/i],
  ['data', /\bdata|analyt|analyst|metric|statist|\bsql\b|dashboard|spreadsheet|\bbi\b|forecast|\bkpi/i],
  ['ops', /devops|\bops\b|deploy|release(?!.?notes?)|infra|kubernetes|\bk8s|docker|\bci\b|\bcd\b|pipeline|server|cloud|\bsre\b/i],
  ['marketing', /market|\bseo\b|campaign|\bads?\b|social|brand|growth|tiktok|instagram|copywrit|newsletter|promot|influenc|\bpr\b/i],
  ['design', /design|\bui\b|\bux\b|visual|layout|mock.?up|figma|image|creative|whims|illustrat|story/i],
  ['plan', /plan|architect|strateg/i],
  ['research', /explor|research|search|find|investig|look|guide|fetch|analy|read|scan/i],
  ['write', /writ|content|copy|\bdoc|draft|summar|\bnotes\b|blog|article/i],
  ['build', /build|implement|code|fix|develop|\bdev\b|engineer|refactor|migrat|install|make|creat/i],
]
const roleOf = (type, task) => {
  const hit = ROLES.find(([, re]) => re.test(type)) || ROLES.find(([, re]) => re.test(task))
  return hit ? hit[0] : 'other'
}
const base = p => String(p || '').replace(/^.*[\\/]/, '')
const host = u => { try { return new URL(u).host } catch { return cut(u, 40) } }

// What kind of step this is: a history key, a category (for colour), a label and a detail line.
const describe = (tool, input) => {
  const i = input || {}
  if (tool === 'Bash' || tool === 'PowerShell') {
    const cmd = String(i.command || '').trim()
    // The program's name: skip leading NAME=value settings ("TS=123 make"), keep it short (it's a history key).
    const first = cmd.split(/\s+/).find(w => !/^[A-Za-z_][\w]*=/.test(w))
    const word = cut((first || 'command').replace(/^.*[\\/]/, '').toLowerCase(), 30)
    const isRender = RENDER.test(cmd)
    return {
      key: `${tool}:${word}${isRender ? ':render' : ''}`,
      cat: isRender ? 'render' : 'run',
      label: isRender ? `Rendering (${word})` : `Running ${word}`,
      detail: cut(i.description || cmd, 70),
    }
  }
  // Steps from regular Claude chats (sent by chat-watch.ps1), e.g. "Searching the web".
  if (tool === 'ClaudeChat') {
    const d = String(i.description || 'Working')
    const cat = /search|web|fetch|brows/i.test(d) ? 'web'
      : /image|design|render|video|draw|artifact/i.test(d) ? 'render'
      : /writ|edit|creat|draft|updat/i.test(d) ? 'edit'
      : /read|file|look/i.test(d) ? 'read'
      : /command|code|run|analy|calculat/i.test(d) ? 'run' : 'other'
    return { key: `chat:${cut(d, 40).toLowerCase()}`, cat, label: cut(d, 46), detail: '' }
  }
  const table = {
    Read: ['read', 'Reading', base(i.file_path)],
    Grep: ['read', 'Searching code', i.pattern],
    Glob: ['read', 'Finding files', i.pattern],
    Write: ['edit', 'Writing', base(i.file_path)],
    Edit: ['edit', 'Editing', base(i.file_path)],
    NotebookEdit: ['edit', 'Editing notebook', base(i.notebook_path)],
    WebSearch: ['web', 'Searching the web', i.query],
    WebFetch: ['web', 'Reading web page', host(i.url)],
    Agent: ['agent', 'Helper agent', i.description],
    Task: ['agent', 'Helper agent', i.description],
    Skill: ['other', 'Loading skill', i.skill],
  }
  if (Object.hasOwn(table, tool)) { // own keys only: a tool named "constructor" is not in the table
    const [cat, label, detail] = table[tool]
    return { key: tool, cat, label, detail: cut(detail, 70) }
  }
  // mcp__<server>__<tool>: server names may contain single underscores (claude_in_chrome).
  const short = String(tool).replace(/^mcp__(.+?__)?/, '').replace(/_/g, ' ')
  const firstText = Object.values(i).find(v => typeof v === 'string') || ''
  const isRender = /image|video|render|export|generate|design/i.test(short)
  const isWeb = /browser|navigate|fetch|page|screenshot/i.test(short)
  return {
    key: tool,
    cat: isRender ? 'render' : isWeb ? 'web' : 'other',
    label: isRender ? `Rendering: ${short}` : cut(short, 40),
    detail: cut(firstText, 70),
  }
}

const main = (event, raw) => {
  let e = {}
  raw = raw.replace(/^﻿/, '') // PowerShell pipes can start with a byte-order mark
  try { e = JSON.parse(raw || '{}') } catch {}
  if (e === null || typeof e !== 'object' || Array.isArray(e)) e = {} // "null" or a bare value: no event data
  const failed = event === 'fail' || e.hook_event_name === 'PostToolUseFailure'
  if (event === 'fail') event = 'post'

  fs.mkdirSync(DIR, { recursive: true })
  const now = Date.now()
  // Valid JSON of the wrong shape (e.g. {} or null after an outside edit) is replaced, not trusted.
  const isObj = v => v !== null && typeof v === 'object' && !Array.isArray(v)
  let state = readJson(STATE, null)
  if (!isObj(state) || !isObj(state.sessions)) state = { sessions: {} }
  // A session that isn't an object (null, a string) would otherwise stop every later write.
  for (const k of Object.keys(state.sessions)) if (!isObj(state.sessions[k])) delete state.sessions[k]
  // Older versions kept chat keys in their original case; fold them to lower case
  // (if two clash, keep the most recently updated one).
  for (const k of Object.keys(state.sessions)) {
    const low = k.toLowerCase()
    if (!k.startsWith('chat:') || k === low) continue
    const v = state.sessions[k]; delete state.sessions[k]
    const cur = state.sessions[low]
    if (!cur || (Number(v && v.updatedAt) || 0) > (Number(cur && cur.updatedAt) || 0)) state.sessions[low] = v
  }
  let history = readJson(HISTORY, null)
  if (!isObj(history)) history = {}
  // Chat names are matched without regard to case ("Fix Bug" and "fix bug" are one chat): the
  // window's JSON reader can't hold two keys that differ only in case.
  let sid = String(e.session_id || 'default')
  if (sid.startsWith('chat:')) sid = sid.toLowerCase()
  sid = safeKey(sid)
  const TURN = safeKey(String(e.turn_key || 'turn')) // chats learn their reply times apart from Claude Code jobs
  const s = state.sessions[sid] || { turnStartedAt: null, turnEstimateMs: null, steps: {}, log: [] }
  if (!isObj(s.steps)) s.steps = {}
  if (!Array.isArray(s.log)) s.log = []
  s.cwd = e.cwd || s.cwd
  s.updatedAt = now

  const remember = (key, ms) => {
    if (ms < 300) return
    key = safeKey(key)
    const had = Array.isArray(history[key]) ? history[key] : []
    delete history[key] // re-added at the end: the oldest-used keys come first
    history[key] = [...had, ms].slice(-KEEP)
    const keys = Object.keys(history)
    for (const k of keys.slice(0, Math.max(0, keys.length - HISTORY_MAX))) delete history[k]
  }
  // Helper agents (subagents). A helper's own row carries `agent` (its id) and stays open until
  // SubagentStop, even when it runs in the background and its Agent tool call returned at once.
  // Steps the helper itself runs carry `by` (its id). A helper silent for 2 hours is forgotten.
  const isHelper = v => isObj(v) && typeof v.agent === 'string'
  // Silent means nothing heard from it: each of a helper's events counts (seenAt), not just its start.
  const evAgent = e.agent_id ? String(e.agent_id) : null
  if (evAgent) for (const v of Object.values(s.steps)) if (isHelper(v) && v.agent === evAgent) v.seenAt = now
  const silent = v => now - Math.max(Number(v.startedAt) || 0, Number(v.seenAt) || 0) > 7200000
  for (const [id, v] of Object.entries(s.steps)) if (!isObj(v) || (isHelper(v) && silent(v))) delete s.steps[id]
  // A helper's own step goes only with its helper (a long step of a helper still at work stays).
  const aliveHelpers = new Set(Object.values(s.steps).filter(isHelper).map(v => v.agent))
  for (const [id, v] of Object.entries(s.steps)) if (v.by && !aliveHelpers.has(v.by) && silent(v)) delete s.steps[id]
  const helpersLeft = () => Object.values(s.steps).some(isHelper)
  // Background commands are followed for 12 hours at most (the window drops finished ones itself).
  if (isObj(s.bg)) { for (const [k, v] of Object.entries(s.bg)) if (!isObj(v) || now - (Number(v.startedAt) || 0) > 43200000) delete s.bg[k] } else delete s.bg
  // "Needs you": Claude stopped to ask for your permission (or a question) mid-job. The time it waits
  // is kept out of every step and job timing, so waiting for you never makes estimates longer.
  // Any later event for this chat means you answered: the wait ends there.
  const resume = () => {
    const since = isObj(s.needsYou) ? Number(s.needsYou.since) || now : now
    const waited = Math.max(0, now - since)
    s.pausedMs = (Number(s.pausedMs) || 0) + waited
    // Only Claude's own steps were held up; a background helper that kept working keeps its time.
    for (const v of Object.values(s.steps)) if (isObj(v) && !v.agent && !v.by) v.pausedMs = (Number(v.pausedMs) || 0) + waited
    s.needsYou = null
  }
  const agentId = e.agent_id ? String(e.agent_id) : null
  const agentType = cut(e.agent_type || 'helper', 30)
  // A background helper's steps don't answer a prompt that Claude itself is waiting on (Claude has
  // a step of its own open). With nothing of Claude's own open, the prompt was the helper's.
  const mainBusy = Object.values(s.steps).some(v => isObj(v) && !v.agent && !v.by)
  const helperEvent = Boolean(agentId) && (event === 'pre' || event === 'post' || event === 'agent-start')
  if (event !== 'notify' && s.needsYou && !(helperEvent && mainBusy)) resume()

  const startTurn = () => {
    s.turnStartedAt = now
    s.turnEstimateMs = median(history[TURN])
    // Helpers still working from the last turn keep going (with their steps), and while the team
    // is still at work its finished helpers stay listed too (a helper's report starts a new turn).
    s.steps = Object.fromEntries(Object.entries(s.steps).filter(([, v]) => v.agent || v.by))
    // The same holds just after the last helper finished (Claude is now reading its report).
    const teamRecent = now - (Number(s.teamDoneAt) || 0) < 120000
    s.log = helpersLeft() || teamRecent ? s.log.filter(l => isObj(l) && l.agent) : []
    s.teamDoneAt = null
    s.finishedAt = null
    s.waiting = false
    s.needsYou = null
    s.endedOn = null
    s.pausedMs = 0
    s.promptChars = 0 // set again when the turn starts from a prompt
  }
  const finishStep = (id, step, learn = true) => {
    // Count a helper's steps on the helper itself: its own steps may fall out of the log
    // (a new turn starts while it keeps working).
    if (step.by) { const h = Object.values(s.steps).find(v => isHelper(v) && v.agent === step.by); if (h) h.done = (Number(h.done) || 0) + 1 }
    if (learn) remember(step.key, now - step.startedAt - (Number(step.pausedMs) || 0))
    s.log.push({ ...step, endedAt: now, ok: !failed })
    s.log = s.log.slice(-LOG_MAX)
    delete s.steps[id]
  }
  const endTurn = () => {
    if (s.turnStartedAt) {
      s.lastTurnMs = Math.max(0, now - s.turnStartedAt - (Number(s.pausedMs) || 0))
      s.lastTurnStartedAt = s.turnStartedAt
      remember(TURN, s.lastTurnMs)
      logJob()
    }
    const wasRunning = Boolean(s.turnStartedAt)
    // Steps still open never ended (a denied tool, an interrupted call): their time isn't learned.
    for (const [id, step] of Object.entries(s.steps)) finishStep(id, step, false)
    s.turnStartedAt = null
    if (wasRunning) s.finishedAt = now // a stray Stop with no job running doesn't make an old job look just finished
    s.waiting = false
    s.needsYou = null
  }

  // One line per finished job in jobs.jsonl, on this computer only, so time estimates can be
  // tested against real jobs (and testers can choose to share it). Only the project folder's
  // name and the prompt's length are kept, never the prompt itself.
  function logJob() {
    try {
      const file = path.join(DIR, 'jobs.jsonl')
      try {
        if (fs.statSync(file).size > 2 * 1024 * 1024) {
          // Keep one older file; if it can't be replaced (locked, or a folder), start afresh rather than grow forever.
          try { fs.renameSync(file, path.join(DIR, 'jobs.old.jsonl')) } catch { fs.truncateSync(file, 0) }
        }
      } catch {}
      const job = {
        // ms is working time; waitedMs is time spent waiting for your OK (kept apart, see "Needs you").
        startedAt: s.turnStartedAt, endedAt: now, ms: Math.max(0, now - s.turnStartedAt - (Number(s.pausedMs) || 0)), waitedMs: Number(s.pausedMs) || 0,
        kind: sid.startsWith('chat:') ? 'chat' : 'code', project: base(s.cwd), promptChars: Number(s.promptChars) || 0,
        steps: s.log.filter(l => !l.agent).length, helpers: s.log.filter(l => l.agent).length,
      }
      fs.appendFileSync(file, JSON.stringify(job) + '\n')
    } catch {}
  }

  if (event === 'prompt') {
    startTurn()
    s.promptChars = Array.from(String(e.prompt || '')).length
    if (e.prompt) s.title = cut(e.prompt, 60)
  } else if (event === 'pre') {
    if (!s.turnStartedAt) startTurn()
    const d = describe(e.tool_name, e.tool_input)
    const id = safeKey(String(e.tool_use_id || `${d.key}-${now}`))
    const step = { ...d, startedAt: now, estimateMs: median(history[safeKey(d.key)]) }
    if (agentId) { step.by = agentId; step.label = cut(`${agentType} › ${d.label}`, 60) }
    if (d.cat === 'agent' && isObj(e.tool_input)) step.wants = String(e.tool_input.subagent_type || '')
    s.steps[id] = step
  } else if (event === 'post') {
    const id = e.tool_use_id ? safeKey(String(e.tool_use_id)) : null
    // A command started in the background (a render, a build, a server): its call returns at once, but
    // the work goes on. Keep it, with the file its output streams into; the window follows that file
    // (progress it prints, and the "[exited with code N]" line at the end).
    const r = isObj(e.tool_response) ? e.tool_response : {}
    const bgId = r.backgroundTaskId ? safeKey(String(r.backgroundTaskId)) : null
    // Only Claude Code's own task files: under the temp folder or ~/.claude, never a network path.
    const okPlace = p => { const n = path.resolve(p).toLowerCase(); return !/^[\\/]{2}/.test(p) && [os.tmpdir(), path.join(os.homedir(), '.claude'), ...(process.platform === 'win32' ? [] : ['/tmp', '/private/tmp'])].some(b => n.startsWith(path.resolve(b).toLowerCase() + path.sep)) }
    const bgOut = typeof r.backgroundOutputPath === 'string' && /[\\/]tasks[\\/][\w.-]+\.output$/i.test(r.backgroundOutputPath) && okPlace(r.backgroundOutputPath) ? path.resolve(r.backgroundOutputPath) : null   // full path: the window opens it from its own folder
    // Claude stopped a background command (TaskStop / KillShell): it's no longer running.
    if (/^(TaskStop|KillShell|KillBash)$/.test(String(e.tool_name)) && isObj(s.bg) && isObj(e.tool_input)) {
      const stopId = safeKey(String(e.tool_input.task_id || e.tool_input.shell_id || e.tool_input.id || ''))
      if (stopId) delete s.bg[stopId]
    }
    if (bgId && bgOut) {
      if (!isObj(s.bg)) s.bg = {}
      const d = describe(e.tool_name, e.tool_input)
      const what = isObj(e.tool_input) && typeof e.tool_input.description === 'string' ? e.tool_input.description : ''
      s.bg[bgId] = { label: cut(what || d.label, 60), detail: cut(d.detail, 70), cat: RENDER.test(JSON.stringify(e.tool_input || {})) ? 'render' : d.cat, startedAt: (id && isObj(s.steps[id]) && Number(s.steps[id].startedAt)) || now /* moved to the background later: its real start */, out: bgOut, ...(agentId ? { by: agentId } : {}) }
      const all = Object.entries(s.bg).sort((a, b) => (Number(a[1].startedAt) || 0) - (Number(b[1].startedAt) || 0))
      for (const [k] of all.slice(0, Math.max(0, all.length - BG_MAX))) delete s.bg[k]
    }
    if (id && Object.hasOwn(s.steps, id)) {
      // A helper's Agent call returns at once when it runs in the background: keep its row open.
      // (A background command's call took no real time: not learned as that step's time.)
      if (!isHelper(s.steps[id])) finishStep(id, s.steps[id], !bgId)
    } else {
      // No id match: close the oldest running step of the same kind. Never a helper's row, and not
      // for an Agent call: a finished helper's call would otherwise close another helper's.
      const { key, cat } = describe(e.tool_name, e.tool_input)
      if (cat === 'agent') return save()
      const found = Object.entries(s.steps).find(([, v]) => v.key === key && !isHelper(v) && (v.by || null) === agentId)
      if (found) finishStep(found[0], found[1])
    }
  } else if (event === 'agent-start' && agentId && e.agent_type) { // no type: Claude's own internal agents
    if (!s.turnStartedAt) startTurn()
    const label = `Helper agent (${agentType})`
    // Claim the Agent call that launched it (same type first, then any unclaimed one).
    const calls = Object.entries(s.steps).filter(([, v]) => v.cat === 'agent' && !v.agent && !v.by)
    const mine = calls.find(([, v]) => v.wants && v.wants.toLowerCase() === agentType.toLowerCase()) || calls.find(([, v]) => !v.wants) || calls[0]
    const task = mine ? String(mine[1].detail || '') : ''
    const who = { who: agentType, role: roleOf(agentType, task) }
    if (mine) Object.assign(mine[1], { agent: agentId, label, ...who })
    else s.steps[safeKey(`agent-${agentId}`)] = { key: `agent:${agentType}`, cat: 'agent', label, detail: '', startedAt: now, estimateMs: null, agent: agentId, ...who }
  } else if (event === 'agent-stop' && agentId) {
    for (const [id, v] of Object.entries(s.steps)) if (v.agent === agentId || v.by === agentId) finishStep(id, v)
    if (!helpersLeft()) s.teamDoneAt = now
    if (s.waiting && !helpersLeft()) endTurn()
  } else if (event === 'notify') {
    // Only a prompt that blocks a running job counts: a permission request or a question to you.
    // ("Waiting for your input" after a reply is not a blocked job: the job is already done.)
    const type = String(e.notification_type || '')
    const msg = String(e.message || '')
    const asks = type ? /permission|elicitation/i.test(type) : /permission|approv/i.test(msg)
    if (s.turnStartedAt && asks && !s.needsYou) s.needsYou = { since: now, message: cut(msg, 80) }
  } else if (event === 'stop' || event === 'stop-error') {
    // StopFailure: the turn ended on an API error (rate limit, server error...) instead of a reply.
    s.endedOn = event === 'stop-error' && s.turnStartedAt ? { error: cut(String(e.error || 'unknown'), 40), at: now } : null
    // The reply is done, but background helpers may still be working: the job ends when they do.
    if (helpersLeft()) {
      for (const [id, step] of Object.entries(s.steps)) if (!step.agent && !step.by) finishStep(id, step, false)
      s.waiting = true
    } else endTurn()
  }
  save()
  function save() {
    // The reply had ended while helpers worked, and the last of them was forgotten (silent 2 hours)
    // without a SubagentStop: the job is over.
    if (s.waiting && !helpersLeft()) endTurn()
    state.sessions[sid] = s
    // Forget sessions untouched for a day.
    for (const [k, v] of Object.entries(state.sessions)) if (!isObj(v) || now - (Number(v.updatedAt) || 0) > 86400000) delete state.sessions[k]
    state.updatedAt = now
    writeJson(STATE, state)
    writeJson(HISTORY, history)
  }
}

// Several chats can fire hooks at the same moment: take a short lock so their
// read-modify-write of state.json never overwrites each other.
const LOCK = path.join(DIR, 'state.lock')
const sleep = ms => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms)
const withLock = (fn, waitMs = 3000) => {
  try { fs.mkdirSync(DIR, { recursive: true }) } catch {}
  const deadline = Date.now() + waitMs
  let fd = null
  // Our own mark in the lock: on release, a lock someone else took over (ours was old) is left alone.
  const token = `${process.pid}-${Math.random().toString(36).slice(2)}`
  while (fd === null) {
    try { fd = fs.openSync(LOCK, 'wx'); fs.writeSync(fd, token) } catch {
      try {
        const st = fs.statSync(LOCK)
        if (st.isDirectory()) fs.rmSync(LOCK, { recursive: true, force: true }) // not ours: a lock is always a file
        else if (Date.now() - st.mtimeMs > 3000) fs.unlinkSync(LOCK)
      } catch {}
      if (Date.now() > deadline) break // give up waiting; better a lost update than a stuck Claude
      sleep(15)
    }
  }
  try { fn() } finally {
    if (fd !== null) { try { fs.closeSync(fd); if (fs.readFileSync(LOCK, 'utf8') === token) fs.unlinkSync(LOCK) } catch {} }
  }
}

// Opens the window when a Claude Code session starts (new, resumed or forked) and the window isn't
// running. Only then: if you close it (or end it in Task Manager) it stays closed for the rest of
// the session, instead of coming back at Claude's next step. A session restarting itself after
// /clear or a compaction doesn't count. One exception: if the window stopped on an error, it leaves
// a "crashed" note and comes back at Claude's next step (once per crash, at most 3 times an hour).
// The window touches "alive" every few seconds; if that's stale, start it through Task Scheduler
// (so it belongs to Windows, not to Claude, and keeps running when Claude closes).
const ensureWindow = (event, raw, readFailed) => {
  const launchLog = process.env.CLAUDE_PROGRESS_LAUNCH_LOG // tests: write the launch here instead of starting anything
  if (process.env.CLAUDE_PROGRESS_DIR ? false : launchLog) return // (a test without its own folder: touch nothing real)
  if (process.env.CLAUDE_PROGRESS_DIR && !launchLog) return // demo
  let source = '', sessionStart = false
  if (event === 'session' && !readFailed) { // (no event data: don't guess, stay closed)
    try { source = String(JSON.parse(String(raw || '').replace(/^\uFEFF/, '') || '{}').source || '') } catch {}
    sessionStart = !source || /^(startup|resume|fork)$/i.test(source) // fork: claude --fork-session
    // A short local record of session starts (time and kind only), to see what each Claude app sends.
    try {
      const f = path.join(DIR, 'sessions.log'); fs.mkdirSync(DIR, { recursive: true })
      let lines = []; try { lines = fs.readFileSync(f, 'utf8').split('\n').filter(Boolean) } catch {}
      lines.push(`${new Date().toISOString()} ${cut(source || 'none', 20)}${sessionStart ? '' : ' (no open)'}`)
      fs.writeFileSync(f, lines.slice(-200).join('\n') + '\n')
    } catch {}
  }
  const crashedFile = path.join(DIR, 'crashed')
  let crashed = null
  try { crashed = JSON.parse(fs.readFileSync(crashedFile, 'utf8')) } catch {}
  // Each crash brings it back once (a close after that restart isn't a crash), at most 3 an hour.
  const recover = Boolean(crashed) && Date.now() - (Number(crashed.at) || 0) < 3600000 && (Number(crashed.tries) || 0) < 3 &&
    (Number(crashed.at) || 0) > (Number(crashed.launchedAt) || 0)
  if (!sessionStart && !recover) return
  const alive = path.join(DIR, 'alive')
  let age = Infinity
  try { age = Date.now() - fs.statSync(alive).mtimeMs } catch {}
  if (age < 20000) return
  try { fs.mkdirSync(DIR, { recursive: true }); fs.writeFileSync(alive, '') } catch {} // no double launch while it starts
  // A pending crash is handled by this launch, whichever way it opens (so a later close stays closed).
  if (recover) { try { fs.writeFileSync(crashedFile, JSON.stringify({ ...crashed, tries: (Number(crashed.tries) || 0) + (sessionStart ? 0 : 1), launchedAt: Date.now() })) } catch {} }
  const why = sessionStart ? (source || 'unknown') : 'crash'
  if (launchLog) { try { fs.appendFileSync(launchLog, `launch ${why}\n`) } catch {}; return }
  try {
    const { spawn } = require('child_process')
    if (process.platform === 'darwin') {
      // Mac: the app lives in ~/Applications or /Applications; -g opens it without taking the focus.
      spawn('/usr/bin/open', ['-g', '-a', 'Claude Progress'], { detached: true, stdio: 'ignore' }).unref()
    } else {
      spawn('schtasks.exe', ['/run', '/tn', 'Claude Progress'], { detached: true, stdio: 'ignore', windowsHide: true }).unref()
    }
  } catch {}
}
const event = process.argv[2]
let raw = '', readFailed = false
try { raw = fs.readFileSync(0, 'utf8') } catch { readFailed = true }
try { withLock(() => ensureWindow(event, raw, readFailed), 500) } catch {}   // (locked: two hooks at once count a crash once)
if (event !== 'session') { try { withLock(() => main(event, raw)) } catch {} }
setTimeout(() => process.exit(0), 50) // let the launcher start before exiting
