import AppKit
import SwiftUI
import ServiceManagement
import ProgressCore

let showNotificationName = Notification.Name("com.nyuwawen.claudeprogress.show")

func nowMs() -> Double {
    return Date().timeIntervalSince1970 * 1000
}

/// The running app: menu-bar item, floating panel, 500 ms refresh, alive heartbeat, notes,
/// notifications and the demo.
@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let model = PanelModel()
    let engine = ProgressEngine()
    let bgReader = BgOutputReader()
    let notifier = Notifier()
    let appStart: Double = nowMs()
    lazy var notesEngine = NotesEngine(appStart: appStart)
    let reader = StateFileReader(url: Paths.baseDir().appendingPathComponent("state.json"))

    var panel: FloatingPanel?
    var hosting: FirstClickHostingView<LivePanelView>?
    var statusItem: NSStatusItem?
    var refreshTimer: Timer?
    var aliveTimer: Timer?
    var signalSources: [DispatchSourceSignal] = []

    var userHidden = false
    var shownAt: Double = 0
    var notifiedNeeds: Set<String> = []
    var lastPhase: [String: Bool] = [:]   // id -> was working

    // Demo
    var demoProcess: Process?
    var demoStartedAt: Double = 0
    var demoExitedAt: Double?
    var demoSavedMini = false
    var demoMiniStage = 0

    var demoActive: Bool { return demoProcess != nil }

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        if isDuplicateInstance() {
            DistributedNotificationCenter.default().postNotificationName(showNotificationName, object: nil, userInfo: nil, deliverImmediately: true)
            exit(0)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(showRequested(_:)), name: showNotificationName, object: nil)
        installSignalHandlers()

        reader.onError = { message in
            Paths.logError(message)
        }
        model.mini = Prefs.mini
        model.details = Prefs.details
        shownAt = appStart

        setUpStatusItem()
        setUpPanel()

        Paths.touchAlive()
        let alive = Timer(timeInterval: 5, target: self, selector: #selector(aliveTick), userInfo: nil, repeats: true)
        RunLoop.main.add(alive, forMode: .common)
        aliveTimer = alive

        let refresh = Timer(timeInterval: 0.5, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(refresh, forMode: .common)
        refreshTimer = refresh
        tick()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Paths.removeAlive()
        if let p = demoProcess, p.isRunning {
            p.terminate()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    func isDuplicateInstance() -> Bool {
        guard let bid = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bid).filter { $0.processIdentifier != me }
        return !others.isEmpty
    }

    func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            _ = signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                Paths.removeAlive()
                exit(0)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    @objc func showRequested(_ note: Notification) {
        showPanel()
    }

    @objc func aliveTick() {
        Paths.touchAlive()
    }

    // MARK: Panel

    func setUpPanel() {
        var actions = PanelActions()
        actions.toggleMini = { [weak self] in self?.toggleMini() }
        actions.openSettings = { [weak self] in self?.openSettingsMenu() }
        actions.dismissNote = { [weak self] id in self?.dismissNote(id) }
        actions.dismissNewestNote = { [weak self] in self?.dismissNewestNote() }
        actions.toggleShowAllNotes = { [weak self] in self?.toggleShowAllNotes() }
        actions.clearNotes = { [weak self] in self?.clearNotes() }
        actions.undoClear = { [weak self] in self?.undoClear() }

        let view = FirstClickHostingView(rootView: LivePanelView(model: model, actions: actions))
        let p = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 468, height: 120),
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        p.controller = self
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = NSColor.clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovable = false
        p.becomesKeyOnlyIfNeeded = true
        p.contentView = view
        panel = p
        hosting = view
    }

    /// Size the panel to its content, keeping the right and bottom edges ("home").
    @objc func fitWindow() {
        guard let p = panel, let h = hosting else { return }
        h.layoutSubtreeIfNeeded()
        let size = h.fittingSize
        guard size.width > 10, size.height > 10 else { return }
        guard let screen = homeScreen() else { return }
        let vf = screen.visibleFrame
        let m = Theme.margin
        let height = min(size.height, vf.height + 2 * m)
        let width = size.width
        let home = homePoint(on: screen)
        var x = home.x - width
        var y = home.y
        x = max(vf.minX - m, min(x, vf.maxX + m - width))
        y = max(vf.minY - m, min(y, vf.maxY + m - height))
        let frame = NSRect(x: x, y: y, width: width, height: height)
        if p.frame != frame {
            p.setFrame(frame, display: true)
        }
    }

    func homeScreen() -> NSScreen? {
        if let saved = Prefs.home() {
            for s in NSScreen.screens where s.frame.insetBy(dx: -20, dy: -20).contains(saved) {
                return s
            }
        }
        if let s = NSScreen.main { return s }
        return NSScreen.screens.first
    }

    /// The window's home: its bottom-right corner (window coordinates include the 14 pt margin).
    func homePoint(on screen: NSScreen) -> NSPoint {
        if let saved = Prefs.home() {
            var onScreen = false
            for s in NSScreen.screens where s.frame.insetBy(dx: -20, dy: -20).contains(saved) {
                onScreen = true
            }
            if onScreen { return saved }
        }
        let vf = screen.visibleFrame
        let m = Theme.margin
        return NSPoint(x: vf.maxX - 4 + m, y: vf.minY + 4 - m)
    }

    func panelMoved() {
        guard let p = panel else { return }
        if !demoActive {
            Prefs.saveHome(NSPoint(x: p.frame.maxX, y: p.frame.minY))
        }
    }

    func moveToCorner() {
        Prefs.saveHome(nil)
        fitWindow()
    }

    func showPanel() {
        userHidden = false
        shownAt = nowMs()
        updateVisibility(now: shownAt)
    }

    func hidePanel() {
        userHidden = true
        panel?.orderOut(nil)
    }

    func updateVisibility(now: Double) {
        guard let p = panel else { return }
        let idle = model.display.cards.isEmpty && model.notes.isEmpty && !model.undoAvailable
        let hideIdle = Prefs.hideIdle && !demoActive
        let idleHidden = hideIdle && idle && now - appStart > 6000 && now - shownAt > 6000
        let show = !userHidden && !idleHidden
        if show {
            fitWindow()
            if !p.isVisible {
                p.orderFrontRegardless()
            }
            perform(#selector(fitWindow), with: nil, afterDelay: 0)
        } else if p.isVisible {
            p.orderOut(nil)
        }
    }

    // MARK: Refresh

    @objc func tick() {
        let now = nowMs()
        checkDemo(now: now)
        reader.refresh()
        var opts = DisplayOptions()
        opts.doneMs = demoActive ? demoDoneMs : defaultDoneMs
        opts.lead = 600
        opts.barWidth = Double(Theme.barWidth)
        opts.hideIdle = Prefs.hideIdle
        opts.demo = demoActive
        let bg = bgReader
        let display = engine.build(state: reader.state, now: now, options: opts, bgInfo: { b in bg.info(for: b) })

        if !demoActive {
            handleNotes(display: display, now: now)
            handleNeedsYou(display: display, now: now)
        }
        var phases: [String: Bool] = [:]
        for c in display.cards {
            phases[c.id] = c.isWorking
        }
        lastPhase = phases

        if model.display != display {
            model.display = display
        }
        let notes = demoActive ? [] : notesEngine.notes
        if model.notes != notes {
            model.notes = notes
        }
        let undo = !demoActive && notesEngine.undoAvailable(now: now)
        if model.undoAvailable != undo {
            model.undoAvailable = undo
        }
        updateVisibility(now: now)
    }

    func handleNotes(display: Display, now: Double) {
        let cardIds = Set(display.cards.map { $0.id })
        let added = notesEngine.update(state: reader.state, now: now, cardIds: cardIds, shownBg: display.shownBg)
        if !added.isEmpty {
            if Prefs.sound { Sounds.chime() }
            if Prefs.notify {
                for n in added {
                    notifier.send(title: n.line1, body: n.line2)
                }
            }
            return
        }
        // No note: a card that was busy over 30 s and just finished chimes.
        if Prefs.sound {
            for c in display.cards where c.isFinished && c.spent > 30_000 {
                if lastPhase[c.id] == true {
                    Sounds.chime()
                    break
                }
            }
        }
    }

    func handleNeedsYou(display: Display, now: Double) {
        for (sid, s) in reader.state.sessions {
            guard let since = waitSince(s, now: now), isWorking(s, now: now) else { continue }
            let key = "\(sid)|\(Int64(since))"
            if notifiedNeeds.contains(key) { continue }
            notifiedNeeds.insert(key)
            if Prefs.notify {
                let name = chatName(cwd: s.cwd, title: s.title)
                let msg = s.needsYou?.message ?? "Claude is waiting for you"
                notifier.send(title: "Claude needs you", body: chatFolder(name) + nameSeparator + msg)
            }
            if Prefs.sound { Sounds.chime() }
        }
        if notifiedNeeds.count > 500 { notifiedNeeds.removeAll() }
    }

    // MARK: Actions from the panel

    func toggleMini() {
        model.mini.toggle()
        if !demoActive {
            Prefs.set("mini", model.mini)
        }
        fitWindow()
        perform(#selector(fitWindow), with: nil, afterDelay: 0)
    }

    func dismissNote(_ id: String) {
        notesEngine.dismiss(id: id)
        model.notes = notesEngine.notes
        perform(#selector(fitWindow), with: nil, afterDelay: 0)
    }

    func dismissNewestNote() {
        notesEngine.dismissNewest()
        model.notes = notesEngine.notes
        perform(#selector(fitWindow), with: nil, afterDelay: 0)
    }

    func toggleShowAllNotes() {
        model.showAllNotes.toggle()
        perform(#selector(fitWindow), with: nil, afterDelay: 0)
    }

    func clearNotes() {
        notesEngine.clearAll(now: nowMs())
        model.notes = notesEngine.notes
        model.undoAvailable = true
        perform(#selector(fitWindow), with: nil, afterDelay: 0)
    }

    func undoClear() {
        notesEngine.undoClear(now: nowMs())
        model.notes = notesEngine.notes
        model.undoAvailable = false
        perform(#selector(fitWindow), with: nil, afterDelay: 0)
    }

    func openSettingsMenu() {
        let menu = NSMenu()
        populate(menu)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // MARK: Menu-bar item

    func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let img = NSImage(systemSymbolName: "timer", accessibilityDescription: "Claude Progress") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "CP"
            }
            button.toolTip = "Claude Progress"
        }
        let menu = NSMenu()
        menu.delegate = self
        populate(menu)
        item.menu = menu
        statusItem = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        populate(menu)
    }

    func addItem(_ menu: NSMenu, _ title: String, _ action: Selector, checked: Bool? = nil, key: String = "") {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let c = checked {
            item.state = c ? .on : .off
        }
        menu.addItem(item)
    }

    func populate(_ menu: NSMenu) {
        let visible = panel?.isVisible ?? false
        addItem(menu, visible ? "Hide window" : "Show window", #selector(menuToggleShow))
        addItem(menu, demoActive ? "Stop demo" : "Play demo", #selector(menuDemo))
        menu.addItem(NSMenuItem.separator())

        let settings = NSMenu()
        addItem(settings, "Show activity details", #selector(menuDetails), checked: model.details)
        addItem(settings, "Minimized bar", #selector(menuMini), checked: model.mini)
        addItem(settings, "Hide when Claude is idle", #selector(menuHideIdle), checked: Prefs.hideIdle)
        addItem(settings, "Play sounds", #selector(menuSound), checked: Prefs.sound)
        addItem(settings, "Notifications", #selector(menuNotify), checked: Prefs.notify)
        settings.addItem(NSMenuItem.separator())
        addItem(settings, "Move to bottom-right corner", #selector(menuCorner))
        let settingsItem = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        settingsItem.submenu = settings
        menu.addItem(settingsItem)

        addItem(menu, "Start at login", #selector(menuLogin), checked: SMAppService.mainApp.status == .enabled)
        menu.addItem(NSMenuItem.separator())
        addItem(menu, "Quit Claude Progress", #selector(menuQuit), key: "q")
    }

    @objc func menuToggleShow() {
        if panel?.isVisible ?? false {
            hidePanel()
        } else {
            showPanel()
        }
    }

    @objc func menuDemo() {
        if demoActive {
            stopDemo()
        } else {
            startDemo()
        }
    }

    @objc func menuDetails() {
        model.details.toggle()
        if !demoActive { Prefs.set("details", model.details) }
        perform(#selector(fitWindow), with: nil, afterDelay: 0)
    }

    @objc func menuMini() {
        toggleMini()
    }

    @objc func menuHideIdle() {
        Prefs.set("hideIdle", !Prefs.hideIdle)
        shownAt = nowMs()
        tick()
    }

    @objc func menuSound() {
        Prefs.set("sound", !Prefs.sound)
    }

    @objc func menuNotify() {
        Prefs.set("notify", !Prefs.notify)
    }

    @objc func menuCorner() {
        moveToCorner()
    }

    @objc func menuLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            Paths.logError("Start at login: " + error.localizedDescription)
            showAlert("Couldn't change Start at login", "macOS said: \(error.localizedDescription)\nYou can also add Claude Progress in System Settings > General > Login Items.")
        }
    }

    @objc func menuQuit() {
        NSApp.terminate(nil)
    }

    func showAlert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: Demo (spec 4)

    func startDemo() {
        guard let demoJs = Paths.resource("demo.js"), let hookJs = Paths.resource("hook.js") else {
            showAlert("The demo files are missing", "Reinstall Claude Progress: demo.js and hook.js should be inside the app.")
            return
        }
        guard let node = Paths.findNode() else {
            showAlert("The demo needs Node.js", "Install it from https://nodejs.org (or: brew install node), then try again.")
            return
        }
        let dir = Paths.demoDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: node)
        p.arguments = [demoJs, hookJs]
        var env = ProcessInfo.processInfo.environment
        env["CLAUDE_PROGRESS_DIR"] = dir.path
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            showAlert("The demo couldn't start", error.localizedDescription)
            return
        }
        demoProcess = p
        demoStartedAt = nowMs()
        demoExitedAt = nil
        demoMiniStage = 0
        demoSavedMini = model.mini
        if model.mini {
            model.mini = false
        }
        reader.setURL(dir.appendingPathComponent("state.json"))
        showPanel()
        tick()
    }

    func stopDemo() {
        if let p = demoProcess, p.isRunning {
            p.terminate()
        }
        demoProcess = nil
        demoExitedAt = nil
        model.mini = demoSavedMini
        reader.setURL(Paths.baseDir().appendingPathComponent("state.json"))
        shownAt = nowMs()
        perform(#selector(fitWindow), with: nil, afterDelay: 0)
    }

    func checkDemo(now: Double) {
        guard let p = demoProcess else { return }
        let elapsed = now - demoStartedAt
        // The window minimizes at 22 s and restores at 27 s.
        if demoMiniStage == 0 && elapsed >= 22_000 {
            demoMiniStage = 1
            model.mini = true
            perform(#selector(fitWindow), with: nil, afterDelay: 0)
        } else if demoMiniStage == 1 && elapsed >= 27_000 {
            demoMiniStage = 2
            model.mini = false
            perform(#selector(fitWindow), with: nil, afterDelay: 0)
        }
        if !p.isRunning {
            if demoExitedAt == nil {
                demoExitedAt = now
            } else if let e = demoExitedAt, now - e > 20_000 {
                stopDemo()
            }
        }
    }
}
