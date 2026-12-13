import XCTest
@testable import MicromegaControl

final class UPnPTests: XCTestCase {

    /// Shortened copy of the real M-One description (amr.xml).
    func testParsesDeviceDescription() throws {
        let xml = """
        <?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device>
        <friendlyName>Micromega M-One</friendlyName><serviceList>
        <service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
        <SCPDURL>/upnp/rendercontrolSCPD.xml</SCPDURL><controlURL>/upnp/control/RenderingControl</controlURL></service>
        <service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <controlURL>upnp/control/AVTransport</controlURL></service>
        </serviceList></device></root>
        """
        let d = try DeviceDescription.parse(Data(xml.utf8), base: URL(string: "http://192.168.31.125:49152/amr.xml")!)
        XCTAssertEqual(d.friendlyName, "Micromega M-One")
        XCTAssertEqual(d.controlURLs["RenderingControl"]?.absoluteString, "http://192.168.31.125:49152/upnp/control/RenderingControl")
        XCTAssertEqual(d.controlURLs["AVTransport"]?.absoluteString, "http://192.168.31.125:49152/upnp/control/AVTransport")
    }

    /// Real GetVolume answer of the M-One.
    func testParsesSOAPResponse() {
        let xml = """
        <?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>
        <u:GetVolumeResponse xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1">
        <CurrentVolume>100</CurrentVolume></u:GetVolumeResponse></s:Body></s:Envelope>
        """
        XCTAssertEqual(LeafXMLParser.parse(Data(xml.utf8))["CurrentVolume"], "100")
    }

    func testParsesFault() {
        let xml = """
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><s:Fault>
        <faultcode>s:Client</faultcode><faultstring>UPnPError</faultstring><detail>
        <UPnPError xmlns="urn:schemas-upnp-org:control-1-0"><errorCode>501</errorCode>
        <errorDescription>Action Failed</errorDescription></UPnPError></detail></s:Fault></s:Body></s:Envelope>
        """
        XCTAssertEqual(LeafXMLParser.parse(Data(xml.utf8))["errorDescription"], "Action Failed")
    }

    func testMetadataRoundTrip() {
        let item = PlayItem(id: "lms-1", title: "So What & more", artist: "Miles Davis", album: "Kind of Blue",
                            url: URL(string: "http://nuc:9000/music/1/download")!, mimeType: "audio/flac", duration: 562)
        let didl = DIDL.metadata(for: item)
        XCTAssertTrue(didl.contains("protocolInfo=\"http-get:*:audio/flac:*\""))
        XCTAssertTrue(didl.contains("duration=\"0:09:22.000\""))
        XCTAssertTrue(didl.contains("So What &amp; more"))
        let parsed = DIDL.parse(didl)
        XCTAssertEqual(parsed.title, "So What & more")
        XCTAssertEqual(parsed.artist, "Miles Davis")
        XCTAssertEqual(parsed.album, "Kind of Blue")
    }

    func testTimeParsing() {
        XCTAssertEqual(UPnPRenderer.seconds("0:03:25"), 205)
        XCTAssertEqual(UPnPRenderer.seconds("01:00:00.500"), 3600.5)
        XCTAssertEqual(UPnPRenderer.seconds("NOT_IMPLEMENTED"), 0)
        XCTAssertEqual(UPnPRenderer.seconds(nil), 0)
    }

    /// The real server lists "Classical" twice, once with an invisible \u{5}.
    func testGenresWithInvisibleCharactersAreJoined() {
        let genres = LyrionClient.mergeGenres([(19, "Classical"), (26, "\u{5}Classical"), (34, "Jazz"),
                                               (20, "avantgarde"), (40, "\u{5}")])
        XCTAssertEqual(genres.map(\.name), ["avantgarde", "Classical", "Jazz"])
        XCTAssertEqual(genres[1].ids, [19, 26])
    }

    func testLyrionTypesMapToMIME() {
        XCTAssertEqual(LyrionClient.mimeType("flc"), "audio/flac")
        XCTAssertEqual(LyrionClient.mimeType("mp3"), "audio/mpeg")
        XCTAssertEqual(LyrionClient.mimeType("alc"), "audio/mp4")
    }

    func testMusicServerAddressParsing() async {
        let a = LyrionClient(address: "http://192.168.31.80:9000/")
        XCTAssertEqual(a?.host, "192.168.31.80")
        XCTAssertEqual(a?.port, 9000)
        XCTAssertEqual(LyrionClient(address: "nuc")?.port, 9000)
        XCTAssertNil(LyrionClient(address: "  "))
    }

    /// A slow (scanning) server is reported as busy, a missing one as unreachable.
    func testMusicServerFailuresAreTold() {
        XCTAssertEqual(LyrionClient.failure(URLError(.timedOut)), .busy)
        XCTAssertEqual(LyrionClient.failure(URLError(.cannotConnectToHost)), .unreachable)
        XCTAssertEqual(LyrionClient.failure(CocoaError(.fileNoSuchFile)), .unreachable)
    }

    /// The M-One starts MP3 files only when the address ends in ".mp3".
    func testMP3SongsGetAnExtension() {
        let base = "http://192.168.1.10:9000"
        XCTAssertEqual(LyrionClient.downloadURL(base: base, id: 5502, type: "mp3")?.absoluteString,
                       "http://192.168.1.10:9000/music/5502/download.mp3")
        XCTAssertEqual(LyrionClient.downloadURL(base: base, id: 3582, type: "flc")?.absoluteString,
                       "http://192.168.1.10:9000/music/3582/download")
        XCTAssertEqual(LyrionClient.downloadURL(base: base, id: 3259, type: "alc")?.absoluteString,
                       "http://192.168.1.10:9000/music/3259/download")
    }

    func testBuiltInStationsArePlainHTTP() {
        for s in RadioDirectory.builtIn {
            XCTAssertEqual(s.url.scheme, "http", s.title)
            XCTAssertTrue(s.isRadio)
        }
    }

    func testSeekTimeFormats() {
        XCTAssertEqual(UPnPRenderer.timeString(3725), "1:02:05")
        XCTAssertEqual(UPnPRenderer.timeString(-3), "0:00:00")
        XCTAssertEqual(UPnPRenderer.seconds(UPnPRenderer.timeString(5115)), 5115)
        XCTAssertEqual(DeviceViewModel.clock(725), "12:05")
        XCTAssertEqual(DeviceViewModel.clock(3725), "1:02:05")
    }
}
