import Foundation
import Network

enum RelayError: LocalizedError {
    case noWiFi
    case cannotListen

    var errorDescription: String? {
        switch self {
        case .noWiFi: return String(localized: "The phone is not connected to the Wi-Fi.")
        case .cannotListen: return String(localized: "The app cannot pass this recording on to the amplifier.")
        }
    }
}

/// Plays https recordings on the M-One. Its network module has no working clock,
/// so it cannot check https certificates. The app runs a small http server on
/// the local network: the amplifier fetches `http://<phone>:<port>/r/<token>.mp3`
/// and the app serves it from a download of the https address, which goes on
/// at full speed in a temporary file while the amplifier plays.
///
/// Only addresses the app registered are served, so it is not an open proxy.
/// Playback needs the app running: `BackgroundKeeper` keeps it running in the
/// background while a recording is passed on.
final class StreamRelay: @unchecked Sendable {
    static let shared = StreamRelay()

    /// URL protocol classes for the upstream requests (tests).
    var protocolClasses: [AnyClass]?
    /// Address the amplifier reaches the phone at; nil: the Wi-Fi address.
    var hostOverride: String?
    /// How far past the downloaded part a request waits for the download
    /// instead of starting it again there: a few seconds of downloading.
    var lookahead = 4_000_000

    private let queue = DispatchQueue(label: "StreamRelay")
    private var listener: NWListener?
    private var port: UInt16?
    private var routes: [String: URL] = [:]
    private var connections: [ObjectIdentifier: RelayConnection] = [:]
    private var downloads: [String: RelaySource] = [:]
    private let directory: URL

    /// Downloads kept besides those being played, e.g. to seek back into.
    private let keptDownloads = 2

    init(directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("StreamRelay")) {
        self.directory = directory
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// True when the amplifier fetches `url` through the relay: https
    /// recordings, and HLS playlists (TV sound), which it cannot play at all.
    static func needsRelay(_ url: URL) -> Bool { url.scheme?.lowercased() == "https" || isHLS(url) || url.isFileURL }

    /// An HLS media playlist: served as one ADTS AAC file (`HLSRelaySource`).
    static func isHLS(_ url: URL) -> Bool { url.pathExtension.lowercased() == "m3u8" }

    /// A live HLS media playlist, marked "#live" (`LiveTV`): served as an
    /// endless stream (`LiveHLSRelaySource`).
    static func isLiveHLS(_ url: URL) -> Bool { isHLS(url) && url.fragment == "live" }

    /// Replaces https addresses with relay addresses; other items stay as they are.
    func prepare(_ items: [PlayItem]) async throws -> [PlayItem] {
        var result = items
        for i in result.indices where Self.needsRelay(result[i].url) {
            result[i].url = try await relayURL(for: result[i].url)
        }
        return result
    }

    /// The relay address `url` as it is now: the listener may have been
    /// restarted on another port (e.g. after iOS suspended the app) or the
    /// phone may have another Wi-Fi address. Nil for addresses this relay
    /// does not know (another app session).
    func currentURL(for url: URL) async throws -> URL? {
        guard url.path.hasPrefix("/r/") else { return nil }
        let file = String(url.path.dropFirst(3))
        let token = file.split(separator: ".").first.map(String.init) ?? ""
        guard queue.sync(execute: { routes[token] }) != nil else { return nil }
        guard let host = hostOverride ?? NetworkScanner.localAddress() else { throw RelayError.noWiFi }
        let port = try await start()
        return URL(string: "http://\(host):\(port)/r/\(file)")
    }

    /// True for an address served by this relay.
    func serves(_ url: URL) -> Bool {
        guard url.path.hasPrefix("/r/"), let token = url.path.dropFirst(3).split(separator: ".").first else { return false }
        return queue.sync { routes[String(token)] != nil }
    }

    /// The http address on this phone that serves `upstream`. The same upstream
    /// always gets the same address while the app runs.
    func relayURL(for upstream: URL) async throws -> URL {
        guard let host = hostOverride ?? NetworkScanner.localAddress() else { throw RelayError.noWiFi }
        let port = try await start()
        let token: String = queue.sync {
            if let existing = routes.first(where: { $0.value == upstream })?.key { return existing }
            let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            routes[token] = upstream
            return token
        }
        let ext = Self.isHLS(upstream) ? "aac" : upstream.pathExtension.isEmpty ? "mp3" : upstream.pathExtension
        return URL(string: "http://\(host):\(port)/r/\(token).\(ext)")!
    }

    /// The download for a request path like "/r/<token>.mp3", started on first
    /// use; nil for addresses the app did not register. Runs on `queue`.
    fileprivate func download(forPath path: String) -> RelaySource? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard path.hasPrefix("/r/") else { return nil }
        let token = path.dropFirst(3).split(separator: ".").first.map(String.init) ?? ""
        guard let upstream = routes[token] else { return nil }
        // Live: a new connection after the last one closed starts at the live edge again.
        let live = Self.isLiveHLS(upstream)
        if let download = downloads[token], live ? download.readers > 0 && !download.failed
            : !(download.failed && download.readers == 0) {
            download.lastUsed = Date()
            return download
        }
        downloads[token]?.cancel()
        let file = directory.appendingPathComponent(token)
        let download: RelaySource
        if upstream.isFileURL {
            download = LocalFileSource(file: upstream)
        } else if live {
            download = LiveHLSRelaySource(playlist: upstream, queue: queue, protocolClasses: protocolClasses)
        } else if Self.isHLS(upstream) {
            download = HLSRelaySource(playlist: upstream, file: file, queue: queue, protocolClasses: protocolClasses)
        } else {
            download = RelayDownload(upstream: upstream, file: file, lookahead: lookahead, queue: queue,
                                     protocolClasses: protocolClasses)
        }
        downloads[token] = download
        download.start()
        removeOldDownloads()
        return download
    }

    /// Deletes the least recently played downloads nobody is reading.
    private func removeOldDownloads() {
        let idle = downloads.filter { $0.value.readers == 0 }.sorted { $0.value.lastUsed > $1.value.lastUsed }
        for (token, download) in idle.dropFirst(keptDownloads) {
            download.cancel()
            downloads[token] = nil
        }
    }

    // MARK: - Listener

    private func start() async throws -> UInt16 {
        if let port = queue.sync(execute: { self.port }) { return port }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let port = self.port { continuation.resume(returning: port); return }
                guard let listener = try? NWListener(using: .tcp, on: .any) else {
                    continuation.resume(throwing: RelayError.cannotListen); return
                }
                var resumed = false
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.port = listener.port?.rawValue
                        RelayLog.shared.add("listener ready on port \(self.port.map(String.init) ?? "?")")
                        if !resumed, let port = self.port { resumed = true; continuation.resume(returning: port) }
                    case .failed, .cancelled:
                        RelayLog.shared.add("listener \(state)")
                        self.listener = nil
                        self.port = nil
                        if !resumed { resumed = true; continuation.resume(throwing: RelayError.cannotListen) }
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
                self.listener = listener
                listener.start(queue: self.queue)
            }
        }
    }

    private func accept(_ nw: NWConnection) {
        let connection = RelayConnection(nw, relay: self, queue: queue)
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        updateActivity()
        connection.onClose = { [weak self] in
            self?.connections[key] = nil
            self?.updateActivity()
        }
        connection.start()
    }

    // MARK: - Keeping the app running while passing on a recording

    private var isActive = false

    private func updateActivity() {
        let active = !connections.isEmpty
        guard active != isActive else { return }
        isActive = active
        Task { @MainActor in BackgroundKeeper.shared.setRelayActive(active) }
    }
}

/// What `RelayConnection` serves a request from: a recording that is
/// downloaded into a file, from `base` to `end`, while the amplifier reads it.
/// All of it is used on the relay's queue.
protocol RelaySource: AnyObject {
    /// Connections currently served from this source.
    var readers: Int { get set }
    var lastUsed: Date { get set }
    /// The upstream has answered (or given up): `total` and `failed` are known.
    var hasResponse: Bool { get }
    var finished: Bool { get }
    var failed: Bool { get }
    /// Bytes in the file so far.
    var received: Int { get }
    /// Position just after the last byte in the file.
    var end: Int { get }
    /// Length of the whole recording, once known.
    var total: Int? { get }
    var contentType: String { get }

    func start()
    func cancel()
    /// True when a reader at `offset` gets there by waiting.
    func reaches(_ offset: Int) -> Bool
    /// Starts again at `offset`, dropping what the file holds.
    func restart(at offset: Int)
    /// Calls `waiter` once, the next time more data arrives or the source ends.
    func wait(_ waiter: @escaping () -> Void)
    /// Up to `count` bytes at `offset` from what is in the file.
    func read(at offset: Int, count: Int) -> Data?
    /// A few bytes far outside the file, e.g. the end the amplifier reads for tags.
    func fetch(_ range: ClosedRange<Int>, completion: @escaping (Data?) -> Void)
}

/// A recording saved on the phone (`SavedRecordings`), served as it is.
final class LocalFileSource: RelaySource {
    let file: URL
    var readers = 0
    var lastUsed = Date()
    let hasResponse = true
    let finished = true
    let failed: Bool
    let total: Int?
    var received: Int { total ?? 0 }
    var end: Int { received }
    var contentType: String {
        switch file.pathExtension.lowercased() {
        case "aac": "audio/aac"
        case "m4a": "audio/mp4"
        default: "audio/mpeg"
        }
    }

    init(file: URL) {
        self.file = file
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
        total = size
        failed = size == nil
    }

    func start() {}
    func cancel() {}
    func reaches(_ offset: Int) -> Bool { true }
    func restart(at offset: Int) {}
    func wait(_ waiter: @escaping () -> Void) { waiter() }

    func read(at offset: Int, count: Int) -> Data? {
        guard offset >= 0, offset < end, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(offset))
        return try? handle.read(upToCount: count)
    }

    func fetch(_ range: ClosedRange<Int>, completion: @escaping (Data?) -> Void) {
        completion(read(at: range.lowerBound, count: range.count))
    }
}

/// One recording, downloaded into a temporary file as fast as the network
/// allows. The archive servers drop a connection that stops reading for half
/// a minute, so the download must never wait for the amplifier, which reads
/// at playback speed. A broken download resumes where it stopped.
///
/// The file holds one stretch of the recording, from `base` on. A jump far
/// ahead (Radio Steiermark's recordings run for hours) starts the download
/// again from there instead of waiting for it to get there.
final class RelayDownload: NSObject, URLSessionDataDelegate, RelaySource, @unchecked Sendable {
    let upstream: URL
    let file: URL
    /// Position in the recording of the file's first byte.
    private(set) var base = 0
    /// Bytes in the file so far.
    private(set) var received = 0
    /// Position just after the last byte downloaded.
    var end: Int { base + received }
    /// Length of the whole recording, once the server has said it.
    private(set) var total: Int?
    private(set) var contentType = "audio/mpeg"
    /// The server has answered (or given up): `total` and `failed` are known.
    private(set) var hasResponse = false
    private(set) var finished = false
    private(set) var failed = false
    /// Connections currently served from this download.
    var readers = 0
    var lastUsed = Date()

    static let maxFailures = 5

    private let lookahead: Int
    private let queue: DispatchQueue
    private let protocolClasses: [AnyClass]?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var writer: FileHandle?
    private var failures = 0
    private var waiters: [() -> Void] = []
    private var cancelled = false

    init(upstream: URL, file: URL, lookahead: Int, queue: DispatchQueue, protocolClasses: [AnyClass]?) {
        self.upstream = upstream
        self.file = file
        self.lookahead = lookahead
        self.queue = queue
        self.protocolClasses = protocolClasses
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        FileManager.default.createFile(atPath: file.path, contents: nil)
        writer = try? FileHandle(forWritingTo: file)
        guard writer != nil else { return fail() }
        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        delegateQueue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration(), delegate: self, delegateQueue: delegateQueue)
        request()
    }

    private func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = protocolClasses ?? config.protocolClasses
        return config
    }

    private func request() {
        guard !cancelled else { return }
        var request = URLRequest(url: upstream, timeoutInterval: 30)
        if end > 0 { request.setValue("bytes=\(end)-", forHTTPHeaderField: "Range") }
        request.setValue("MicromegaControl/1.1", forHTTPHeaderField: "User-Agent")
        task = session?.dataTask(with: request)
        task?.resume()
    }

    /// True when a reader at `offset` gets there by waiting.
    func reaches(_ offset: Int) -> Bool {
        offset >= base && offset <= end + lookahead
    }

    /// Starts the download again at `offset`, dropping what the file holds.
    func restart(at offset: Int) {
        guard !cancelled, writer != nil else { return }
        task?.cancel()
        task = nil
        try? writer?.truncate(atOffset: 0)
        base = offset
        received = 0
        finished = false
        failed = false
        failures = 0
        request()
        notify()
    }

    /// Calls `waiter` once, the next time more data arrives or the download ends.
    func wait(_ waiter: @escaping () -> Void) {
        waiters.append(waiter)
    }

    /// Reads up to `count` bytes at `offset` from what has been downloaded.
    func read(at offset: Int, count: Int) -> Data? {
        guard offset >= base, offset < end, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(offset - base))
        return try? handle.read(upToCount: min(count, end - offset))
    }

    /// Fetches a few bytes outside the downloaded stretch straight from the
    /// server, e.g. the end of the file the amplifier reads for tags.
    func fetch(_ range: ClosedRange<Int>, completion: @escaping (Data?) -> Void) {
        var request = URLRequest(url: upstream, timeoutInterval: 30)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        request.setValue("MicromegaControl/1.1", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: configuration())
        session.dataTask(with: request) { [queue] data, response, _ in
            session.finishTasksAndInvalidate()
            let ok = (response as? HTTPURLResponse)?.statusCode == 206 && data?.count == range.count
            queue.async { completion(ok ? data : nil) }
        }.resume()
    }

    func cancel() {
        cancelled = true
        session?.invalidateAndCancel()
        session = nil
        try? writer?.close()
        writer = nil
        try? FileManager.default.removeItem(at: file)
        notify()
    }

    private func notify() {
        let waiters = self.waiters
        self.waiters = []
        waiters.forEach { $0() }
    }

    private func fail() {
        RelayLog.shared.add("download failed: \(upstream.host ?? "")")
        failed = true
        hasResponse = true
        notify()
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard dataTask === task else { return completionHandler(.cancel) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            completionHandler(.cancel)
            return fail()
        }
        if http.statusCode == 200, end > 0 {
            // The server ignored the Range header: the answer starts at 0.
            try? writer?.truncate(atOffset: 0)
            base = 0
            received = 0
        }
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let size = range.split(separator: "/").last.flatMap({ Int($0) }) {
            total = size
        } else if http.statusCode == 200, http.expectedContentLength > 0 {
            total = Int(http.expectedContentLength)
        }
        if let type = http.value(forHTTPHeaderField: "Content-Type") { contentType = type }
        hasResponse = true
        completionHandler(.allow)
        notify()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === task, let writer, !cancelled else { return }
        do {
            try writer.seekToEnd()
            try writer.write(contentsOf: data)
        } catch {
            dataTask.cancel()
            return fail()
        }
        received += data.count
        failures = 0
        notify()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task, !cancelled, !failed else { return }
        self.task = nil
        if let total, end >= total {
            finished = true
        } else if total == nil, error == nil {
            // No length given: the end of the answer is the end of the recording.
            finished = true
        } else {
            failures += 1
            guard failures <= Self.maxFailures else { return fail() }
            queue.asyncAfter(deadline: .now() + .seconds(failures)) { [weak self] in
                guard let self, self.task == nil, !self.finished else { return }
                self.request()
            }
            return
        }
        hasResponse = true
        notify()
    }
}

/// One request of the amplifier: reads it and serves the requested bytes
/// from the recording's download, waiting where the download has not got to yet.
/// Sends one piece at a time, so it goes at the pace the amplifier reads.
private final class RelayConnection: @unchecked Sendable {
    var onClose: (() -> Void)?

    private let connection: NWConnection
    private weak var relay: StreamRelay?
    private let queue: DispatchQueue
    private var download: RelaySource?
    private var request = Data()
    private var isHead = false
    private var rangeHeader: String?
    /// Next byte to send and the last byte to send (nil: to the end).
    private var offset = 0
    private var last: Int?
    /// A short closed range: fetched from the server if it lies far outside the download.
    private var isSmall = false
    private var closed = false

    private let chunk = 256 * 1024
    /// A short name for the log: "c12".
    private let id: String = {
        RelayConnection.counter += 1
        return "c\(RelayConnection.counter)"
    }()
    nonisolated(unsafe) private static var counter = 0
    private static let smallRead = 256_000

    init(_ connection: NWConnection, relay: StreamRelay, queue: DispatchQueue) {
        self.connection = connection
        self.relay = relay
        self.queue = queue
    }

    func start() {
        RelayLog.shared.add("\(id) connection from \(connection.endpoint)")
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed(let error):
                if let self { RelayLog.shared.add("\(self.id) failed: \(error)") }
                self?.close()
            case .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        receiveRequest()
    }

    private func receiveRequest() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.request.append(data) }
            if let head = RelayRequest.parse(self.request) {
                self.handle(head)
            } else if isComplete || error != nil || self.request.count > 32_768 {
                self.close()
            } else {
                self.receiveRequest()
            }
        }
    }

    private func handle(_ head: RelayRequest) {
        let extra = head.headers.filter { !["host", "range", "connection", "user-agent", "accept"].contains($0.key) }
        RelayLog.shared.add("\(id) \(head.method) \(head.path) range=\(head.headers["range"] ?? "-")"
            + (extra.isEmpty ? "" : " \(extra.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " "))"))
        guard head.method == "GET" || head.method == "HEAD" else { return respond(status: 405) }
        guard let download = relay?.download(forPath: head.path) else { return respond(status: 404) }
        self.download = download
        download.readers += 1
        isHead = head.method == "HEAD"
        rangeHeader = head.headers["range"]
        whenAnswered()
    }

    private func whenAnswered() {
        guard let download, !closed else { return }
        guard download.hasResponse else { return download.wait { [weak self] in self?.whenAnswered() } }
        if download.failed && download.received == 0 { return respond(status: 502) }
        sendHead()
    }

    private func sendHead() {
        guard let download else { return }
        var status = 200
        var lines: [String] = []
        if let total = download.total {
            if let range = rangeHeader.flatMap({ Self.parseRange($0, total: total) }) {
                guard range.lowerBound < total else { return respond(status: 416, extra: ["Content-Range: bytes */\(total)"]) }
                status = 206
                offset = range.lowerBound
                last = min(range.upperBound, total - 1)
                isSmall = last! - offset < Self.smallRead
                lines.append("Content-Range: bytes \(offset)-\(last!)/\(total)")
            } else {
                last = total - 1
            }
            lines.append("Content-Length: \(last! - offset + 1)")
            lines.append("Accept-Ranges: bytes")
        }
        lines.insert("HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))", at: 0)
        RelayLog.shared.add("\(id) answers \(status) from \(offset) total=\(download.total.map(String.init) ?? "?")")
        lines.append("Content-Type: \(download.contentType)")
        lines.append("Connection: close")
        let head = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        connection.send(content: head, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil || self.isHead { return self.finish() }
            self.pump()
        })
    }

    /// Sends the next piece, or waits for the download to get there.
    private func pump() {
        guard let download, !closed else { return }
        if let last, offset > last { return finish() }
        if !download.reaches(offset) {
            if isSmall, let last { return fetchDirectly(offset...last) }
            // A jump far ahead or back: download from there.
            download.restart(at: offset)
        }
        let end = min(download.end, (last ?? Int.max - 1) + 1)
        if end > offset {
            guard let data = download.read(at: offset, count: min(chunk, end - offset)), !data.isEmpty else { return close() }
            connection.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                if error != nil { return self.close() }
                self.offset += data.count
                self.pump()
            })
        } else if download.finished || download.failed {
            finish()
        } else {
            download.wait { [weak self] in self?.queue.async { self?.pump() } }
        }
    }

    private func fetchDirectly(_ range: ClosedRange<Int>) {
        download?.fetch(range) { [weak self] data in
            guard let self, !self.closed else { return }
            guard let data else { return self.close() }
            self.connection.send(content: data, completion: .contentProcessed { [weak self] _ in self?.finish() })
        }
    }

    /// "bytes=a-b" or "bytes=a-" as a closed range; nil for anything else.
    static func parseRange(_ header: String, total: Int) -> ClosedRange<Int>? {
        guard header.lowercased().hasPrefix("bytes="), !header.contains(",") else { return nil }
        let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let from = Int(parts[0].trimmingCharacters(in: .whitespaces)) else { return nil }
        let to = Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? total - 1
        return to >= from ? from...to : nil
    }

    private func respond(status: Int, extra: [String] = []) {
        RelayLog.shared.add("\(id) answers \(status)")
        let lines = ["HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))"]
            + extra + ["Content-Length: 0", "Connection: close"]
        let head = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        connection.send(content: head, completion: .contentProcessed { [weak self] _ in self?.finish() })
    }

    /// Closes once everything sent so far has gone out.
    private func finish() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in self?.close() })
    }

    private func close() {
        guard !closed else { return }
        closed = true
        RelayLog.shared.add("\(id) closed at \(offset)\(download?.failed == true ? ", download failed" : "")")
        download?.readers -= 1
        download?.lastUsed = Date()
        download = nil
        connection.cancel()
        let onClose = self.onClose
        self.onClose = nil
        onClose?()
    }
}

/// The request line and headers of an HTTP request.
struct RelayRequest: Equatable {
    let method: String
    let path: String
    /// Header names in lower case.
    let headers: [String: String]

    /// Nil until the blank line that ends the headers has arrived.
    static func parse(_ data: Data) -> RelayRequest? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let text = String(decoding: data[..<end.lowerBound], as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        let parts = lines.removeFirst().split(separator: " ")
        guard parts.count >= 2 else { return RelayRequest(method: "", path: "", headers: [:]) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return RelayRequest(method: String(parts[0]), path: String(parts[1]), headers: headers)
    }
}
