import Foundation
import AppKit
import UserNotifications

// Paths, prefs, the alive heartbeat, the error log, notifications and node lookup.

enum Paths {
    /// ~/.claude-progress, or $CLAUDE_PROGRESS_DIR when set (same rule as hook.js).
    static func baseDir() -> URL {
        let env = ProcessInfo.processInfo.environment
        if let d = env["CLAUDE_PROGRESS_DIR"], !d.isEmpty {
            return URL(fileURLWithPath: (d as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude-progress", isDirectory: true)
    }

    static func demoDir() -> URL {
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude-progress", isDirectory: true)
            .appendingPathComponent("demo", isDirectory: true)
    }

    static func aliveFile() -> URL {
        return baseDir().appendingPathComponent("alive")
    }

    static func touchAlive() {
        let dir = baseDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        _ = FileManager.default.createFile(atPath: aliveFile().path, contents: Data(), attributes: nil)
    }

    static func removeAlive() {
        try? FileManager.default.removeItem(at: aliveFile())
    }

    /// Appends one line to window-errors.log (never file content).
    static func logError(_ message: String) {
        let dir = baseDir()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
        let file = dir.appendingPathComponent("window-errors.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = stamp + "  mac  " + String(message.prefix(200)) + "\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: file.path) {
            if let h = try? FileHandle(forWritingTo: file) {
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: data)
                try? h.close()
            }
        } else {
            try? data.write(to: file)
        }
    }

    static func resource(_ name: String) -> String? {
        guard let dir = Bundle.main.resourceURL else { return nil }
        let p = dir.appendingPathComponent(name).path
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }

    /// node from PATH, /opt/homebrew/bin, /usr/local/bin, then a login shell.
    static func findNode() -> String? {
        var dirs: [String] = []
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            dirs.append(contentsOf: path.split(separator: ":").map { String($0) })
        }
        dirs.append("/opt/homebrew/bin")
        dirs.append("/usr/local/bin")
        for d in dirs where !d.isEmpty {
            let p = (d as NSString).appendingPathComponent("node")
            if FileManager.default.isExecutableFile(atPath: p) {
                return p
            }
        }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-lc", "command -v node"]
        let pipe = Pipe()
        shell.standardOutput = pipe
        shell.standardError = FileHandle.nullDevice
        do {
            try shell.run()
        } catch {
            return nil
        }
        shell.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let out = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !out.isEmpty && FileManager.default.isExecutableFile(atPath: out) {
            return out
        }
        return nil
    }
}

/// Preferences in UserDefaults (spec 3.6).
enum Prefs {
    static var defaults: UserDefaults { return UserDefaults.standard }

    static func bool(_ key: String, _ fallback: Bool) -> Bool {
        if let v = defaults.object(forKey: key) as? Bool {
            return v
        }
        return fallback
    }

    static func set(_ key: String, _ value: Bool) {
        defaults.set(value, forKey: key)
    }

    static var details: Bool { return bool("details", true) }
    static var mini: Bool { return bool("mini", false) }
    static var hideIdle: Bool { return bool("hideIdle", false) }
    static var sound: Bool { return bool("sound", true) }
    static var notify: Bool { return bool("notify", true) }

    /// The saved home (right and bottom edges of the window), or nil for the corner.
    static func home() -> NSPoint? {
        if bool("corner", true) { return nil }
        guard let r = defaults.object(forKey: "right") as? Double,
              let b = defaults.object(forKey: "bottom") as? Double else { return nil }
        return NSPoint(x: r, y: b)
    }

    static func saveHome(_ p: NSPoint?) {
        if let p = p {
            defaults.set(false, forKey: "corner")
            defaults.set(Double(p.x), forKey: "right")
            defaults.set(Double(p.y), forKey: "bottom")
        } else {
            defaults.set(true, forKey: "corner")
            defaults.removeObject(forKey: "right")
            defaults.removeObject(forKey: "bottom")
        }
    }
}

/// macOS notifications. Asks for permission the first time one is needed; fails quietly.
final class Notifier {
    private var asked = false

    private var usable: Bool {
        return Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    func send(title: String, body: String) {
        guard usable else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        if !asked {
            asked = true
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                if granted {
                    UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
                }
            }
            return
        }
        center.add(request, withCompletionHandler: nil)
    }
}

enum Sounds {
    static func chime() {
        if let s = NSSound(named: NSSound.Name("Glass")) {
            s.play()
        }
    }
}
