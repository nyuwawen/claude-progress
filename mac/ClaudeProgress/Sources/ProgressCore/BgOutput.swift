import Foundation

// Background commands (spec 2.8): progress and exit code read from the tail of
// Claude Code's tasks/<id>.output file.

public struct BgInfo: Equatable {
    public var exit: Int64?
    public var pct: Double?
    public var line: String
    /// The file's modification time, epoch ms.
    public var at: Double

    public init(exit: Int64?, pct: Double?, line: String, at: Double) {
        self.exit = exit
        self.pct = pct
        self.line = line
        self.at = at
    }
}

/// The capture groups of the first match, or nil.
func firstMatchGroups(_ pattern: String, _ s: String) -> [String]? {
    guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
    let ns = s as NSString
    guard let m = re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
    var out: [String] = []
    for i in 0..<m.numberOfRanges {
        let r = m.range(at: i)
        if r.location == NSNotFound {
            out.append("")
        } else {
            out.append(ns.substring(with: r))
        }
    }
    return out
}

func firstMatchLocation(_ pattern: String, _ s: String) -> Int? {
    guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
    let ns = s as NSString
    guard let m = re.firstMatch(in: s, options: [], range: NSRange(location: 0, length: ns.length)) else { return nil }
    return m.range.location
}

func replacingMatches(_ pattern: String, in s: String, with template: String) -> String {
    guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return s }
    let ns = s as NSString
    return re.stringByReplacingMatches(in: s, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: template)
}

/// Split into lines; within each line keep the text after the last carriage return
/// (a progress bar rewriting itself), trim, drop empty lines.
func outputLines(_ text: String) -> [String] {
    var lines: [String] = []
    var cur = String.UnicodeScalarView()
    var pendingCR = false
    for u in text.unicodeScalars {
        if u == "\n" {
            lines.append(String(cur))
            cur = String.UnicodeScalarView()
            pendingCR = false
        } else if u == "\r" {
            pendingCR = true
        } else {
            if pendingCR {
                cur = String.UnicodeScalarView()
                pendingCR = false
            }
            cur.append(u)
        }
    }
    lines.append(String(cur))
    var out: [String] = []
    for l in lines {
        let t = l.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty {
            out.append(t)
        }
    }
    return out
}

let exitPattern = #"\[exited with code (-?\d+)\]\s*$"#
let percentPattern = #"(?<![\d.])(\d{1,3}(?:\.\d+)?)\s*%"#
let countPattern = #"(?<![\w/:.-])(\d+)\s*/\s*(\d+)(?![\w/:.%-])"#

public func parseBgOutput(_ data: Data, mtime: Double) -> BgInfo {
    var bytes = [UInt8](data)
    let n = bytes.count
    var exit8: Int64? = nil
    let bom16 = n >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE
    let looks16 = n >= 4 && (bytes[1] == 0 || bytes[2] == 0) && bytes.contains(0)
    var text: String
    if bom16 || looks16 {
        // Claude Code appends "[exited with code N]" in UTF-8 even after UTF-16 output.
        let k = min(64, n)
        let tailBytes = Array(bytes[(n - k)..<n])
        let tail8 = String(bytes: tailBytes, encoding: .isoLatin1) ?? ""
        if let groups = firstMatchGroups(#"[\r\n]*\[exited with code (-?\d+)\]\s*$"#, tail8),
           let loc = firstMatchLocation(#"[\r\n]*\[exited with code (-?\d+)\]\s*$"#, tail8) {
            exit8 = Int64(groups[1])
            let cutN = max(0, n - k + loc)
            let s0 = cutN % 2
            if cutN - s0 > 0 {
                bytes = Array(bytes[s0..<cutN])
            } else {
                bytes = []
            }
        }
        if bytes.count % 2 == 1 {
            bytes.removeLast()
        }
        text = String(data: Data(bytes), encoding: .utf16LittleEndian) ?? ""
    } else {
        text = String(decoding: bytes, as: UTF8.self)
    }
    text = text.replacingOccurrences(of: "\u{0}", with: "")
    text = text.replacingOccurrences(of: "\u{FEFF}", with: "")
    text = replacingMatches(#"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)"#, in: text, with: "")
    text = replacingMatches(#"\x1b\[[0-9;?]*[A-Za-z]"#, in: text, with: "")

    var lines = outputLines(text)
    var exitCode: Int64? = exit8
    if let g = firstMatchGroups(exitPattern, text) {
        exitCode = Int64(g[1]) ?? exitCode
        lines = lines.filter { !$0.hasPrefix("[exited with code") }
    }

    var pct: Double? = nil
    var i = lines.count - 1
    while i >= 0 && i >= lines.count - 3 {
        let l = lines[i]
        if let p = firstMatchGroups(percentPattern, l), let v = Double(p[1]), v <= 100 {
            pct = v
            break
        }
        if let f = firstMatchGroups(countPattern, l), let a = Double(f[1]), let b = Double(f[2]), b >= 10, a <= b {
            pct = 100 * a / b
            break
        }
        i -= 1
    }

    var line = lines.last ?? ""
    if line.count > 90 {
        line = String(line.prefix(90)) + "..."
    }
    return BgInfo(exit: exitCode, pct: pct, line: line, at: mtime)
}

// MARK: - Which files may be read

func realPath(_ p: String) -> String? {
    guard let r = realpath(p, nil) else { return nil }
    defer { free(r) }
    return String(cString: r)
}

/// The resolved path when `out` is a Claude Code task output file in an allowed place, else nil.
public func allowedBgPath(_ out: String, home: String) -> String? {
    if out.hasPrefix("//") || out.hasPrefix("\\\\") { return nil }
    if firstMatchGroups(#"/tasks/[\w.-]+\.output$"#, out) == nil { return nil }
    guard let resolved = realPath(out) else { return nil }
    var bases: [String] = ["/tmp", "/private/tmp", home + "/.claude"]
    if let t = realPath(NSTemporaryDirectory()) { bases.append(t) }
    if let t = realPath("/tmp") { bases.append(t) }
    if let t = realPath(home + "/.claude") { bases.append(t) }
    for b in bases {
        var base = b
        while base.hasSuffix("/") && base.count > 1 { base.removeLast() }
        if resolved.hasPrefix(base + "/") { return resolved }
    }
    return nil
}

/// Reads background output files, cached by (size, mtime).
public final class BgOutputReader {
    struct Cached {
        var size: UInt64
        var mtime: Double
        var info: BgInfo
    }

    private var cache: [String: Cached] = [:]
    private let home: String

    public init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    public func info(for bg: Bg) -> BgInfo? {
        guard let out = bg.out, let path = allowedBgPath(out, home: home) else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let size: UInt64 = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mdate: Date = (attrs[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let mtime = mdate.timeIntervalSince1970 * 1000
        if let c = cache[path], c.size == size, c.mtime == mtime {
            return c.info
        }
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        let count: UInt64 = min(UInt64(8192), size)
        var data = Data()
        do {
            try fh.seek(toOffset: size - count)
            data = try fh.read(upToCount: Int(count)) ?? Data()
        } catch {
            return nil
        }
        let info = parseBgOutput(data, mtime: mtime)
        if cache.count > 200 { cache.removeAll() }
        cache[path] = Cached(size: size, mtime: mtime, info: info)
        return info
    }
}

// MARK: - Rows shown on a card

public let bgQuietMs: Double = 600_000
public let bgFinishedShowMs: Double = 90_000

public struct ShownBg: Equatable {
    public var id: String
    public var bg: Bg
    public var info: BgInfo
    public var running: Bool
}

public func bgShown(_ s: Session, now: Double, info: (Bg) -> BgInfo?) -> [ShownBg] {
    var out: [ShownBg] = []
    for k in s.bg.keys.sorted() {
        guard let b = s.bg[k], let inf = info(b) else { continue }
        let running = inf.exit == nil
        if running && now - inf.at > bgQuietMs { continue }
        if !running && now - inf.at > bgFinishedShowMs { continue }
        out.append(ShownBg(id: k, bg: b, info: inf, running: running))
    }
    let indexed = Array(out.enumerated())
    let sorted = indexed.sorted { (a, b) -> Bool in
        if a.element.running != b.element.running { return a.element.running }
        let sa = finite(a.element.bg.startedAt) ?? 0
        let sb = finite(b.element.bg.startedAt) ?? 0
        if sa != sb { return sa < sb }
        return a.offset < b.offset
    }
    return sorted.map { $0.element }
}

public func bgRow(_ x: ShownBg, now: Double) -> BgRow {
    let start = finite(x.bg.startedAt) ?? x.info.at
    let name = x.bg.label ?? x.bg.detail ?? "Background command"
    var right: String
    var pct: Double
    var tone: Tone
    var opacity: Double = 1
    if x.running {
        let p: String
        if let v = x.info.pct {
            p = pctText(v)
            pct = v
        } else {
            p = "running"
            pct = 15
            opacity = 0.4
        }
        right = p + nameSeparator + formatDuration(now - start)
        tone = .cat(Cat(raw: x.bg.cat ?? "run"))
    } else {
        let code = x.info.exit ?? 0
        if code == 0 {
            right = "done" + nameSeparator + formatDuration(x.info.at - start)
            tone = .done
        } else {
            right = "failed (code \(code))" + nameSeparator + formatDuration(x.info.at - start)
            tone = .fail
        }
        pct = 100
    }
    let line = x.info.line.isEmpty ? "Waiting for output…" : x.info.line
    return BgRow(id: x.id, name: name, right: right, pct: pct, barTone: tone, barOpacity: opacity, line: line, running: x.running)
}
