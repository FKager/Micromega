import Foundation
import Network
import UIKit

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
/// and the app passes on the bytes it fetches from the https address.
///
/// Only addresses the app registered are served, so it is not an open proxy.
/// Playback needs the app: while a recording is passed on, the screen does not
/// lock by itself, and iOS gives the app some extra time in the background.
final class StreamRelay: @unchecked Sendable {
    static let shared = StreamRelay()

    /// URL protocol classes for the upstream requests (tests).
    var protocolClasses: [AnyClass]?
    /// Address the amplifier reaches the phone at; nil: the Wi-Fi address.
    var hostOverride: String?

    private let queue = DispatchQueue(label: "StreamRelay")
    private var listener: NWListener?
    private var port: UInt16?
    private var routes: [String: URL] = [:]
    private var connections: [ObjectIdentifier: RelayConnection] = [:]

    /// True when the amplifier fetches `url` through the relay.
    static func needsRelay(_ url: URL) -> Bool { url.scheme?.lowercased() == "https" }

    /// Replaces https addresses with relay addresses; other items stay as they are.
    func prepare(_ items: [PlayItem]) async throws -> [PlayItem] {
        var result = items
        for i in result.indices where Self.needsRelay(result[i].url) {
            result[i].url = try await relayURL(for: result[i].url)
        }
        return result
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
        let ext = upstream.pathExtension.isEmpty ? "mp3" : upstream.pathExtension
        return URL(string: "http://\(host):\(port)/r/\(token).\(ext)")!
    }

    /// The registered address for a request path like "/r/<token>.mp3". Runs on `queue`.
    fileprivate func upstream(forPath path: String) -> URL? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard path.hasPrefix("/r/") else { return nil }
        let token = path.dropFirst(3).split(separator: ".").first.map(String.init) ?? ""
        return routes[token]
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
                        if !resumed, let port = self.port { resumed = true; continuation.resume(returning: port) }
                    case .failed, .cancelled:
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
        let connection = RelayConnection(nw, relay: self, queue: queue, protocolClasses: protocolClasses)
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        updateActivity()
        connection.onClose = { [weak self] in
            self?.connections[key] = nil
            self?.updateActivity()
        }
        connection.start()
    }

    // MARK: - Keeping the app alive while passing on a recording

    private var isActive = false

    private func updateActivity() {
        let active = !connections.isEmpty
        guard active != isActive else { return }
        isActive = active
        DispatchQueue.main.async { Self.setActive(active) }
    }

    @MainActor private static var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    @MainActor private static func setActive(_ active: Bool) {
        UIApplication.shared.isIdleTimerDisabled = active
        if active, backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "StreamRelay") {
                UIApplication.shared.endBackgroundTask(backgroundTask)
                backgroundTask = .invalid
            }
        } else if !active, backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}

/// One request of the amplifier: reads it, fetches the upstream address
/// (passing on a Range header, so the amplifier can resume and seek) and
/// streams the answer back, pausing the download while the amplifier is behind.
private final class RelayConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    var onClose: (() -> Void)?

    private let connection: NWConnection
    private weak var relay: StreamRelay?
    private let queue: DispatchQueue
    private let protocolClasses: [AnyClass]?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var request = Data()
    private var isHead = false
    private var pending = 0
    private var closed = false

    private let highWater = 2_000_000
    private let lowWater = 500_000

    init(_ connection: NWConnection, relay: StreamRelay, queue: DispatchQueue, protocolClasses: [AnyClass]?) {
        self.connection = connection
        self.relay = relay
        self.queue = queue
        self.protocolClasses = protocolClasses
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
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
        guard head.method == "GET" || head.method == "HEAD" else { return respond(status: 405) }
        guard let upstream = relay?.upstream(forPath: head.path) else { return respond(status: 404) }
        isHead = head.method == "HEAD"
        var request = URLRequest(url: upstream, timeoutInterval: 30)
        request.httpMethod = head.method
        if let range = head.headers["range"] { request.setValue(range, forHTTPHeaderField: "Range") }
        request.setValue("MicromegaControl/1.1", forHTTPHeaderField: "User-Agent")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = protocolClasses ?? config.protocolClasses
        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        delegateQueue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        task = session?.dataTask(with: request)
        task?.resume()
    }

    private func respond(status: Int) {
        let head = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))\r\n"
            + "Content-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] _ in self?.close() })
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { completionHandler(.cancel); return respond(status: 502) }
        let status = http.statusCode
        var lines = ["HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))"]
        lines.append("Content-Type: \(http.value(forHTTPHeaderField: "Content-Type") ?? "audio/mpeg")")
        for name in ["Content-Length", "Content-Range", "Accept-Ranges"] {
            if let value = http.value(forHTTPHeaderField: name) { lines.append("\(name): \(value)") }
        }
        lines.append("Connection: close")
        let head = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        let body = !isHead && (200..<300).contains(status)
        connection.send(content: head, completion: .contentProcessed { [weak self] error in
            if error != nil || !body { self?.close() }
        })
        completionHandler(body ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !closed else { return }
        pending += data.count
        if pending > highWater { dataTask.suspend() }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.pending -= data.count
            if error != nil { self.close(); return }
            if self.pending < self.lowWater, dataTask.state == .suspended { dataTask.resume() }
        })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !closed else { return }
        // Close once everything sent so far has gone out.
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in self?.close() })
    }

    private func close() {
        guard !closed else { return }
        closed = true
        task?.cancel()
        session?.invalidateAndCancel()
        session = nil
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
