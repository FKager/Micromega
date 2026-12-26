import XCTest
@testable import MicromegaControl

/// Stands in for the https archive server.
final class FakeUpstream: URLProtocol {
    static let body = Data((0..<3_000_000).map { UInt8($0 % 251) })
    /// Range headers of the requests to slow.test, in order.
    nonisolated(unsafe) static var ranges: [String?] = []
    private var stopped = false

    /// archive.test answers at once; slow.test takes about two seconds, so
    /// a request can get ahead of the download.
    override class func canInit(with request: URLRequest) -> Bool {
        ["archive.test", "slow.test"].contains(request.url?.host)
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { stopped = true }

    override func startLoading() {
        let range = request.value(forHTTPHeaderField: "Range")
        let slow = request.url?.host == "slow.test"
        if slow { Self.ranges.append(range) }
        var status = 200
        var data = Self.body
        var headers = ["Content-Type": "audio/mpeg", "Accept-Ranges": "bytes"]
        if let range {
            let parts = range.dropFirst("bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
            let from = Int(parts[0])!
            let to = Int(parts[1]).map { $0 + 1 } ?? Self.body.count
            status = 206
            data = Self.body.subdata(in: from..<to)
            headers["Content-Range"] = "bytes \(from)-\(to - 1)/\(Self.body.count)"
        }
        headers["Content-Length"] = "\(data.count)"
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // In pieces, the way a download arrives.
        guard slow else {
            var offset = 0
            while offset < data.count {
                let end = min(offset + 65_536, data.count)
                client?.urlProtocol(self, didLoad: data.subdata(in: offset..<end))
                offset = end
            }
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        send(data, from: 0)
    }

    private func send(_ data: Data, from offset: Int) {
        guard !stopped else { return }
        guard offset < data.count else { client?.urlProtocolDidFinishLoading(self); return }
        let end = min(offset + 65_536, data.count)
        client?.urlProtocol(self, didLoad: data.subdata(in: offset..<end))
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(40)) { self.send(data, from: end) }
    }
}

/// An archive server that breaks off its first answer after a megabyte,
/// the way loopstream drops a connection.
final class FlakyUpstream: URLProtocol {
    nonisolated(unsafe) static var requests: [String?] = []

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "flaky.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let range = request.value(forHTTPHeaderField: "Range")
        Self.requests.append(range)
        let body = FakeUpstream.body
        let from = range.flatMap { Int($0.dropFirst("bytes=".count).split(separator: "-").first ?? "") } ?? 0
        var headers = ["Content-Type": "audio/mpeg", "Content-Length": "\(body.count - from)"]
        if range != nil { headers["Content-Range"] = "bytes \(from)-\(body.count - 1)/\(body.count)" }
        let response = HTTPURLResponse(url: request.url!, statusCode: range == nil ? 200 : 206,
                                       httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if Self.requests.count == 1 {
            client?.urlProtocol(self, didLoad: body.subdata(in: 0..<1_000_000))
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        } else {
            client?.urlProtocol(self, didLoad: body.subdata(in: from..<body.count))
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

final class StreamRelayTests: XCTestCase {

    private func makeRelay() -> StreamRelay {
        let relay = StreamRelay(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("StreamRelayTests-\(UUID().uuidString)"))
        relay.protocolClasses = [FakeUpstream.self, FlakyUpstream.self]
        relay.hostOverride = "127.0.0.1"
        return relay
    }

    func testParsesRequestHead() {
        let raw = "GET /r/abc.mp3 HTTP/1.1\r\nHost: 192.168.1.2:5000\r\nRange: bytes=100-\r\n\r\n"
        XCTAssertEqual(RelayRequest.parse(Data(raw.utf8)),
                       RelayRequest(method: "GET", path: "/r/abc.mp3",
                                    headers: ["host": "192.168.1.2:5000", "range": "bytes=100-"]))
        XCTAssertNil(RelayRequest.parse(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)))
    }

    func testOnlyHttpsGoesThroughTheRelay() async throws {
        let relay = makeRelay()
        let radio = PlayItem(id: "a", title: "Ö1", url: URL(string: "http://orf-live.ors-shoutcast.at/oe1-q2a")!, isRadio: true)
        let archive = PlayItem(id: "b", title: "Journal", url: URL(string: "https://archive.test/?id=x.mp3")!)
        let prepared = try await relay.prepare([radio, archive])
        XCTAssertEqual(prepared[0].url, radio.url)
        XCTAssertEqual(prepared[1].url.scheme, "http")
        XCTAssertEqual(prepared[1].url.host, "127.0.0.1")
        XCTAssertEqual(prepared[1].url.pathExtension, "mp3")
        // The same recording keeps its address.
        let again = try await relay.relayURL(for: archive.url)
        XCTAssertEqual(again, prepared[1].url)
    }

    func testPassesTheWholeRecordingOn() async throws {
        let relay = makeRelay()
        let url = try await relay.relayURL(for: URL(string: "https://archive.test/?channel=oe1&id=x.mp3")!)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: url)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "audio/mpeg")
        XCTAssertEqual(data.count, FakeUpstream.body.count)
        XCTAssertEqual(data, FakeUpstream.body)
    }

    func testServesRangeRequests() async throws {
        let relay = makeRelay()
        let url = try await relay.relayURL(for: URL(string: "https://archive.test/?id=y.mp3")!)
        var request = URLRequest(url: url)
        request.setValue("bytes=1000000-", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Range"),
                       "bytes 1000000-\(FakeUpstream.body.count - 1)/\(FakeUpstream.body.count)")
        XCTAssertEqual(data, FakeUpstream.body.subdata(in: 1_000_000..<FakeUpstream.body.count))
    }

    func testServesAClosedRange() async throws {
        let relay = makeRelay()
        let url = try await relay.relayURL(for: URL(string: "https://archive.test/?id=w.mp3")!)
        var request = URLRequest(url: url)
        request.setValue("bytes=10-19", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(data, FakeUpstream.body.subdata(in: 10..<20))
    }

    /// The archive server drops connections; the download resumes where it stopped.
    func testResumesABrokenDownload() async throws {
        FlakyUpstream.requests = []
        let relay = makeRelay()
        let url = try await relay.relayURL(for: URL(string: "https://flaky.test/?id=f.mp3")!)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, FakeUpstream.body)
        XCTAssertEqual(FlakyUpstream.requests, [nil, "bytes=1000000-"])
    }

    /// A jump far past the download starts it again there instead of waiting.
    func testJumpAheadDownloadsFromThere() async throws {
        FakeUpstream.ranges = []
        let relay = makeRelay()
        relay.lookahead = 100_000
        let url = try await relay.relayURL(for: URL(string: "https://slow.test/?id=s.mp3")!)
        var request = URLRequest(url: url)
        request.setValue("bytes=2000000-", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(data, FakeUpstream.body.subdata(in: 2_000_000..<FakeUpstream.body.count))
        XCTAssertEqual(FakeUpstream.ranges, [nil, "bytes=2000000-"])
    }

    /// A few bytes far from the download (tags at the end) come straight from
    /// the server; the download goes on.
    func testSmallReadFarAwayIsFetchedDirectly() async throws {
        FakeUpstream.ranges = []
        let relay = makeRelay()
        relay.lookahead = 100_000
        let url = try await relay.relayURL(for: URL(string: "https://slow.test/?id=t.mp3")!)
        var request = URLRequest(url: url)
        request.setValue("bytes=2999872-2999999", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(data, FakeUpstream.body.subdata(in: 2_999_872..<3_000_000))
        XCTAssertEqual(FakeUpstream.ranges, [nil, "bytes=2999872-2999999"])
    }

    /// After a pause the app asks for the relay address as it is now.
    func testCurrentAddressOfARelayURL() async throws {
        let relay = makeRelay()
        let url = try await relay.relayURL(for: URL(string: "https://archive.test/?id=c.mp3")!)
        XCTAssertTrue(relay.serves(url))
        let current = try await relay.currentURL(for: url)
        XCTAssertEqual(current, url)
        // An address on an old port (listener restarted) gets the current port.
        var old = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        old.port = 1
        let moved = try await relay.currentURL(for: old.url!)
        XCTAssertEqual(moved, url)
        // Addresses the relay does not know.
        let unknown = URL(string: "http://127.0.0.1:\(url.port!)/r/0000.mp3")!
        XCTAssertFalse(relay.serves(unknown))
        let none = try await relay.currentURL(for: unknown)
        XCTAssertNil(none)
        XCTAssertFalse(relay.serves(URL(string: "http://orf-live.ors-shoutcast.at/oe1-q2a")!))
    }

    func testLogsRequests() async throws {
        RelayLog.shared.clear()
        let relay = makeRelay()
        let url = try await relay.relayURL(for: URL(string: "https://archive.test/?id=l.mp3")!)
        var request = URLRequest(url: url)
        request.setValue("bytes=10-19", forHTTPHeaderField: "Range")
        _ = try await URLSession(configuration: .ephemeral).data(for: request)
        try await Task.sleep(for: .milliseconds(200))
        let log = RelayLog.shared.text
        XCTAssertTrue(log.contains("range=bytes=10-19"), log)
        XCTAssertTrue(log.contains("answers 206 from 10"), log)
        XCTAssertTrue(log.contains("closed at 20"), log)
    }

    func testUnknownAddressesAreRefused() async throws {
        let relay = makeRelay()
        let known = try await relay.relayURL(for: URL(string: "https://archive.test/?id=z.mp3")!)
        let other = URL(string: "http://127.0.0.1:\(known.port!)/r/0000.mp3")!
        let (_, response) = try await URLSession(configuration: .ephemeral).data(from: other)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404)
    }
}
