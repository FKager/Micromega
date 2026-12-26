import Foundation

enum UPnPError: LocalizedError {
    case badResponse
    case notARenderer
    case http(Int)
    case fault(String)

    var errorDescription: String? {
        switch self {
        case .badResponse:   return String(localized: "The amplifier sent an unexpected answer.")
        case .notARenderer:  return String(localized: "This device is not a network player.")
        case .http(let code): return String(localized: "The amplifier answered with error \(code).")
        case .fault(let text): return String(localized: "Amplifier error: \(text)")
        }
    }
}

enum TransportState: String {
    case playing = "PLAYING"
    case paused = "PAUSED_PLAYBACK"
    case stopped = "STOPPED"
    case transitioning = "TRANSITIONING"
    case noMedia = "NO_MEDIA_PRESENT"
    case unknown
}

struct TrackInfo: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    var artworkURL: URL?
    var uri = ""
    var position: Double = 0
    var duration: Double = 0
}

/// Where the app plays: the amplifier (`UPnPRenderer`) or this iPhone
/// (`PhoneRenderer`). `DeviceViewModel` drives both the same way: it polls
/// the state and position, loads an item and preloads the next one.
protocol MediaRenderer: AnyObject, Sendable {
    func volume() async throws -> Int
    func setVolume(_ value: Int) async throws
    func isMuted() async throws -> Bool
    func setMuted(_ muted: Bool) async throws
    func transportState() async throws -> TransportState
    func trackInfo() async throws -> TrackInfo
    func load(_ item: PlayItem) async throws
    func loadNext(_ item: PlayItem?) async throws
    func play() async throws
    func pause() async throws
    func stop() async throws
    func seek(to seconds: Double) async throws
}

/// Controls a UPnP/DLNA media renderer through its RenderingControl and
/// AVTransport services (SOAP over HTTP).
actor UPnPRenderer: MediaRenderer {
    let location: URL
    private(set) var friendlyName = ""
    private var controlURLs: [String: URL] = [:]   // service name -> control URL
    private let session: URLSession

    static let services = ["RenderingControl", "AVTransport", "ConnectionManager"]

    init(location: URL) {
        self.location = location
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.httpMaximumConnectionsPerHost = 2
        #if DEBUG
        if location.host == DemoAmplifier.host { config.protocolClasses = [DemoAmplifier.self] }
        #endif
        session = URLSession(configuration: config)
    }

    // MARK: - Description

    /// Reads the device description; fails if the device has no AVTransport.
    func load() async throws {
        let (data, response) = try await session.data(from: location)
        try Self.check(response)
        let description = try DeviceDescription.parse(data, base: location)
        guard description.controlURLs["AVTransport"] != nil,
              description.controlURLs["RenderingControl"] != nil else { throw UPnPError.notARenderer }
        friendlyName = description.friendlyName
        controlURLs = description.controlURLs
    }

    // MARK: - RenderingControl

    func volume() async throws -> Int {
        let r = try await call("RenderingControl", "GetVolume", ["InstanceID": "0", "Channel": "Master"])
        guard let v = r["CurrentVolume"].flatMap(Int.init) else { throw UPnPError.badResponse }
        return v
    }

    func setVolume(_ value: Int) async throws {
        _ = try await call("RenderingControl", "SetVolume",
                           ["InstanceID": "0", "Channel": "Master", "DesiredVolume": "\(value)"])
    }

    func isMuted() async throws -> Bool {
        let r = try await call("RenderingControl", "GetMute", ["InstanceID": "0", "Channel": "Master"])
        return ["1", "true"].contains(r["CurrentMute"]?.lowercased() ?? "")
    }

    func setMuted(_ muted: Bool) async throws {
        _ = try await call("RenderingControl", "SetMute",
                           ["InstanceID": "0", "Channel": "Master", "DesiredMute": muted ? "1" : "0"])
    }

    // MARK: - AVTransport

    func transportState() async throws -> TransportState {
        let r = try await call("AVTransport", "GetTransportInfo", ["InstanceID": "0"])
        return TransportState(rawValue: r["CurrentTransportState"] ?? "") ?? .unknown
    }

    func trackInfo() async throws -> TrackInfo {
        let r = try await call("AVTransport", "GetPositionInfo", ["InstanceID": "0"])
        var info = DIDL.parse(r["TrackMetaData"] ?? "")
        info.uri = r["TrackURI"] ?? ""
        info.position = Self.seconds(r["RelTime"])
        info.duration = Self.seconds(r["TrackDuration"])
        return info
    }

    func currentURI() async throws -> String {
        try await call("AVTransport", "GetMediaInfo", ["InstanceID": "0"])["CurrentURI"] ?? ""
    }

    func load(_ item: PlayItem) async throws {
        _ = try await call("AVTransport", "SetAVTransportURI",
                           ["InstanceID": "0", "CurrentURI": item.url.absoluteString,
                            "CurrentURIMetaData": DIDL.metadata(for: item)])
    }

    func loadNext(_ item: PlayItem?) async throws {
        _ = try await call("AVTransport", "SetNextAVTransportURI",
                           ["InstanceID": "0", "NextURI": item?.url.absoluteString ?? "",
                            "NextURIMetaData": item.map(DIDL.metadata(for:)) ?? ""])
    }

    func play() async throws { _ = try await call("AVTransport", "Play", ["InstanceID": "0", "Speed": "1"]) }
    func pause() async throws { _ = try await call("AVTransport", "Pause", ["InstanceID": "0"]) }
    func stop() async throws { _ = try await call("AVTransport", "Stop", ["InstanceID": "0"]) }

    /// Jumps to a position in the current song or recording.
    func seek(to seconds: Double) async throws {
        _ = try await call("AVTransport", "Seek",
                           ["InstanceID": "0", "Unit": "REL_TIME", "Target": Self.timeString(seconds)])
    }

    // MARK: - SOAP

    /// Calls a SOAP action and returns the leaf elements of the response.
    /// Argument order matters for some renderers, so they are sent sorted
    /// in the order UPnP lists them (InstanceID first).
    private func call(_ service: String, _ action: String, _ args: [String: String]) async throws -> [String: String] {
        if controlURLs.isEmpty { try await load() }
        guard let url = controlURLs[service] else { throw UPnPError.notARenderer }
        let type = "urn:schemas-upnp-org:service:\(service):1"
        let order = ["InstanceID", "Channel", "CurrentURI", "CurrentURIMetaData", "NextURI", "NextURIMetaData",
                     "DesiredVolume", "DesiredMute", "Speed", "Unit", "Target"]
        let body = args.sorted { (order.firstIndex(of: $0.key) ?? 99) < (order.firstIndex(of: $1.key) ?? 99) }
            .map { "<\($0.key)>\(XMLEscape.escape($0.value))</\($0.key)>" }.joined()
        let envelope = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>\
        <u:\(action) xmlns:u="\(type)">\(body)</u:\(action)></s:Body></s:Envelope>
        """
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(envelope.utf8)
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(type)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        let (data, response) = try await session.data(for: request)
        let values = LeafXMLParser.parse(data)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            if let description = values["errorDescription"] { throw UPnPError.fault(description) }
            throw UPnPError.http(http.statusCode)
        }
        return values
    }

    private static func check(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw UPnPError.http(http.statusCode) }
    }

    /// 3725 -> "1:02:05", the time format of UPnP.
    static func timeString(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }

    /// "0:03:25" or "00:03:25.120" -> seconds; "NOT_IMPLEMENTED" -> 0.
    static func seconds(_ text: String?) -> Double {
        guard let text else { return 0 }
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 3 else { return 0 }
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    }
}

// MARK: - XML helpers

enum XMLEscape {
    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// Collects the text of every leaf element, keyed by local name (no prefix).
/// Enough for SOAP responses, which are flat.
final class LeafXMLParser: NSObject, XMLParserDelegate {
    private var values: [String: String] = [:]
    private var text = ""
    private var hasChild = false

    static func parse(_ data: Data) -> [String: String] {
        let p = LeafXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.parse()
        return p.values
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""; hasChild = false
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let local = name.split(separator: ":").last.map(String.init) ?? name
        if !hasChild, values[local] == nil { values[local] = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        text = ""; hasChild = true
    }
}

struct DeviceDescription {
    var friendlyName = ""
    var controlURLs: [String: URL] = [:]

    static func parse(_ data: Data, base: URL) throws -> DeviceDescription {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { throw UPnPError.badResponse }
        var d = DeviceDescription(friendlyName: delegate.friendlyName)
        let urlBase = delegate.urlBase.flatMap(URL.init(string:)) ?? base
        for (type, path) in delegate.services {
            // urn:schemas-upnp-org:service:AVTransport:1 -> AVTransport
            let parts = type.split(separator: ":")
            guard parts.count >= 2, let url = URL(string: path, relativeTo: urlBase)?.absoluteURL else { continue }
            d.controlURLs[String(parts[parts.count - 2])] = url
        }
        return d
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var friendlyName = ""
        var urlBase: String?
        var services: [(String, String)] = []
        private var serviceType = ""
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) { text = "" }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "friendlyName" where friendlyName.isEmpty: friendlyName = value
            case "URLBase": urlBase = value
            case "serviceType": serviceType = value
            case "controlURL": services.append((serviceType, value))
            default: break
            }
            text = ""
        }
    }
}

/// DIDL-Lite metadata: built for SetAVTransportURI, parsed from GetPositionInfo.
enum DIDL {
    static func metadata(for item: PlayItem) -> String {
        let e = XMLEscape.escape
        var fields = "<dc:title>\(e(item.title))</dc:title>"
        if !item.artist.isEmpty {
            fields += "<upnp:artist>\(e(item.artist))</upnp:artist><dc:creator>\(e(item.artist))</dc:creator>"
        }
        if !item.album.isEmpty { fields += "<upnp:album>\(e(item.album))</upnp:album>" }
        if let art = item.artworkURL { fields += "<upnp:albumArtURI>\(e(art.absoluteString))</upnp:albumArtURI>" }
        let cls = item.isRadio ? "object.item.audioItem.audioBroadcast" : "object.item.audioItem.musicTrack"
        var resAttributes = "protocolInfo=\"http-get:*:\(item.mimeType):*\""
        if item.duration > 0 {
            let s = Int(item.duration)
            resAttributes += String(format: " duration=\"%d:%02d:%02d.000\"", s / 3600, s / 60 % 60, s % 60)
        }
        return """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" \
        xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">\
        <item id="\(e(item.id))" parentID="0" restricted="1">\(fields)<upnp:class>\(cls)</upnp:class>\
        <res \(resAttributes)>\(e(item.url.absoluteString))</res></item></DIDL-Lite>
        """
    }

    static func parse(_ xml: String) -> TrackInfo {
        guard !xml.isEmpty, xml != "NOT_IMPLEMENTED" else { return TrackInfo() }
        let v = LeafXMLParser.parse(Data(xml.utf8))
        return TrackInfo(title: v["title"] ?? "",
                         artist: v["artist"] ?? v["creator"] ?? "",
                         album: v["album"] ?? "",
                         artworkURL: v["albumArtURI"].flatMap(URL.init(string:)))
    }
}
