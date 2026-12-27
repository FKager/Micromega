import Foundation

/// A UPnP/DLNA media server on the network (Twonky, MiniDLNA, Plex, a NAS,
/// a FRITZ!Box …): browsed through its ContentDirectory service.
struct MediaServer: Codable, Hashable, Identifiable {
    var name: String
    /// The device description.
    var location: URL
    /// The ContentDirectory's control address.
    var control: URL
    /// Added by hand: kept even when it does not answer for a while.
    var manual = false

    var id: String { control.absoluteString }

    /// Reads a device description; nil unless it has a ContentDirectory.
    static func load(_ location: URL, session: URLSession = MediaServer.session, manual: Bool = false) async -> MediaServer? {
        guard let (data, response) = try? await session.data(from: location),
              (response as? HTTPURLResponse)?.statusCode ?? 200 == 200,
              let description = try? DeviceDescription.parse(data, base: location),
              let control = description.controlURLs["ContentDirectory"] else { return nil }
        let name = description.friendlyName.isEmpty ? location.host ?? "" : description.friendlyName
        return MediaServer(name: name, location: location, control: control, manual: manual)
    }

    /// For servers known or typed in: a NAS may take a moment to wake up.
    static let session = makeSession(timeout: 5)
    /// For probing every address of the network: most have nothing there.
    static let probeSession = makeSession(timeout: 1.2)

    private static func makeSession(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.httpMaximumConnectionsPerHost = 12
        #if DEBUG
        config.protocolClasses = [DemoAmplifier.self] + (config.protocolClasses ?? [])
        #endif
        return URLSession(configuration: config)
    }

    /// Where common servers keep their description (port, path), for servers
    /// that do not answer a search sent to their own address.
    static let knownDescriptions: [(Int, String)] = [
        (9000, "/TMSDeviceDescription.xml"),   // Twonky
        (9001, "/TMSDeviceDescription.xml"),
        (8200, "/rootDesc.xml"),               // MiniDLNA / ReadyMedia
        (32469, "/DeviceDescription.xml"),     // Plex
        (49000, "/MediaServerDevDesc.xml"),    // FRITZ!Box
        (50001, "/desc/device.xml"),           // Synology Media Server
        (49152, "/description.xml"),           // Gerbera, MediaTomb
        (49494, "/description.xml"),
        (5001, "/description/fetch"),          // Universal Media Server
    ]
}

/// Something in a media server's directory: a folder (container) or a song (item).
struct MediaObject: Identifiable, Hashable {
    struct Resource: Hashable {
        var url: URL
        var mimeType: String
        var duration: Double
    }

    var id: String
    var title: String
    var isContainer: Bool
    /// "object.container.album.musicAlbum", "object.item.audioItem.musicTrack" …
    var upnpClass = ""
    var artist = ""
    var album = ""
    var artworkURL: URL?
    var trackNumber: Int?
    var resources: [Resource] = []

    var isAlbum: Bool { upnpClass.hasPrefix("object.container.album") }

    /// A song or other sound: playable.
    var isAudio: Bool {
        guard !isContainer, resource != nil else { return false }
        return upnpClass.hasPrefix("object.item.audioItem") || !upnpClass.hasPrefix("object.item.")
            || upnpClass == "object.item"
    }

    /// Formats both the amplifier and the iPhone play.
    static let playable: Set<String> = [
        "audio/flac", "audio/x-flac", "audio/mpeg", "audio/mp3", "audio/mp4", "audio/x-m4a", "audio/m4a",
        "audio/aac", "audio/x-aac", "audio/aacp", "audio/wav", "audio/x-wav", "audio/wave", "audio/aiff", "audio/x-aiff",
    ]

    /// The sound to play: the first one in a format that plays everywhere
    /// (servers list the original first), else the first sound at all.
    var resource: Resource? {
        let audio = resources.filter { $0.mimeType.hasPrefix("audio/") }
        return audio.first { Self.playable.contains($0.mimeType) } ?? audio.first
    }

    func playItem(server: MediaServer) -> PlayItem? {
        guard isAudio, let res = resource else { return nil }
        return PlayItem(id: "upnp-\(server.id)-\(id)", title: title, artist: artist, album: album, url: res.url,
                        mimeType: res.mimeType, artworkURL: artworkURL, duration: res.duration,
                        isRadio: upnpClass.contains("audioBroadcast"))
    }
}

enum MediaServerError: LocalizedError {
    case badAnswer

    var errorDescription: String? { String(localized: "The media server sent an unexpected answer.") }
}

/// Browses a media server's ContentDirectory.
actor ContentDirectory {
    let server: MediaServer
    private let session: URLSession

    init(server: MediaServer) {
        self.server = server
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        #if DEBUG
        if server.control.host == DemoAmplifier.host { config.protocolClasses = [DemoAmplifier.self] }
        #endif
        session = URLSession(configuration: config)
    }

    /// One page of what `objectID` holds ("0" is the top), and how many it holds in all.
    func browse(_ objectID: String, start: Int = 0, count: Int = 500) async throws -> (objects: [MediaObject], total: Int) {
        let values = try await SOAP.call(session: session, url: server.control,
                                         serviceType: "urn:schemas-upnp-org:service:ContentDirectory:1",
                                         action: "Browse",
                                         args: [("ObjectID", objectID), ("BrowseFlag", "BrowseDirectChildren"),
                                                ("Filter", "*"), ("StartingIndex", "\(start)"),
                                                ("RequestedCount", "\(count)"), ("SortCriteria", "")])
        guard let result = values["Result"] else { throw MediaServerError.badAnswer }
        let objects = DIDLBrowse.parse(result)
        let total = values["TotalMatches"].flatMap(Int.init) ?? 0
        return (objects, max(total, start + objects.count))
    }

    /// Folders at the top that hold no music.
    static let nonAudioFolders: Set<String> = [
        "photos", "photo", "pictures", "picture", "images", "image", "bilder", "fotos",
        "videos", "video", "movies", "filme", "film",
    ]

    static func hidesAtTop(_ object: MediaObject) -> Bool {
        object.isContainer && nonAudioFolders.contains(object.title.lowercased())
            || object.upnpClass.hasPrefix("object.container.album.photoAlbum")
            || object.upnpClass.hasPrefix("object.item.imageItem") || object.upnpClass.hasPrefix("object.item.videoItem")
    }
}

/// A SOAP call: the leaf elements of the answer, by name. Arguments go in
/// the order given; some devices insist on the order UPnP lists them in.
enum SOAP {
    static func call(session: URLSession, url: URL, serviceType: String, action: String,
                     args: [(String, String)]) async throws -> [String: String] {
        let body = args.map { "<\($0.0)>\(XMLEscape.escape($0.1))</\($0.0)>" }.joined()
        let envelope = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>\
        <u:\(action) xmlns:u="\(serviceType)">\(body)</u:\(action)></s:Body></s:Envelope>
        """
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(envelope.utf8)
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(serviceType)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        let (data, response) = try await session.data(for: request)
        let values = LeafXMLParser.parse(data)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            if let description = values["errorDescription"] { throw UPnPError.fault(description) }
            throw UPnPError.http(http.statusCode)
        }
        return values
    }
}

/// Reads the DIDL-Lite of a Browse answer: containers and items.
final class DIDLBrowse: NSObject, XMLParserDelegate {
    private var objects: [MediaObject] = []
    private var current: MediaObject?
    private var text = ""
    private var resAttributes: [String: String] = [:]

    static func parse(_ xml: String) -> [MediaObject] {
        let delegate = DIDLBrowse()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = delegate
        parser.parse()
        return delegate.objects
    }

    private static func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch Self.local(name) {
        case "container", "item":
            current = MediaObject(id: attributes["id"] ?? "", title: "", isContainer: Self.local(name) == "container")
        case "res":
            resAttributes = attributes
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        switch Self.local(name) {
        case "container", "item":
            if let current, !current.id.isEmpty { objects.append(current) }
            current = nil
        case "title": current?.title = value
        case "class": current?.upnpClass = value
        case "artist" where current?.artist.isEmpty == true: current?.artist = value
        case "creator" where current?.artist.isEmpty == true: current?.artist = value
        case "album": current?.album = value
        case "albumArtURI" where current?.artworkURL == nil: current?.artworkURL = URL(string: value)
        case "originalTrackNumber": current?.trackNumber = Int(value)
        case "res":
            // protocolInfo "http-get:*:audio/x-flac:*": the third field is the format.
            let info = (resAttributes["protocolInfo"] ?? "").split(separator: ":", omittingEmptySubsequences: false)
            let mime = info.count > 2 ? info[2].lowercased() : ""
            if let url = URL(string: value), url.scheme?.hasPrefix("http") == true {
                current?.resources.append(.init(url: url, mimeType: mime,
                                                duration: UPnPRenderer.seconds(resAttributes["duration"])))
            }
        default: break
        }
    }
}

/// The media servers on the network, found by searching and by hand. Shows
/// the servers of the last search at once and searches again in the background.
@MainActor
final class MediaServerDirectory: ObservableObject {
    static let shared = MediaServerDirectory()
    private static let key = "mediaServers"

    @Published private(set) var servers: [MediaServer] = []
    @Published private(set) var isSearching = false
    private var searched = false

    init() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "demo") {
            servers = [DemoAmplifier.mediaServer]
            searched = true
            return
        }
        #endif
        servers = (UserDefaults.standard.data(forKey: Self.key))
            .flatMap { try? JSONDecoder().decode([MediaServer].self, from: $0) } ?? []
    }

    /// Searches once per launch; `again` searches anyway.
    func search(again: Bool = false) {
        guard !isSearching, again || !searched else { return }
        searched = true
        isSearching = true
        let known = servers
        Task {
            var found: [MediaServer] = []
            // Known servers first: fast, and they show as soon as they answer.
            await withTaskGroup(of: MediaServer?.self) { group in
                for server in known { group.addTask { await MediaServer.load(server.location, manual: server.manual) } }
                for await server in group { if let server { found.append(server); self.merge(server) } }
            }
            // Gone: not found again (servers added by hand stay).
            let answering = Set(found.map(\.id))
            servers.removeAll { !$0.manual && !answering.contains($0.id) }
            for await server in NetworkScanner.findMediaServers() { merge(server) }
            isSearching = false
            store()
        }
    }

    /// Adds a server typed in by hand: an address with or without port, or a description URL.
    func add(address: String) async -> MediaServer? {
        let text = address.trimmingCharacters(in: .whitespaces)
        var candidates: [URL] = []
        if text.lowercased().hasPrefix("http"), let url = URL(string: text), url.path.count > 1 {
            candidates = [url]
        } else {
            let hostPart = text.replacingOccurrences(of: "http://", with: "").split(separator: "/").first.map(String.init) ?? text
            let pieces = hostPart.split(separator: ":")
            guard let host = pieces.first.map(String.init), !host.isEmpty else { return nil }
            let port = pieces.count > 1 ? Int(pieces[1]) : nil
            candidates = MediaServer.knownDescriptions.compactMap { known in
                guard port == nil || port == known.0 else { return nil }
                return URL(string: "http://\(host):\(known.0)\(known.1)")
            }
            if let port {
                candidates += ["/description.xml", "/rootDesc.xml", "/DeviceDescription.xml", "/TMSDeviceDescription.xml"]
                    .compactMap { URL(string: "http://\(host):\(port)\($0)") }
            }
        }
        let found = await withTaskGroup(of: MediaServer?.self) { group -> MediaServer? in
            for url in candidates { group.addTask { await MediaServer.load(url, manual: true) } }
            for await server in group { if let server { group.cancelAll(); return server } }
            return nil
        }
        if let found { merge(found); store() }
        return found
    }

    func remove(_ server: MediaServer) {
        servers.removeAll { $0.id == server.id }
        store()
    }

    private func merge(_ server: MediaServer) {
        if let i = servers.firstIndex(where: { $0.id == server.id }) {
            var updated = server
            updated.manual = server.manual || servers[i].manual
            servers[i] = updated
        } else {
            servers.append(server)
        }
        servers.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func store() {
        UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: Self.key)
    }
}
