import Foundation

// Reads state.json safely (spec 1.4). Never touches state.lock.

public let maxStateBytes: UInt64 = 5 * 1024 * 1024

public final class StateFileReader {
    public private(set) var state = ProgressState()
    public private(set) var url: URL
    /// Called with a short message (never file content) when a read fails.
    public var onError: ((String) -> Void)?

    private var lastSize: UInt64 = 0
    private var lastMtime: Double = -1
    private var lastParse: Date = .distantPast
    private var lastError = ""

    public init(url: URL) {
        self.url = url
    }

    /// Point the reader at another file (demo mode); the state starts empty.
    public func setURL(_ newURL: URL) {
        if newURL != url {
            url = newURL
            state = ProgressState()
            lastSize = 0
            lastMtime = -1
            lastParse = .distantPast
        }
    }

    /// Re-reads when the file changed (or the last parse is 2 s old). Returns true when the state changed.
    @discardableResult
    public func refresh(now: Date = Date()) -> Bool {
        let path = url.path
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            // No file yet (or the demo deleted it): nothing is running.
            if !state.sessions.isEmpty {
                state = ProgressState()
                lastMtime = -1
                return true
            }
            return false
        }
        guard let attrs = try? fm.attributesOfItem(atPath: path) else { return false }
        let size: UInt64 = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let mdate: Date = (attrs[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        let mtime = mdate.timeIntervalSince1970
        if size == lastSize && mtime == lastMtime && now.timeIntervalSince(lastParse) < 2 {
            return false
        }
        if size > maxStateBytes {
            report("state.json is larger than 5 MB; keeping the last good state")
            lastSize = size
            lastMtime = mtime
            lastParse = now
            return false
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            report("could not read state.json")
            return false
        }
        lastSize = size
        lastMtime = mtime
        lastParse = now
        if data.isEmpty {
            return false
        }
        do {
            let next = try StateDecoder.decode(data)
            lastError = ""
            if next != state {
                state = next
                return true
            }
            return false
        } catch {
            report("state.json could not be parsed; keeping the last good state")
            return false
        }
    }

    private func report(_ message: String) {
        if message == lastError { return }
        lastError = message
        onError?(String(message.prefix(200)))
    }
}
