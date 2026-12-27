#if DEBUG
import Foundation

/// Debug-only in-process amplifier and music server, used with the `-demo`
/// launch argument for UI tests, accessibility audits and screenshots
/// without real hardware. Answers UPnP (description + SOAP) and Lyrion JSON-RPC.
final class DemoAmplifier: URLProtocol {
    static let host = "demo.invalid"
    static let location = URL(string: "http://\(host):49152/amr.xml")!
    /// A UPnP media server with one album, at the same made-up host.
    static let mediaServer = MediaServer(name: "Demo NAS", location: URL(string: "http://\(host):8200/rootDesc.xml")!,
                                         control: URL(string: "http://\(host):8200/ctl/ContentDir")!)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var volume = 30
    nonisolated(unsafe) private static var muted = false
    nonisolated(unsafe) private static var state = "STOPPED"
    nonisolated(unsafe) private static var uri = ""
    nonisolated(unsafe) private static var metadata = ""
    nonisolated(unsafe) private static var position = "0:00:10"

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let body = Self.readBody(request)
        let (type, text): (String, String)
        if url.path == "/rootDesc.xml" {
            (type, text) = ("text/xml", Self.serverDescription)
        } else if url.path.hasSuffix(".xml") {
            (type, text) = ("text/xml", Self.description)
        } else if url.path == "/ctl/ContentDir" {
            (type, text) = ("text/xml", Self.browse(body))
        } else if url.path.hasPrefix("/jsonrpc") {
            (type, text) = ("application/json", Self.lyrion(body))
        } else if url.path.contains("/api/json/") {
            (type, text) = ("application/json", Self.orfArchive(url.path))
        } else {
            let action = request.value(forHTTPHeaderField: "SOAPACTION")?
                .split(separator: "#").last?.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) ?? ""
            (type, text) = ("text/xml", Self.soap(action, body))
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": type])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func readBody(_ request: URLRequest) -> String {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static let description = """
    <?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device>\
    <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType><friendlyName>M-One Demo</friendlyName>\
    <serviceList>\
    <service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>\
    <controlURL>/upnp/control/RenderingControl</controlURL></service>\
    <service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>\
    <controlURL>/upnp/control/AVTransport</controlURL></service>\
    </serviceList></device></root>
    """

    private static func soap(_ action: String, _ body: String) -> String {
        func arg(_ name: String) -> String {
            guard let start = body.range(of: "<\(name)>"), let end = body.range(of: "</\(name)>") else { return "" }
            return String(body[start.upperBound..<end.lowerBound])
        }
        lock.lock(); defer { lock.unlock() }
        var out: [String: String] = [:]
        switch action {
        case "GetVolume": out["CurrentVolume"] = "\(volume)"
        case "SetVolume": volume = Int(arg("DesiredVolume")) ?? volume
        case "GetMute": out["CurrentMute"] = muted ? "1" : "0"
        case "SetMute": muted = arg("DesiredMute") == "1"
        case "GetTransportInfo": out["CurrentTransportState"] = state
        case "SetAVTransportURI":
            uri = arg("CurrentURI"); metadata = arg("CurrentURIMetaData"); state = "STOPPED"; position = "0:00:10"
        case "Seek": position = arg("Target")
        case "Play": if !uri.isEmpty { state = "PLAYING" }
        case "Pause": state = "PAUSED_PLAYBACK"
        case "Stop": state = "STOPPED"
        case "GetMediaInfo": out["CurrentURI"] = XMLEscape.escape(uri)
        case "GetPositionInfo":
            out["TrackURI"] = XMLEscape.escape(uri)
            out["TrackMetaData"] = metadata   // still escaped, as on the wire
            out["RelTime"] = position; out["TrackDuration"] = "0:05:00"
        default: break
        }
        let fields = out.map { "<\($0.key)>\($0.value)</\($0.key)>" }.joined()
        return "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\"><s:Body>"
            + "<u:\(action)Response>\(fields)</u:\(action)Response></s:Body></s:Envelope>"
    }

    // MARK: - Media server

    private static let serverDescription = """
    <?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0"><device>\
    <deviceType>urn:schemas-upnp-org:device:MediaServer:1</deviceType><friendlyName>Demo NAS</friendlyName>\
    <serviceList><service><serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType>\
    <controlURL>/ctl/ContentDir</controlURL></service></serviceList></device></root>
    """

    /// Music / Albums / Kind of Blue (three songs); Pictures at the top is hidden by the app.
    private static func browse(_ body: String) -> String {
        let id = LeafXMLParser.parse(Data(body.utf8))["ObjectID"] ?? "0"
        func container(_ id: String, _ title: String, _ cls: String = "object.container.storageFolder") -> String {
            "<container id=\"\(id)\" parentID=\"0\" restricted=\"1\"><dc:title>\(title)</dc:title>"
                + "<upnp:artist>Miles Davis</upnp:artist><upnp:class>\(cls)</upnp:class></container>"
        }
        let objects: [String]
        switch id {
        case "0": objects = [container("1", "Music"), container("2", "Pictures")]
        case "1": objects = [container("11", "Albums")]
        case "11": objects = [container("111", "Kind of Blue", "object.container.album.musicAlbum")]
        case "111":
            objects = ["So What", "Freddie Freeloader", "Blue in Green"].enumerated().map { i, title in
                "<item id=\"111-\(i)\" parentID=\"111\" restricted=\"1\"><dc:title>\(title)</dc:title>"
                    + "<dc:creator>Miles Davis</dc:creator><upnp:album>Kind of Blue</upnp:album>"
                    + "<upnp:originalTrackNumber>\(i + 1)</upnp:originalTrackNumber>"
                    + "<upnp:class>object.item.audioItem.musicTrack</upnp:class>"
                    + "<res protocolInfo=\"http-get:*:audio/L16;rate=44100:*\">http://\(host):8200/MediaItems/\(i).wav</res>"
                    + "<res protocolInfo=\"http-get:*:audio/x-flac:*\" duration=\"0:05:00.000\">"
                    + "http://\(host):8200/MediaItems/\(i).flac</res></item>"
            }
        default: objects = []
        }
        let didl = "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" "
            + "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">"
            + objects.joined() + "</DIDL-Lite>"
        return "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\"><s:Body>"
            + "<u:BrowseResponse xmlns:u=\"urn:schemas-upnp-org:service:ContentDirectory:1\">"
            + "<Result>\(XMLEscape.escape(didl))</Result><NumberReturned>\(objects.count)</NumberReturned>"
            + "<TotalMatches>\(objects.count)</TotalMatches><UpdateID>1</UpdateID>"
            + "</u:BrowseResponse></s:Body></s:Envelope>"
    }

    // MARK: - ORF archive

    /// Two programs that ended an hour and two hours ago, each with one recording.
    private static func orfArchive(_ path: String) -> String {
        let parts = path.split(separator: "/")
        let station = parts.first.map(String.init) ?? "oe1"
        let iso = ISO8601DateFormatter()
        iso.timeZone = ORFArchive.vienna
        let now = Date()
        func broadcast(_ n: Int, _ title: String, hoursAgo: Double) -> [String: Any] {
            let start = now.addingTimeInterval(-hoursAgo * 3600), end = start.addingTimeInterval(3000)
            return ["href": "https://audioapi.orf.at/\(station)/api/json/4.0/broadcast/\(n)/1",
                    "title": title, "subtitle": "<p>Demo &amp; Test</p>", "isOnDemand": true,
                    "scheduledStartISO": iso.string(from: start), "scheduledEndISO": iso.string(from: end),
                    "streams": [["loopStreamId": "demo_\(n).mp3", "start": start.timeIntervalSince1970 * 1000,
                                 "end": end.timeIntervalSince1970 * 1000]]]
        }
        let all = [broadcast(1, "Morgenjournal", hoursAgo: 2), broadcast(2, "Pasticcio", hoursAgo: 1)]
        let result: Any
        if path.contains("/broadcast/") {
            let n = parts.count >= 6 ? Int(parts[5]) ?? 1 : 1
            result = all[max(0, min(n - 1, all.count - 1))]
        } else {
            result = all
        }
        let data = try? JSONSerialization.data(withJSONObject: result)
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    private static func lyrion(_ body: String) -> String {
        let params = ((try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any])?["params"] as? [Any]
        let command = (params?.last as? [String]) ?? []
        let result: [String: Any]
        switch command.first {
        case "serverstatus": result = ["version": "9.1.1", "info total songs": 3]
        case "artists": result = ["artists_loop": [["id": 1, "artist": "Miles Davis"]]]
        case "genres": result = ["genres_loop": [["id": 5, "genre": "Jazz"], ["id": 6, "genre": "Classical"],
                                                 ["id": 7, "genre": "\u{5}Classical"]]]
        case "albums": result = ["albums_loop": [["id": 10, "album": "Kind of Blue", "artist": "Miles Davis", "year": 1959]]]
        case "titles":
            let titles = ["So What", "Freddie Freeloader", "Blue in Green"]
            // As the server does: not in the order the folder asked for.
            let order = command.contains { $0.hasPrefix("track_id:") } ? [2, 0, 1] : [0, 1, 2]
            result = ["titles_loop": order.map { i in
                ["id": 100 + i, "title": titles[i], "artist": "Miles Davis", "album": "Kind of Blue",
                 "duration": 300.0, "type": "flc"] as [String: Any]
            }]
        case "musicfolder":
            // Music / Miles Davis / Kind of Blue / three songs and a playlist.
            switch command.first(where: { $0.hasPrefix("folder_id:") }) {
            case nil:
                result = ["folder_loop": [["id": 20, "filename": "Miles Davis", "type": "folder"]]]
            case "folder_id:20":
                result = ["folder_loop": [["id": 21, "filename": "Kind of Blue", "type": "folder"]]]
            case "folder_id:21":
                result = ["folder_loop": (0..<3).map { ["id": 100 + $0, "filename": "0\($0 + 1).flac", "type": "track"] }
                    + [["id": 30, "filename": "Kind of Blue.m3u", "type": "playlist"]]]
            default:
                result = ["folder_loop": []]
            }
        default: result = [:]
        }
        let data = try? JSONSerialization.data(withJSONObject: ["id": 1, "result": result])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
#endif
