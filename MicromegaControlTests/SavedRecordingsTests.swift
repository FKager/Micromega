import XCTest
@testable import MicromegaControl

@MainActor
final class SavedRecordingsTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("Saved-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() -> SavedRecordings {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeUpstream.self]
        return SavedRecordings(directory: directory, configuration: config)
    }

    private let broadcast = ArchiveBroadcast(
        href: URL(string: "https://audioapi.orf.at/oe1/api/json/4.0/broadcast/1/20261224")!,
        title: "Abendjournal: Weihnachten/Rückblick", subtitle: nil,
        scheduledStartISO: "2026-12-24T18:00:00+01:00", scheduledEndISO: "2026-12-24T18:25:00+01:00",
        isOnDemand: true)

    private func items(_ count: Int) -> [PlayItem] {
        (1...count).map {
            PlayItem(id: "p\($0)", title: "Abendjournal (\($0)/\(count))", artist: "Ö1, Thu 24 Dec, 18:00",
                     url: URL(string: "https://archive.test/?channel=oe1&id=part\($0).mp3")!, duration: 600)
        }
    }

    private func waitUntilSaved(_ store: SavedRecordings) async throws {
        for _ in 0..<100 where store.isSaving(broadcast) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(store.isSaving(broadcast))
    }

    func testFileNames() {
        let name = SavedRecordings.fileName(station: .oe1, start: broadcast.start, title: broadcast.title,
                                            part: nil, of: 1, ext: "mp3", taken: [])
        XCTAssertEqual(name, "Ö1 2026-12-24 18.00 Abendjournal Weihnachten Rückblick.mp3")
        let second = SavedRecordings.fileName(station: .oe1, start: broadcast.start, title: broadcast.title,
                                              part: nil, of: 1, ext: "mp3", taken: [name])
        XCTAssertEqual(second, "Ö1 2026-12-24 18.00 Abendjournal Weihnachten Rückblick 2.mp3")
    }

    func testSavesAllPartsAndDeletes() async throws {
        let store = makeStore()
        store.save(broadcast, station: .oe1, items: items(2))
        XCTAssertTrue(store.isSaving(broadcast))
        try await waitUntilSaved(store)
        XCTAssertTrue(store.isSaved(broadcast))
        XCTAssertEqual(store.recordings.count, 2)
        for r in store.recordings {
            XCTAssertEqual(try Data(contentsOf: store.fileURL(r)), FakeUpstream.body)
        }
        // Playing the second part queues both parts, from the second.
        let second = store.recordings.first { $0.part == 1 }!
        let (queue, index) = store.playItems(for: second)
        XCTAssertEqual(queue.count, 2)
        XCTAssertEqual(index, 1)
        XCTAssertTrue(queue[0].url.isFileURL)

        // A new store reads what was saved.
        let again = makeStore()
        XCTAssertEqual(again.recordings, store.recordings)

        store.delete(second)
        XCTAssertTrue(store.recordings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(second).path))
    }

    func testForgetsFilesDeletedInFiles() async throws {
        let store = makeStore()
        store.save(broadcast, station: .oe1, items: items(1))
        try await waitUntilSaved(store)
        try FileManager.default.removeItem(at: store.fileURL(store.recordings[0]))
        store.reload()
        XCTAssertTrue(store.recordings.isEmpty)
    }

    func testFailedPartDropsTheProgram() async throws {
        let store = makeStore()
        var parts = items(2)
        parts[1].url = URL(string: "https://nowhere.invalid/x.mp3")!
        store.save(broadcast, station: .oe1, items: parts)
        for _ in 0..<200 where store.failure == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(store.failure)
        try await waitUntilSaved(store)
        XCTAssertFalse(store.isSaved(broadcast))
    }

    /// With "Save in iCloud Drive" on, new programs go to the iCloud folder.
    func testSavesToICloudWhenSet() async throws {
        let cloud = directory.appendingPathComponent("cloud")
        UserDefaults.standard.set(true, forKey: SavedRecordings.cloudKey)
        defer { UserDefaults.standard.removeObject(forKey: SavedRecordings.cloudKey) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeUpstream.self]
        let store = SavedRecordings(directory: directory, configuration: config, cloudDirectory: cloud)
        XCTAssertTrue(store.savesToCloud)
        store.save(broadcast, station: .oe1, items: items(1))
        try await waitUntilSaved(store)
        let r = try XCTUnwrap(store.recordings.first)
        XCTAssertTrue(r.isInCloud)
        XCTAssertEqual(store.fileURL(r).deletingLastPathComponent().lastPathComponent, "cloud")
        XCTAssertTrue(store.isLocal(r))
        XCTAssertEqual(try Data(contentsOf: store.fileURL(r)), FakeUpstream.body)
        store.delete(r)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(r).path))
    }

    /// Files saved on another device (and not downloaded yet) or copied in show up.
    func testListsFilesFromOtherDevices() throws {
        let cloud = directory.appendingPathComponent("cloud")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: cloud.appendingPathComponent("Ö1 2026-12-20 08.00 Morgenjournal.mp3"))
        try Data([1]).write(to: cloud.appendingPathComponent(".Ö1 2026-12-21 08.00 Morgenjournal.mp3.icloud"))
        try Data([1]).write(to: cloud.appendingPathComponent("notes.txt"))
        let store = SavedRecordings(directory: directory, configuration: .ephemeral, cloudDirectory: cloud)
        XCTAssertEqual(Set(store.recordings.map(\.title)),
                       ["Ö1 2026-12-20 08.00 Morgenjournal", "Ö1 2026-12-21 08.00 Morgenjournal"])
        XCTAssertTrue(store.recordings.allSatisfy(\.isInCloud))
        let pending = try XCTUnwrap(store.recordings.first { $0.title.contains("12-21") })
        XCTAssertFalse(store.isLocal(pending), "only a placeholder on this iPhone")
    }

    /// A saved file reaches the amplifier through the relay, with ranges.
    func testRelayServesASavedFile() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("Ö1 test.mp3")
        try FakeUpstream.body.write(to: file)
        let relay = StreamRelay(directory: directory.appendingPathComponent("relay"))
        relay.hostOverride = "127.0.0.1"
        let url = try await relay.relayURL(for: file)
        XCTAssertEqual(url.pathExtension, "mp3")
        var request = URLRequest(url: url)
        request.setValue("bytes=1000-1999", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Range"), "bytes 1000-1999/\(FakeUpstream.body.count)")
        XCTAssertEqual(data, FakeUpstream.body[1000..<2000])
        XCTAssertTrue(StreamRelay.needsRelay(file))
    }
}

/// Saves a short real Ö1 program in a background session, as the app does;
/// only with LIVE=1.
@MainActor
final class SavedRecordingsLiveTests: XCTestCase {
    func testSavesAnOe1Program() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1", "set LIVE=1 to reach the ORF archive")
        let archive = ORFArchive(station: .oe1)
        let list = try await archive.broadcasts(on: ORFArchive.availableDays()[1], now: Date())
        // A short one: the news.
        let b = try XCTUnwrap(list.filter(\.isOnDemand).min { $0.end.timeIntervalSince($0.start) < $1.end.timeIntervalSince($1.start) })
        let items = try await archive.items(for: b)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SavedLive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SavedRecordings(directory: directory,
                                    configuration: .background(withIdentifier: "live-\(UUID().uuidString)"))
        store.save(b, station: .oe1, items: items)
        for _ in 0..<1200 where store.isSaving(b) { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(store.failure)
        let saved = try XCTUnwrap(store.recordings.first)
        let size = store.size(saved)
        print("LIVE saved", saved.file, size)
        XCTAssertGreaterThan(size, 500_000)
        let head = try Data(contentsOf: store.fileURL(saved)).prefix(3)
        XCTAssertTrue(head.starts(with: Data("ID3".utf8)) || head.first == 0xFF, "an MP3 file")
    }
}
