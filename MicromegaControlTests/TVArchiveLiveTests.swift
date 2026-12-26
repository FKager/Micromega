import XCTest
@testable import MicromegaControl

/// Against the real 3sat, ARTE, ZDF and ORF ON mediatheks; only with LIVE=1
/// (`TEST_RUNNER_LIVE=1 xcodebuild test …`), from DE, AT or CH.
final class TVArchiveLiveTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1", "set LIVE=1 to reach the mediatheks")
    }

    func testDreiSat() async throws { try await playsYesterday(.dreiSat) }
    func testArte() async throws { try await playsYesterday(.arte) }
    func testZDF() async throws { try await playsYesterday(.zdf) }
    func testZDFinfo() async throws { try await playsYesterday(.zdfinfo) }
    func testORF2() async throws { try await playsYesterday(.orf2) }

    /// Yesterday has programs; one of them resolves and its sound comes
    /// through the relay as ADTS AAC.
    private func playsYesterday(_ station: ArchiveStation) async throws {
        let archive = station.archive
        let yesterday = ORFArchive.availableDays()[1]
        let list = try await archive.broadcasts(on: yesterday, now: Date())
        XCTAssertGreaterThan(list.count, 3, "programs of yesterday")
        print("LIVE \(station.name) programs:", list.count, list.prefix(3).map(\.title))

        // The last program that plays (some are gone, or not for this country).
        var item: PlayItem?
        for b in list.reversed() {
            do {
                item = try await archive.items(for: b, audioDescription: true).first
                break
            } catch {
                print("LIVE \(station.name) skips \(b.title): \(error.localizedDescription)")
            }
        }
        let play = try XCTUnwrap(item)
        print("LIVE \(station.name) item:", play.title, play.duration, play.url.absoluteString.prefix(120))
        XCTAssertEqual(play.url.pathExtension, "m3u8")
        XCTAssertEqual(play.mimeType, "audio/aac")

        let relay = StreamRelay(directory: FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID())"))
        relay.hostOverride = "127.0.0.1"
        let url = try await relay.relayURL(for: play.url)
        var request = URLRequest(url: url)
        request.setValue("bytes=0-299999", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        print("LIVE \(station.name) relay:", http.statusCode, http.value(forHTTPHeaderField: "Content-Range") ?? "")
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(data.count, 300_000)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xF1], "starts with an ADTS frame")
    }
}
