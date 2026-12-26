import XCTest
@testable import MicromegaControl

/// An HLS server: hls.test/a.m3u8 lists ten 2-second MPEG-TS segments of
/// equal size, each with frames of its own fill byte.
final class FakeHLS: URLProtocol {
    static let segmentCount = 10

    /// The ADTS sound of segment `i`: 20 frames.
    static func sound(_ i: Int) -> Data {
        let config = HLSAudio.AudioConfig(objectType: 2, frequencyIndex: 3, channels: 2)
        var d = Data()
        for _ in 0..<20 {
            d.append(contentsOf: HLSAudio.adtsHeader(config, payloadLength: 400))
            d.append(Data(repeating: UInt8(i + 1), count: 400))
        }
        return d
    }

    static var whole: Data { (0..<segmentCount).reduce(into: Data()) { $0.append(sound($1)) } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "hls.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let name = request.url!.lastPathComponent
        let body: Data
        if name == "a.m3u8" {
            var text = "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-PLAYLIST-TYPE:VOD\n"
            for i in 0..<Self.segmentCount { text += "#EXTINF:2.0,\nseg\(i).ts\n" }
            body = Data((text + "#EXT-X-ENDLIST\n").utf8)
        } else if name.hasPrefix("seg"), let i = Int(name.dropFirst(3).dropLast(3)) {
            body = HLSAudioTests.transportStream(audio: Self.sound(i))
        } else {
            body = Data()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: body.isEmpty ? 404 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": "\(body.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class TVArchiveTests: XCTestCase {

    // MARK: HLS through the relay

    private func makeRelay() -> StreamRelay {
        let relay = StreamRelay(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("TVArchiveTests-\(UUID().uuidString)"))
        relay.protocolClasses = [FakeHLS.self]
        relay.hostOverride = "127.0.0.1"
        return relay
    }

    private let playlist = URL(string: "https://hls.test/a.m3u8")!

    func testHLSGetsAnAACAddress() async throws {
        XCTAssertTrue(StreamRelay.needsRelay(URL(string: "http://cdn.test/x/index.m3u8")!))
        let relay = makeRelay()
        let url = try await relay.relayURL(for: playlist)
        XCTAssertEqual(url.scheme, "http")
        XCTAssertEqual(url.pathExtension, "aac")
    }

    func testServesTheWholeSoundAsADTS() async throws {
        let relay = makeRelay()
        let url = try await relay.relayURL(for: playlist)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: url)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "audio/aac")
        // Equal segments: the estimated length is the real one.
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Length"), "\(FakeHLS.whole.count)")
        XCTAssertEqual(data, FakeHLS.whole)
    }

    func testJumpStartsAtTheSegmentOfThatTime() async throws {
        let relay = makeRelay()
        let url = try await relay.relayURL(for: playlist)
        let offset = FakeHLS.sound(0).count * 6  // 12 s in
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(data, FakeHLS.whole.subdata(in: offset..<FakeHLS.whole.count))
    }

    /// A jump a little ahead waits for the download: the exact bytes there.
    func testShortJumpWaitsForTheDownload() async throws {
        let relay = makeRelay()
        let url = try await relay.relayURL(for: playlist)
        let offset = FakeHLS.sound(0).count * 3 + 1_000
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        let (data, _) = try await URLSession(configuration: .ephemeral).data(for: request)
        XCTAssertEqual(data, FakeHLS.whole.subdata(in: offset..<FakeHLS.whole.count))
    }

    /// A far jump starts at a segment, from the first whole frame after the position.
    func testFrameStart() {
        let sound = FakeHLS.sound(0)  // frames of 407 bytes
        XCTAssertEqual(HLSAudio.frameStart(in: sound, from: 0), 0)
        XCTAssertEqual(HLSAudio.frameStart(in: sound, from: 1), 407)
        XCTAssertEqual(HLSAudio.frameStart(in: sound, from: 1_000), 1_221)
        XCTAssertEqual(HLSAudio.frameStart(in: sound, from: sound.count - 3), sound.count)
    }

    // MARK: 3sat

    private let schedule = """
    <article class="m--teaser-epg js-teaser-article is-video cell" data-airtime-begin="2026-12-23T10:01:00+01:00" data-airtime-end="2026-12-23T10:46:00+01:00" data-duration="45 min">
      <span data-airtime-begin class="time">10:01</span>
      <h3 data-title class="a--headline level-6 ">Glaskugeln, Strohsterne &amp; Lametta</h3>
      <a href="/kultur/kulturdoku/glaskugeln-100.html">mehr</a>
      <p class="teaser-epg-text">Ein festlich geschm&uuml;ckter Christbaum</p>
    </article>
    <article class="m--teaser-epg js-teaser-article cell" data-airtime-begin="2026-12-23T11:00:00+01:00" data-airtime-end="2026-12-23T11:30:00+01:00">
      <h3 data-title class="a--headline">Nicht in der Mediathek</h3>
      <a href="/gesellschaft/x-100.html">mehr</a>
    </article>
    <article class="m--teaser-epg js-teaser-article is-video cell" data-airtime-begin="2026-12-23T09:15:00+01:00" data-airtime-end="2026-12-23T10:01:00+01:00">
      <h3 data-title class="a--headline">Früher</h3>
      <a href="https://www.3sat.de/wissen/frueher-102.html">mehr</a>
    </article>
    """

    func testScheduleKeepsMediathekProgramsInOrder() throws {
        let list = DreiSatArchive.parseSchedule(schedule)
        XCTAssertEqual(list.map(\.title), ["Früher", "Glaskugeln, Strohsterne & Lametta"])
        let b = list[1]
        XCTAssertEqual(b.href.absoluteString, "https://www.3sat.de/kultur/kulturdoku/glaskugeln-100.html")
        XCTAssertEqual(b.plainSubtitle, "Ein festlich geschmückter Christbaum")
        XCTAssertEqual(b.end.timeIntervalSince(b.start), 45 * 60)
    }

    func testPlayerSettingsOfAProgramPage() throws {
        let html = """
        <div data-zdfplayer-jsb='{
            "content": "https://api.3sat.de/content/documents/zdf/film/bach-104.json?profile=player2",
            "apiToken": "abc123",
            "isLivestream": false }'></div>
        """
        XCTAssertEqual(try DreiSatArchive.parsePlayer(html),
                       .init(content: URL(string: "https://api.3sat.de/content/documents/zdf/film/bach-104.json?profile=player2")!,
                             apiToken: "abc123"))
        XCTAssertThrowsError(try DreiSatArchive.parsePlayer("<html></html>"))
    }

    func testPicksTheHLSTrack() {
        let ptmd: [String: Any] = ["priorityList": [["formitaeten": [
            ["type": "h264_aac_mp4_http_na_na", "qualities": [["audio": ["tracks": [["class": "main", "uri": "https://x.test/a.mp4"]]]]]],
            ["type": "h264_aac_ts_http_m3u8_http", "qualities": [["audio": ["tracks": [
                ["class": "main", "uri": "https://x.test/main/master.m3u8"],
                ["class": "ad", "uri": "https://x.test/ad/master.m3u8"],
            ]]]]],
        ]]]]
        XCTAssertEqual(DreiSatArchive.hlsMaster(ptmd, audioDescription: true)?.absoluteString, "https://x.test/ad/master.m3u8")
        XCTAssertEqual(DreiSatArchive.hlsMaster(ptmd, audioDescription: false)?.absoluteString, "https://x.test/main/master.m3u8")
        XCTAssertNil(DreiSatArchive.hlsMaster([:], audioDescription: false))
    }

    func testPlainTextDecodesEntities() {
        XCTAssertEqual(ORFArchive.plainText("Gr&uuml;&szlig;e &#8211; &#x201E;Hallo&#x201C; &amp;lt;"), "Grüße – „Hallo“ &lt;")
    }

    func testStations() {
        XCTAssertTrue(ArchiveStation.dreiSat.isTV)
        XCTAssertFalse(ArchiveStation.oe1.isTV)
        XCTAssertEqual(ArchiveStation.oe1.recordingURL("x.mp3").host, "loopstream01.apa.at")
    }
}
