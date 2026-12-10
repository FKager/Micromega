import XCTest
@testable import MicromegaControl

/// Stands in for the https archive server.
final class FakeUpstream: URLProtocol {
    static let body = Data((0..<3_000_000).map { UInt8($0 % 251) })
    nonisolated(unsafe) static var lastRange: String?

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "archive.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let range = request.value(forHTTPHeaderField: "Range")
        Self.lastRange = range
        var status = 200
        var data = Self.body
        var headers = ["Content-Type": "audio/mpeg", "Accept-Ranges": "bytes"]
        if let range, let from = Int(range.dropFirst("bytes=".count).split(separator: "-").first ?? "") {
            status = 206
            data = Self.body.subdata(in: from..<Self.body.count)
            headers["Content-Range"] = "bytes \(from)-\(Self.body.count - 1)/\(Self.body.count)"
        }
        headers["Content-Length"] = "\(data.count)"
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // In pieces, the way a download arrives.
        var offset = 0
        while offset < data.count {
            let end = min(offset + 65_536, data.count)
            client?.urlProtocol(self, didLoad: data.subdata(in: offset..<end))
            offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class StreamRelayTests: XCTestCase {

    private func makeRelay() -> StreamRelay {
        let relay = StreamRelay()
        relay.protocolClasses = [FakeUpstream.self]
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

    func testPassesRangeRequestsOn() async throws {
        let relay = makeRelay()
        let url = try await relay.relayURL(for: URL(string: "https://archive.test/?id=y.mp3")!)
        var request = URLRequest(url: url)
        request.setValue("bytes=1000000-", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(FakeUpstream.lastRange, "bytes=1000000-")
        XCTAssertEqual(data, FakeUpstream.body.subdata(in: 1_000_000..<FakeUpstream.body.count))
    }

    func testUnknownAddressesAreRefused() async throws {
        let relay = makeRelay()
        let known = try await relay.relayURL(for: URL(string: "https://archive.test/?id=z.mp3")!)
        let other = URL(string: "http://127.0.0.1:\(known.port!)/r/0000.mp3")!
        let (_, response) = try await URLSession(configuration: .ephemeral).data(from: other)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 404)
    }
}
