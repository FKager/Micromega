import Foundation

/// The sound of an HLS media playlist (TV archives) as one ADTS AAC file for
/// the amplifier. The segments are fetched one after another, converted
/// (`HLSAudio.adts`) and appended to a temporary file that `RelayConnection`
/// serves like any recording.
///
/// The file's length is an estimate, from the first segment's bytes per
/// second and the playlist's duration, so the amplifier can jump within it:
/// a request for byte n starts at the segment playing at n / (bytes per
/// second). ADTS frames stand alone, so starting anywhere just needs the
/// next frame header. If the real sound runs short, the file ends early;
/// if it runs long, the end is cut at the estimate.
///
/// Segments are fetched only about two minutes ahead of the amplifier:
/// unlike the radio archive's servers, HLS servers do not mind pauses.
final class HLSRelaySource: RelaySource, @unchecked Sendable {
    let playlistURL: URL
    let file: URL

    private(set) var base = 0
    private(set) var received = 0
    var end: Int { base + received }
    private(set) var total: Int?
    let contentType = "audio/aac"
    private(set) var hasResponse = false
    private(set) var finished = false
    private(set) var failed = false
    var readers = 0
    var lastUsed = Date()

    /// How far ahead of the reader segments are fetched.
    static let aheadSeconds = 120.0
    static let maxFailures = 5

    private let queue: DispatchQueue
    private let session: URLSession
    private var writer: FileHandle?
    private var playlist: HLSAudio.MediaPlaylist?
    private var initSegment: Data?
    private var bytesPerSecond = 16_000.0
    /// The next segment to fetch, and how many bytes of it a jump skips.
    private var next = 0
    private var skip = 0
    /// Counts restarts, so a segment that arrives for an old position is dropped.
    private var generation = 0
    private var inFlight = false
    private var failures = 0
    /// Where the reader is: fetching pauses when it is far enough ahead.
    private var readPosition = 0
    private var waiters: [() -> Void] = []
    private var cancelled = false

    init(playlist: URL, file: URL, queue: DispatchQueue, protocolClasses: [AnyClass]?) {
        playlistURL = playlist
        self.file = file
        self.queue = queue
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.protocolClasses = protocolClasses ?? config.protocolClasses
        session = URLSession(configuration: config)
    }

    func start() {
        dispatchPrecondition(condition: .onQueue(queue))
        FileManager.default.createFile(atPath: file.path, contents: nil)
        writer = try? FileHandle(forWritingTo: file)
        guard writer != nil else { return fail() }
        loadPlaylist()
    }

    private func loadPlaylist() {
        get(playlistURL, range: nil) { [weak self] data in
            guard let self, !self.cancelled else { return }
            guard let data, let text = String(data: data, encoding: .utf8),
                  let playlist = try? HLSAudio.mediaPlaylist(text, url: self.playlistURL),
                  !playlist.segments.isEmpty else {
                return self.retry { self.loadPlaylist() }
            }
            self.failures = 0
            self.playlist = playlist
            guard let initURL = playlist.initSegment else { return self.fetchNext() }
            self.loadInit(initURL, range: playlist.initByteRange)
        }
    }

    private func loadInit(_ url: URL, range: Range<Int>?) {
        get(url, range: range) { [weak self] data in
            guard let self, !self.cancelled else { return }
            guard let data else { return self.retry { self.loadInit(url, range: range) } }
            self.failures = 0
            self.initSegment = data
            self.fetchNext()
        }
    }

    /// Fetches, converts and appends the next segment, unless the reader is far behind.
    private func fetchNext() {
        guard !cancelled, !inFlight, !finished, !failed, let playlist else { return }
        guard next < playlist.segments.count else {
            finished = true
            hasResponse = true
            return notify()
        }
        if hasResponse, Double(end - readPosition) > bytesPerSecond * Self.aheadSeconds { return }
        let segment = playlist.segments[next]
        let generation = self.generation
        inFlight = true
        get(segment.url, range: segment.byteRange) { [weak self] data in
            guard let self, !self.cancelled, generation == self.generation else { return }
            self.inFlight = false
            guard let data else { return self.retry { self.fetchNext() } }
            guard let sound = try? HLSAudio.adts(segment: data, initSegment: self.initSegment) else {
                return self.fail()  // a format this cannot read: trying again does not help
            }
            self.failures = 0
            if !self.hasResponse {
                self.bytesPerSecond = max(1_000, Double(sound.count) / max(0.5, segment.duration))
                self.total = Int(self.bytesPerSecond * playlist.duration)
                self.hasResponse = true
            }
            var chunk = sound
            if self.skip > 0 {
                let from = HLSAudio.frameStart(in: sound, from: min(self.skip, sound.count))
                chunk = sound.subdata(in: from..<sound.count)
                self.skip = 0
            }
            do {
                try self.writer?.seekToEnd()
                try self.writer?.write(contentsOf: chunk)
            } catch {
                return self.fail()
            }
            self.received += chunk.count
            self.next += 1
            self.notify()
            self.fetchNext()
        }
    }

    private func retry(_ again: @escaping () -> Void) {
        failures += 1
        guard failures <= Self.maxFailures else { return fail() }
        queue.asyncAfter(deadline: .now() + .seconds(failures)) { [weak self] in
            guard let self, !self.cancelled else { return }
            again()
        }
    }

    func reaches(_ offset: Int) -> Bool {
        offset >= base && Double(offset) <= Double(end) + bytesPerSecond * 15
    }

    func restart(at offset: Int) {
        guard !cancelled, writer != nil, let playlist else { return }
        generation += 1
        inFlight = false
        try? writer?.truncate(atOffset: 0)
        base = offset
        received = 0
        finished = false
        failed = false
        failures = 0
        readPosition = offset
        let seconds = Double(offset) / bytesPerSecond
        let (index, start) = playlist.segment(at: seconds)
        next = index
        skip = max(0, Int((seconds - start) * bytesPerSecond))
        fetchNext()
        notify()
    }

    func wait(_ waiter: @escaping () -> Void) {
        waiters.append(waiter)
    }

    func read(at offset: Int, count: Int) -> Data? {
        readPosition = offset
        defer { fetchNext() }
        guard offset >= base, offset < end, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(offset - base))
        return try? handle.read(upToCount: min(count, end - offset))
    }

    /// Tag reads at the far end: an ADTS file has no tags, so silence (zeros) will do.
    func fetch(_ range: ClosedRange<Int>, completion: @escaping (Data?) -> Void) {
        queue.async { completion(Data(count: range.count)) }
    }

    func cancel() {
        cancelled = true
        generation += 1
        session.invalidateAndCancel()
        try? writer?.close()
        writer = nil
        try? FileManager.default.removeItem(at: file)
        notify()
    }

    private func fail() {
        RelayLog.shared.add("HLS failed at segment \(next): \(playlistURL.host ?? "")")
        failed = true
        hasResponse = true
        notify()
    }

    private func notify() {
        let waiters = self.waiters
        self.waiters = []
        waiters.forEach { $0() }
    }

    /// GETs `url` (or a part of it); the answer comes on the queue, nil if it failed.
    private func get(_ url: URL, range: Range<Int>?, completion: @escaping (Data?) -> Void) {
        var request = URLRequest(url: url)
        request.setValue("MicromegaControl/1.1", forHTTPHeaderField: "User-Agent")
        if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range") }
        session.dataTask(with: request) { [queue] data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ok = status == 200 || status == 206
            queue.async { completion(ok ? data : nil) }
        }.resume()
    }
}
