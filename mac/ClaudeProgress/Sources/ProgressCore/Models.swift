import Foundation

// Models for ~/.claude-progress/state.json (spec 1.2). hook.js is the only writer.
// Decoding is lenient on purpose: a missing, null or wrongly typed field becomes nil,
// a number is kept only when it is finite, and one bad session or step is skipped
// without hiding the others. Decoding the top level only fails on invalid JSON.

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }
    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

/// Always decodes, consuming one element of an unkeyed container.
struct SkipValue: Decodable {
    init(from decoder: Decoder) throws {}
}

extension KeyedDecodingContainer {
    func lenientNumber(_ key: Key) -> Double? {
        let v: Double? = try? self.decodeIfPresent(Double.self, forKey: key)
        guard let d = v, d.isFinite else { return nil }
        return d
    }

    func lenientString(_ key: Key) -> String? {
        let v: String? = try? self.decodeIfPresent(String.self, forKey: key)
        return v
    }

    func lenientBool(_ key: Key) -> Bool? {
        let v: Bool? = try? self.decodeIfPresent(Bool.self, forKey: key)
        return v
    }

    func lenientObject<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        let v: T? = try? self.decodeIfPresent(type, forKey: key)
        return v
    }

    /// A JSON object of objects; entries that fail to decode are skipped.
    func lenientMap<T: Decodable>(_ type: T.Type, _ key: Key) -> [String: T] {
        var out: [String: T] = [:]
        guard self.contains(key) else { return out }
        guard let nested = try? self.nestedContainer(keyedBy: AnyKey.self, forKey: key) else { return out }
        for k in nested.allKeys {
            let v: T? = try? nested.decode(type, forKey: k)
            if let value = v {
                out[k.stringValue] = value
            }
        }
        return out
    }

    /// A JSON array of objects; elements that fail to decode are skipped.
    func lenientArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T] {
        var out: [T] = []
        guard self.contains(key) else { return out }
        guard var list = try? self.nestedUnkeyedContainer(forKey: key) else { return out }
        var guardCount = 0
        while !list.isAtEnd && guardCount < 100_000 {
            guardCount += 1
            let before = list.currentIndex
            let isNull: Bool = (try? list.decodeNil()) ?? false
            if isNull { continue }
            let v: T? = try? list.decode(type)
            if let value = v {
                out.append(value)
            } else {
                _ = try? list.decode(SkipValue.self)
            }
            if list.currentIndex == before { break }
        }
        return out
    }
}

public struct NeedsYou: Codable, Equatable {
    public var since: Double?
    public var message: String?

    public init(since: Double? = nil, message: String? = nil) {
        self.since = since
        self.message = message
    }

    enum CodingKeys: String, CodingKey {
        case since, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        since = c.lenientNumber(.since)
        message = c.lenientString(.message)
    }
}

public struct EndedOn: Codable, Equatable {
    public var error: String?
    public var at: Double?

    public init(error: String? = nil, at: Double? = nil) {
        self.error = error
        self.at = at
    }

    enum CodingKeys: String, CodingKey {
        case error, at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        error = c.lenientString(.error)
        at = c.lenientNumber(.at)
    }
}

public struct Step: Codable, Equatable {
    public var key: String?
    public var cat: String?
    public var label: String?
    public var detail: String?
    public var startedAt: Double?
    public var estimateMs: Double?
    public var pausedMs: Double?
    public var by: String?
    public var agent: String?
    public var who: String?
    public var role: String?
    public var done: Double?
    public var endedAt: Double?
    public var ok: Bool?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case key, cat, label, detail, startedAt, estimateMs, pausedMs, by, agent, who, role, done, endedAt, ok
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lenientString(.key)
        cat = c.lenientString(.cat)
        label = c.lenientString(.label)
        detail = c.lenientString(.detail)
        startedAt = c.lenientNumber(.startedAt)
        estimateMs = c.lenientNumber(.estimateMs)
        pausedMs = c.lenientNumber(.pausedMs)
        by = c.lenientString(.by)
        agent = c.lenientString(.agent)
        who = c.lenientString(.who)
        role = c.lenientString(.role)
        done = c.lenientNumber(.done)
        endedAt = c.lenientNumber(.endedAt)
        ok = c.lenientBool(.ok)
    }
}

public struct Bg: Codable, Equatable {
    public var label: String?
    public var detail: String?
    public var cat: String?
    public var startedAt: Double?
    public var out: String?
    public var by: String?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case label, detail, cat, startedAt, out, by
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = c.lenientString(.label)
        detail = c.lenientString(.detail)
        cat = c.lenientString(.cat)
        startedAt = c.lenientNumber(.startedAt)
        out = c.lenientString(.out)
        by = c.lenientString(.by)
    }
}

public struct Session: Codable, Equatable {
    public var cwd: String?
    public var title: String?
    public var updatedAt: Double?
    public var turnStartedAt: Double?
    public var turnEstimateMs: Double?
    public var steps: [String: Step] = [:]
    public var log: [Step] = []
    public var finishedAt: Double?
    public var lastTurnStartedAt: Double?
    public var lastTurnMs: Double?
    public var pausedMs: Double?
    public var needsYou: NeedsYou?
    public var waiting: Bool?
    public var endedOn: EndedOn?
    public var teamDoneAt: Double?
    public var promptChars: Double?
    public var bg: [String: Bg] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey {
        case cwd, title, updatedAt, turnStartedAt, turnEstimateMs, steps, log, finishedAt
        case lastTurnStartedAt, lastTurnMs, pausedMs, needsYou, waiting, endedOn, teamDoneAt, promptChars, bg
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cwd = c.lenientString(.cwd)
        title = c.lenientString(.title)
        updatedAt = c.lenientNumber(.updatedAt)
        turnStartedAt = c.lenientNumber(.turnStartedAt)
        turnEstimateMs = c.lenientNumber(.turnEstimateMs)
        steps = c.lenientMap(Step.self, .steps)
        log = c.lenientArray(Step.self, .log)
        finishedAt = c.lenientNumber(.finishedAt)
        lastTurnStartedAt = c.lenientNumber(.lastTurnStartedAt)
        lastTurnMs = c.lenientNumber(.lastTurnMs)
        pausedMs = c.lenientNumber(.pausedMs)
        needsYou = c.lenientObject(NeedsYou.self, .needsYou)
        waiting = c.lenientBool(.waiting)
        endedOn = c.lenientObject(EndedOn.self, .endedOn)
        teamDoneAt = c.lenientNumber(.teamDoneAt)
        promptChars = c.lenientNumber(.promptChars)
        bg = c.lenientMap(Bg.self, .bg)
    }
}

public struct ProgressState: Codable, Equatable {
    public var sessions: [String: Session] = [:]
    public var updatedAt: Double?

    public init() {}

    public init(sessions: [String: Session], updatedAt: Double? = nil) {
        self.sessions = sessions
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case sessions, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessions = c.lenientMap(Session.self, .sessions)
        updatedAt = c.lenientNumber(.updatedAt)
    }
}

public enum StateDecoder {
    /// Decodes state.json bytes. Accepts and strips a leading UTF-8 BOM.
    /// Throws only when the bytes are not a JSON object.
    public static func decode(_ data: Data) throws -> ProgressState {
        var bytes = data
        if bytes.count >= 3 && bytes[bytes.startIndex] == 0xEF
            && bytes[bytes.startIndex + 1] == 0xBB && bytes[bytes.startIndex + 2] == 0xBF {
            bytes = bytes.subdata(in: (bytes.startIndex + 3)..<bytes.endIndex)
        }
        let decoder = JSONDecoder()
        return try decoder.decode(ProgressState.self, from: bytes)
    }
}
