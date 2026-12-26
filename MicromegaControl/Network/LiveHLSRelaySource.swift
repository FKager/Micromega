import Foundation

/// The sound of a live HLS stream (live TV) as an endless ADTS AAC stream
/// for the amplifier, like internet radio: no length, no jumping.
///
/// The media playlist is read again about every half segment; each new
/// segment is fetched, converted (`HLSAudio.adts`) and appended. The sound
/// is kept in memory and trimmed behind the reader, so hours of listening
/// need no space. It starts a few segments behind the live edge, so the
/// amplifier can fill its buffer at once.
///
/// Every new connection gets a new source (`StreamRelay`), which starts at
/// the live edge again: after a stop, live TV goes on where it is now.
final class LiveHLSRelaySource: RelaySource, @unchecked Sendable {
    let playlistURL: URL

    private(set) var base = 0
    private var buffer = Data()
    var received: Int { buffer.count }
    var end: Int { base + buffer.count }
    let total: Int? = nil
    let contentType = "audio/aac"
    private(set) var hasResponse = false
    private(set) var finished = false
    private(set) var failed = false
    var readers = 0
    var lastUsed = Date()

    /// Segments behind the live edge to start with.
    static let startSegments = 3
    static let maxFailures = 6
    /// Sound kept behind the reader, in bytes.
    static let keep = 1_000_000
    /// Polls with nobody reading before the source stops by itself.
    static let idlePolls = 20

    private let queue: DispatchQueue
    private let session: URLSession
    private var initSegment: Data?
    private var initURL: URL?
    /// Media sequence number of the next segment to fetch; nil before the first playlist.
    private var next: Int?
    private var pendingSegments: [HLSAudio.MediaPlaylist.Segment] = []
    private var targetDuration = 6.0
    private var failures = 0
    private var idle = 0
    private var readPosition = 0
    private var waiters: [() -> Void] = []
    private var cancelled = false

    init(playlist: URL, queue: DispatchQueue, protocolClasses: [AnyClass]?) {
        playlistURL = playlist
        self.queue = queue
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.protocolClasses = protocolClasses ?? config.protocolClasses
        session = URLSession(configuration: config)
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        RelayLog.shared.add("live: \(playlistURL.host ?? "")")
        loadPlaylist()
    }

    private func loadPlaylist() {
        guard !cancelled, !failed else { return }
        if hasResponse, readers == 0 {
            idle += 1
            if idle > Self.idlePolls {
                RelayLog.shared.add("live: nobody listens, stopping")
                return cancel()
            }
        } else {
            idle = 0
        }
        get(playlistURL) { [weak self] data in
            guard let self, !self.cancelled else { return }
            guard let data, let text = String(data: data, encoding: .utf8),
                  let playlist = try? HLSAudio.mediaPlaylist(text, url: self.playlistURL) else {
                return self.retry { self.loadPlaylist() }
            }
            self.targetDuration = max(1, playlist.targetDuration)
            self.take(playlist)
            if let url = playlist.initSegment, url != self.initURL {
                self.get(url, range: playlist.initByteRange) { [weak self] data in
                    guard let self, !self.cancelled else { return }
                    guard let data else { return self.retry { self.loadPlaylist() } }
                    self.initURL = url
                    self.initSegment = data
                    self.fetchNext()
                }
            } else {
                self.fetchNext()
            }
        }
    }

    /// Queues the playlist's segments not fetched yet.
    private func take(_ playlist: HLSAudio.MediaPlaylist) {
        let first = playlist.mediaSequence
        let count = playlist.segments.count
        if next == nil {
            next = first + max(0, count - Self.startSegments)
        }
        // Fallen behind the playlist (a long stall): go on with the oldest it still has.
        if let n = next, n < first {
            next = first
            pendingSegments = []
        }
        guard let n = next else { return }
        let fresh = playlist.segments.enumerated().filter { first + $0.offset >= n + pendingSegments.count }
        pendingSegments.append(contentsOf: fresh.map(\.element))
        if playlist.isComplete, fresh.isEmpty, pendingSegments.isEmpty {
            finished = true
            hasResponse = true
            notify()
        }
    }

    private var inFlight = false

    private func fetchNext() {
        guard !cancelled, !inFlight, !finished, !failed else { return }
        guard let segment = pendingSegments.first else {
            // All fetched: read the playlist again in about half a segment.
            queue.asyncAfter(deadline: .now() + targetDuration / 2) { [weak self] in self?.loadPlaylist() }
            return
        }
        inFlight = true
        get(segment.url, range: segment.byteRange) { [weak self] data in
            guard let self, !self.cancelled else { return }
            self.inFlight = false
            guard let data else { return self.retry { self.fetchNext() } }
            guard let sound = try? HLSAudio.adts(segment: data, initSegment: self.initSegment) else {
                RelayLog.shared.add("live: cannot read the sound")
                return self.fail()
            }
            self.failures = 0
            self.pendingSegments.removeFirst()
            self.next = (self.next ?? 0) + 1
            self.buffer.append(sound)
            self.hasResponse = true
            self.trim()
            self.notify()
            self.fetchNext()
        }
    }

    /// Drops sound well behind the reader.
    private func trim() {
        let behind = readPosition - base - Self.keep
        guard behind > Self.keep else { return }
        buffer.removeSubrange(0..<behind)
        base += behind
    }

    private func retry(_ again: @escaping () -> Void) {
        failures += 1
        guard failures <= Self.maxFailures else { return fail() }
        queue.asyncAfter(deadline: .now() + .seconds(min(failures, 3))) { [weak self] in
            guard let self, !self.cancelled else { return }
            again()
        }
    }

    /// Any position at or after the start of what is kept: a reader ahead
    /// just waits, one behind (a reconnect) goes on at the live edge.
    func reaches(_ offset: Int) -> Bool { offset >= base && offset <= end }

    /// The amplifier asked for a position the stream does not have: the
    /// sound goes on from there, at the live edge.
    func restart(at offset: Int) {
        buffer = Data()
        base = offset
        readPosition = offset
        notify()
    }

    func wait(_ waiter: @escaping () -> Void) { waiters.append(waiter) }

    func read(at offset: Int, count: Int) -> Data? {
        readPosition = offset
        guard offset >= base, offset < end else { return nil }
        let from = offset - base
        return buffer.subdata(in: from..<min(buffer.count, from + count))
    }

    /// A stream has no tags: silence (zeros) will do.
    func fetch(_ range: ClosedRange<Int>, completion: @escaping (Data?) -> Void) {
        queue.async { completion(Data(count: range.count)) }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        session.invalidateAndCancel()
        buffer = Data()
        finished = true
        hasResponse = true
        notify()
    }

    private func fail() {
        RelayLog.shared.add("live failed: \(playlistURL.host ?? "")")
        failed = true
        hasResponse = true
        notify()
    }

    private func notify() {
        let waiters = self.waiters
        self.waiters = []
        waiters.forEach { $0() }
    }

    private func get(_ url: URL, range: Range<Int>? = nil, completion: @escaping (Data?) -> Void) {
        var request = URLRequest(url: url)
        request.setValue("MicromegaControl/1.1", forHTTPHeaderField: "User-Agent")
        if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
        session.dataTask(with: request) { [queue] data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            queue.async { completion(status == 200 || status == 206 ? data : nil) }
        }.resume()
    }
}
