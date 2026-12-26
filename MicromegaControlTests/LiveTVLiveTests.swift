import XCTest
@testable import MicromegaControl

/// Against the real live streams of 3sat and ORF III; only with LIVE=1, from AT.
final class LiveTVLiveTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1", "set LIVE=1 to reach the live streams")
    }

    func testDreiSatLive() async throws { try await streams(.dreiSat) }
    func testORF3Live() async throws { try await streams(.orf3) }

    /// The live sound comes through the relay as an endless ADTS stream that keeps growing.
    private func streams(_ channel: LiveChannel) async throws {
        let now = await LiveTV.nowShowing(channel)
        print("LIVE \(channel.name) now:", now ?? "-")
        XCTAssertNotNil(now)
        let item = try await LiveTV.item(channel, audioDescription: false)
        print("LIVE \(channel.name) item:", item.title, item.url.absoluteString.prefix(140))
        XCTAssertTrue(StreamRelay.isLiveHLS(item.url))
        XCTAssertTrue(item.isRadio)

        let relay = StreamRelay(directory: FileManager.default.temporaryDirectory.appendingPathComponent("LiveTV-\(UUID())"))
        relay.hostOverride = "127.0.0.1"
        let url = try await relay.relayURL(for: item.url)
        XCTAssertEqual(url.pathExtension, "aac")

        // Read for about 14 seconds: more than the first segments, so the playlist was read again.
        let (bytes, response) = try await URLSession(configuration: .ephemeral).bytes(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertNil((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Length"))
        var data = Data()
        let started = Date()
        for try await byte in bytes {
            data.append(byte)
            if Date().timeIntervalSince(started) > 14 { break }
        }
        print("LIVE \(channel.name) bytes in 14 s:", data.count)
        XCTAssertEqual(data.first, 0xFF, "starts with an ADTS frame")
        XCTAssertEqual(data[1] & 0xF0, 0xF0)
        XCTAssertGreaterThan(data.count, 200_000, "several segments")
        // Frames all the way: walk the ADTS headers.
        var i = 0, frames = 0
        while i + 7 <= data.count {
            XCTAssertEqual(data[i], 0xFF, "frame \(frames) at \(i)")
            guard data[i] == 0xFF else { break }
            let length = (Int(data[i + 3] & 0x03) << 11) | (Int(data[i + 4]) << 3) | (Int(data[i + 5]) >> 5)
            guard length > 7 else { XCTFail("bad frame length"); break }
            i += length
            frames += 1
        }
        print("LIVE \(channel.name) frames:", frames)
    }
}
