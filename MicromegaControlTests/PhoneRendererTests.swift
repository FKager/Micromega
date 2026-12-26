import XCTest
import AVFoundation
@testable import MicromegaControl

/// Plays a real radio stream on the phone; only with LIVE=1.
@MainActor
final class PhoneRendererLiveTests: XCTestCase {
    func testPlaysARadioStream() async throws {
        try await plays(PlayItem(id: "oe1", title: "Ö1", url: URL(string: "http://orf-live.ors-shoutcast.at/oe1-q2a")!,
                                 isRadio: true))
    }

    /// Live TV straight from HLS, without the relay.
    func testPlaysLiveTV() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1", "set LIVE=1 to reach the stream")
        try await plays(try await LiveTV.item(.dreiSat, audioDescription: false))
    }

    private func plays(_ item: PlayItem) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1", "set LIVE=1 to reach the stream")
        let phone = PhoneRenderer.shared
        var failure: String?
        phone.onFailure = { failure = $0 }
        try await phone.load(item)
        try await phone.play()
        var state = TransportState.unknown
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(500))
            state = try await phone.transportState()
            print("PHONE state", state, phone.debugDescription)
            if state == .playing { break }
        }
        XCTAssertNil(failure)
        XCTAssertEqual(state, .playing)
        let info = try await phone.trackInfo()
        XCTAssertEqual(info.uri, item.url.absoluteString)
        try await phone.stop()
        let stopped = try await phone.transportState()
        XCTAssertEqual(stopped, .stopped)
    }
}
