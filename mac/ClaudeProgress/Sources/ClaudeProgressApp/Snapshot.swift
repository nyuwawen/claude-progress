import AppKit
import SwiftUI
import ProgressCore

// Command-line modes for CI. No window, no menu bar, no file writes besides the PNGs.
//   --snapshot <outdir> --state <state.json> [--now <epochMs>]   render full.png, mini.png, note-<kind>.png
//   --check <state.json>                                          decode only; exit 1 when it can't

func argValue(_ args: [String], _ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func printErr(_ s: String) {
    FileHandle.standardError.write((s + "\n").data(using: .utf8) ?? Data())
}

enum StateCheck {
    static func run(arguments: [String]) -> Int32 {
        guard let path = argValue(arguments, "--check") else {
            printErr("usage: --check <state.json>")
            return 2
        }
        guard let data = FileManager.default.contents(atPath: path) else {
            printErr("check: cannot read \(path)")
            return 2
        }
        do {
            let state = try StateDecoder.decode(data)
            let now = nowMs()
            var working = 0
            var steps = 0
            for (_, s) in state.sessions {
                if s.turnStartedAt != nil { working += 1 }
                steps += s.steps.count + s.log.count
            }
            print("check: ok, \(state.sessions.count) sessions, \(working) with a job running, \(steps) steps (now \(Int64(now)))")
            return 0
        } catch {
            printErr("check: FAILED to decode \(path): \(error)")
            return 1
        }
    }
}

@MainActor
enum SnapshotRunner {
    static func run(arguments: [String]) -> Int32 {
        guard let outDir = argValue(arguments, "--snapshot"), let statePath = argValue(arguments, "--state") else {
            printErr("usage: --snapshot <outdir> --state <state.json> --now <epochMs>")
            return 2
        }
        var now = nowMs()
        if let n = argValue(arguments, "--now") {
            guard let v = Double(n), v.isFinite else {
                printErr("snapshot: --now must be epoch milliseconds, got \(n)")
                return 2
            }
            now = v
        }
        guard let data = FileManager.default.contents(atPath: statePath) else {
            printErr("snapshot: cannot read \(statePath)")
            return 2
        }
        let state: ProgressState
        do {
            state = try StateDecoder.decode(data)
        } catch {
            printErr("snapshot: FAILED to decode \(statePath): \(error)")
            return 3
        }
        let out = URL(fileURLWithPath: outDir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true, attributes: nil)
        } catch {
            printErr("snapshot: cannot create \(outDir): \(error)")
            return 4
        }

        let engine = ProgressEngine()
        let reader = BgOutputReader()
        var opts = DisplayOptions()
        opts.lead = 0
        opts.barWidth = Double(Theme.barWidth)
        let display = engine.build(state: state, now: now, options: opts, bgInfo: { b in reader.info(for: b) })

        // Notes the finished jobs in this state would leave (time rules ignored here).
        var notes: [Note] = []
        for sid in state.sessions.keys.sorted() {
            guard let s = state.sessions[sid], !isWorking(s, now: now) else { continue }
            if let n = jobNotice(id: sid, session: s) {
                notes.append(n)
            }
            for x in display.shownBg[sid] ?? [] {
                if let n = bgNotice(sessionId: sid, session: s, shown: x) {
                    notes.append(n)
                }
            }
        }

        print("sessions: \(state.sessions.count)  cards: \(display.cards.count)")
        print("header: \(display.header.title)  |  \(display.header.count)")
        print("mini: \(display.mini.title)  |  \(display.mini.count)")
        for c in display.cards {
            print("card \(c.id): \(c.name)  |  \(c.clock)  |  \(c.nowLabel)  |  job \(c.jobPctText)  \(c.jobText)")
            if let st = c.step {
                print("  step: \(st.pctText)  \(st.text)")
            }
            if let n = c.notice {
                print("  notice: \(n.bold)\(n.text)")
            }
            for r in c.bgRows {
                print("  bg: \(r.name)  |  \(r.right)  |  \(r.line)")
            }
        }

        var ok = true
        let full = PanelView(display: display, notes: [], mini: false, details: true, showAllNotes: false,
                             undoAvailable: false, actions: PanelActions())
        ok = write(full, to: out.appendingPathComponent("full.png")) && ok
        let mini = PanelView(display: display, notes: [], mini: true, details: true, showAllNotes: false,
                             undoAvailable: false, actions: PanelActions())
        ok = write(mini, to: out.appendingPathComponent("mini.png")) && ok
        for kind in NoteKind.allCases {
            let ns = notes.filter { $0.kind == kind }
            if ns.isEmpty { continue }
            for n in ns {
                print("note \(kind.rawValue): \(n.line1)  |  \(n.line2)  |  mini: \(n.mini)")
            }
            ok = write(NotesSnapshotView(notes: ns), to: out.appendingPathComponent("note-\(kind.rawValue).png")) && ok
        }
        return ok ? 0 : 5
    }

    static func write<V: View>(_ view: V, to url: URL) -> Bool {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage else {
            printErr("snapshot: rendering \(url.lastPathComponent) produced no image")
            return false
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            printErr("snapshot: PNG encoding failed for \(url.lastPathComponent)")
            return false
        }
        do {
            try png.write(to: url)
        } catch {
            printErr("snapshot: cannot write \(url.path): \(error)")
            return false
        }
        print("wrote \(url.lastPathComponent) (\(cg.width)x\(cg.height))")
        return true
    }
}
