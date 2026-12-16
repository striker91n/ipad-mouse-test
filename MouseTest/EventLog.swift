import Foundation
import QuartzCore

/// Thread-safe, line-oriented event logger. Every event is written straight to
/// Documents/mouse-test.log with FileHandle.write (a direct write(2), no
/// userspace buffering) and mirrored into a small in-memory ring for the UI.
final class EventLog {
    static let shared = EventLog()

    let fileURL: URL
    private let lock = NSLock()
    private var handle: FileHandle?
    private var recent: [String] = []
    private let maxRecent = 10

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let url = docs.appendingPathComponent("mouse-test.log")
        self.fileURL = url
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: nil)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            _ = try? h.seekToEnd()
            handle = h
        }
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "\t": out += "\\t"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\\": out += "\\\\"
            default: out.append(ch)
            }
        }
        return out
    }

    @discardableResult
    func log(src: String, type: String, fields: [(String, String)] = [:], sync: Bool = true) -> String {
        let tms = Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
        let mono = CACurrentMediaTime()
        var line = "t_ms=\(tms)\tmono=\(String(format: "%.6f", mono))\tsrc=\(src)\ttype=\(type)"
        var parts: [String] = []
        parts.reserveCapacity(fields.count)
        for (k, v) in fields {
            let ev = EventLog.escape(v)
            line += "\t\(k)=\(ev)"
            parts.append("\(k)=\(ev)")
        }
        let raw = line + "\n"
        var compact = "\(src) \(type)"
        if !parts.isEmpty { compact += " " + parts.joined(separator: " ") }
        if compact.count > 112 {
            compact = String(compact.prefix(109)) + "..."
        }
        let data = raw.data(using: .utf8)
        lock.lock()
        if let h = handle, let data = data {
            do {
                try h.write(contentsOf: data)
                if sync { try? h.synchronize() }
            } catch {
                handle = nil
            }
        }
        recent.append(compact)
        if recent.count > maxRecent {
            recent.removeFirst(recent.count - maxRecent)
        }
        lock.unlock()
        return line
    }

    func recentSnapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return recent
    }
}
