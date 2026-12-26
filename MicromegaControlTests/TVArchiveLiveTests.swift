import XCTest
@testable import MicromegaControl

/// Against the real 3sat mediathek; only with LIVE=1
/// (`TEST_RUNNER_LIVE=1 xcodebuild test …`), from DE, AT or CH.
final class TVArchiveLiveTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1", "set LIVE=1 to reach 3sat")
    }

    func testDreiSatYesterdayPlaysThroughTheRelay() async throws {
        let archive = DreiSatArchive()
        let yesterday = ORFArchive.availableDays()[1]
        let list = try await archive.broadcasts(on: yesterday, now: Date())
        XCTAssertGreaterThan(list.count, 5, "programs of yesterday")
        print("LIVE programs:", list.count, list.prefix(3).map(\.title))

        // The first program that plays (some are gone from the mediathek).
        var item: PlayItem?
        for b in list.reversed() {
            if let found = try? await archive.items(for: b, audioDescription: true).first { item = found; break }
        }
        let play = try XCTUnwrap(item)
        print("LIVE item:", play.title, play.duration, play.url)
        XCTAssertEqual(play.url.pathExtension, "m3u8")
        XCTAssertEqual(play.mimeType, "audio/aac")

        let relay = StreamRelay(directory: FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID())"))
        relay.hostOverride = "127.0.0.1"
        let url = try await relay.relayURL(for: play.url)
        var request = URLRequest(url: url)
        request.setValue("bytes=0-299999", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        print("LIVE relay:", http.statusCode, http.value(forHTTPHeaderField: "Content-Range") ?? "")
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(data.count, 300_000)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xF1], "starts with an ADTS frame")
    }
}
