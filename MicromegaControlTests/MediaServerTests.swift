import XCTest
@testable import MicromegaControl

final class MediaServerTests: XCTestCase {
    /// As Twonky answers (shortened): an album folder and a song.
    private let twonky = """
    <DIDL-Lite xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" \
    xmlns:dlna="urn:schemas-dlna-org:metadata-1-0/" xmlns:pv="http://www.pv.com/pvns/" \
    xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/">\
    <container id="0$1$12$10579" parentID="0$1$12" restricted="1" childCount="13" searchable="1">\
    <dc:title>10 Jahre Club Ö1</dc:title><upnp:album>10 Jahre Club Ö1</upnp:album><dc:creator>Sampler</dc:creator>\
    <upnp:albumArtURI dlna:profileID="JPEG_TN" >http://192.168.50.124:9001/disk/art.jpg?scale=160x160</upnp:albumArtURI>\
    <upnp:artist>Sampler</upnp:artist><upnp:class>object.container.album.musicAlbum</upnp:class></container>\
    <item id="0$1$12$10579R5573132" refID="0$1$8I5573132" parentID="0$1$12$10579" restricted="1">\
    <dc:title>Sonate Für Cembalo Zu Vier Händen (Mozart)</dc:title><upnp:album>10 Jahre Club Ö1</upnp:album>\
    <upnp:originalTrackNumber>1</upnp:originalTrackNumber><dc:creator>Sampler</dc:creator>\
    <upnp:artist>Sampler</upnp:artist><pv:extension>flac</pv:extension>\
    <res duration="0:05:18" size="34132729" protocolInfo="http-get:*:audio/x-flac:*" >\
    http://192.168.50.124:9001/disk/NON-DLNA/O0$1$8I5573132.flac</res>\
    <upnp:class>object.item.audioItem.musicTrack</upnp:class></item>\
    <item id="p1" parentID="0" restricted="1"><dc:title>Beach</dc:title>\
    <res protocolInfo="http-get:*:image/jpeg:*">http://192.168.50.124:9001/p1.jpg</res>\
    <upnp:class>object.item.imageItem.photo</upnp:class></item></DIDL-Lite>
    """

    private let server = MediaServer(name: "nas-server", location: URL(string: "http://192.168.50.124:9001/d.xml")!,
                                     control: URL(string: "http://192.168.50.124:9001/TMSContentDirectory/Control")!)

    func testParsesFoldersAndSongs() throws {
        let objects = DIDLBrowse.parse(twonky)
        XCTAssertEqual(objects.count, 3)
        let album = objects[0]
        XCTAssertTrue(album.isContainer)
        XCTAssertTrue(album.isAlbum)
        XCTAssertEqual(album.id, "0$1$12$10579")
        XCTAssertEqual(album.title, "10 Jahre Club Ö1")
        XCTAssertEqual(album.artist, "Sampler")

        let song = objects[1]
        XCTAssertTrue(song.isAudio)
        XCTAssertEqual(song.trackNumber, 1)
        let item = try XCTUnwrap(song.playItem(server: server))
        XCTAssertEqual(item.title, "Sonate Für Cembalo Zu Vier Händen (Mozart)")
        XCTAssertEqual(item.artist, "Sampler")
        XCTAssertEqual(item.album, "10 Jahre Club Ö1")
        XCTAssertEqual(item.url.absoluteString, "http://192.168.50.124:9001/disk/NON-DLNA/O0$1$8I5573132.flac")
        XCTAssertEqual(item.mimeType, "audio/x-flac")
        XCTAssertEqual(item.duration, 318)
        XCTAssertFalse(item.isRadio)
        XCTAssertFalse(StreamRelay.needsRelay(item.url), "the amplifier fetches plain http itself")

        // A photo is not played.
        XCTAssertFalse(objects[2].isAudio)
        XCTAssertNil(objects[2].playItem(server: server))
    }

    /// A transcode listed first (raw PCM) gives way to the original FLAC.
    func testPrefersAFormatThatPlaysEverywhere() {
        var song = MediaObject(id: "1", title: "Song", isContainer: false, upnpClass: "object.item.audioItem.musicTrack")
        song.resources = [
            .init(url: URL(string: "http://h/1.pcm")!, mimeType: "audio/l16;rate=44100", duration: 0),
            .init(url: URL(string: "http://h/1.flac")!, mimeType: "audio/x-flac", duration: 10),
        ]
        XCTAssertEqual(song.resource?.url.lastPathComponent, "1.flac")
        song.resources = [.init(url: URL(string: "http://h/1.ogg")!, mimeType: "audio/ogg", duration: 0)]
        XCTAssertEqual(song.resource?.url.lastPathComponent, "1.ogg", "else the first sound at all")
    }

    func testHidesPhotoAndVideoFoldersAtTheTop() {
        let folder = { (title: String) in MediaObject(id: title, title: title, isContainer: true) }
        XCTAssertTrue(ContentDirectory.hidesAtTop(folder("Photos")))
        XCTAssertTrue(ContentDirectory.hidesAtTop(folder("Videos")))
        XCTAssertTrue(ContentDirectory.hidesAtTop(folder("Bilder")))
        XCTAssertFalse(ContentDirectory.hidesAtTop(folder("Music")))
    }

    func testBrowsesTheDemoServer() async throws {
        let directory = ContentDirectory(server: DemoAmplifier.mediaServer)
        let top = try await directory.browse("0")
        XCTAssertEqual(top.objects.map(\.title), ["Music", "Pictures"])
        XCTAssertEqual(top.total, 2)
        let songs = try await directory.browse("111")
        XCTAssertEqual(songs.objects.compactMap { $0.playItem(server: DemoAmplifier.mediaServer)?.title },
                       ["So What", "Freddie Freeloader", "Blue in Green"])
        XCTAssertEqual(songs.objects.first?.resource?.mimeType, "audio/x-flac")
    }

    func testReadsTheDemoServersDescription() async throws {
        let server = try await XCTUnwrapAsync(await MediaServer.load(DemoAmplifier.mediaServer.location))
        XCTAssertEqual(server.name, "Demo NAS")
        XCTAssertEqual(server.control, DemoAmplifier.mediaServer.control)
        // The amplifier's own description has no ContentDirectory: not a server.
        let amplifier = await MediaServer.load(DemoAmplifier.location)
        XCTAssertNil(amplifier)
    }

    private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }
}

/// Finds and browses the media servers of the network; only with LIVE=1.
final class MediaServerLiveTests: XCTestCase {
    func testFindsAndBrowsesServers() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1", "set LIVE=1 to search the network")
        let start = Date()
        var servers: [MediaServer] = []
        for await server in NetworkScanner.findMediaServers() {
            print("MEDIA SERVER", server.name, server.location, String(format: "%.1f s", Date().timeIntervalSince(start)))
            servers.append(server)
        }
        print("MEDIA SERVER search took", String(format: "%.1f s", Date().timeIntervalSince(start)))
        let server = try XCTUnwrap(servers.first)
        let directory = ContentDirectory(server: server)
        var objects = try await directory.browse("0").objects
        // Down the first non-photo folder until there are songs.
        for _ in 0..<6 {
            if let song = objects.first(where: \.isAudio) {
                print("MEDIA SONG", song.title, song.resource?.url.absoluteString ?? "-")
                XCTAssertNotNil(song.playItem(server: server))
                return
            }
            let folder = try XCTUnwrap(objects.first { $0.isContainer && !ContentDirectory.hidesAtTop($0) })
            print("MEDIA FOLDER", folder.title)
            objects = try await directory.browse(folder.id, count: 20).objects
        }
        XCTFail("no song found")
    }

    /// As on an iPhone without the multicast entitlement: found by probing the usual addresses.
    func testFindsServersWithoutMulticast() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE"] == "1", "set LIVE=1 to search the network")
        let start = Date()
        var names: [String] = []
        for await server in NetworkScanner.findMediaServers(multicast: false) { names.append(server.name) }
        print("MEDIA SERVER without multicast:", names, String(format: "%.1f s", Date().timeIntervalSince(start)))
        XCTAssertFalse(names.isEmpty)
    }
}
