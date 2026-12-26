import Foundation

/// What the relay and the app did around passing recordings on, newest last:
/// the amplifier's requests, connections opening and closing, the listener
/// restarting, the app keeping itself running. Kept in memory for the
/// session, shown and shared in Settings, so a stall can be traced.
final class RelayLog: @unchecked Sendable {
    static let shared = RelayLog()
    static let maxLines = 400

    private let lock = NSLock()
    private var lines: [String] = []
    private let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    func add(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        lines.append("\(clock.string(from: Date())) \(message)")
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }

    func clear() {
        lock.lock()
        lines = []
        lock.unlock()
    }
}
