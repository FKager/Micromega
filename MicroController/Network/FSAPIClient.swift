import Foundation

// MARK: - Errors

enum FSAPIError: Error, LocalizedError {
    case invalidURL
    case invalidResponse
    case sessionExpired
    case nodeNotFound
    case forbidden
    case deviceBusy
    case deviceError(String)
    case networkError(Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL:        return String(localized: "Invalid device address")
        case .invalidResponse:   return String(localized: "Unexpected response from the amplifier")
        case .sessionExpired:    return String(localized: "Session expired, reconnecting")
        case .nodeNotFound:      return String(localized: "This amplifier doesn't support this function")
        case .forbidden:         return String(localized: "Access denied. Check the PIN.")
        case .deviceBusy:        return String(localized: "The amplifier is busy")
        case .deviceError(let s): return String(localized: "Amplifier error: \(s)")
        case .networkError(let e): return e.localizedDescription
        }
    }
}

// MARK: - API Data Models

struct FSAPIResponse {
    var status: String = ""
    var sessionId: String?
    var value: FSValue?
    var listItems: [FSListItem] = []
    var moreItems: Bool = false
}

enum FSValue {
    case integer(Int)
    case string(String)

    var int: Int? {
        if case .integer(let v) = self { return v }
        return nil
    }
    var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }
}

struct FSListItem: Identifiable {
    let id: Int
    var fields: [String: String]
    var label: String { fields["label"] ?? "Unknown" }
    var isSelectable: Bool { (fields["selectable"] ?? fields["isSelectable"]).map { $0 == "1" } ?? true }
}

// MARK: - API Nodes

enum FSNode {
    static let power            = "netRemote.sys.power"
    static let volume           = "netRemote.sys.audio.volume"
    static let volumeSteps      = "netRemote.sys.caps.volumeSteps"
    static let mute             = "netRemote.sys.audio.mute"
    static let mode             = "netRemote.sys.mode"
    static let validModes       = "netRemote.sys.caps.validModes"
    static let friendlyName     = "netRemote.sys.info.friendlyName"
    static let version          = "netRemote.sys.info.version"
    static let radioId          = "netRemote.sys.info.radioId"
    static let playInfoName     = "netRemote.play.info.name"
    static let playInfoText     = "netRemote.play.info.text"
    static let playInfoArtist   = "netRemote.play.info.artist"
    static let playInfoAlbum    = "netRemote.play.info.album"
    static let playInfoGraphic  = "netRemote.play.info.graphicUri"
    static let playStatus       = "netRemote.play.status"
    static let playControl      = "netRemote.play.control"
    static let eqPreset         = "netRemote.sys.audio.eqPreset"
    static let eqPresets        = "netRemote.sys.caps.eqPresets"
    static let sleep            = "netRemote.sys.sleep"
    static let balance          = "netRemote.sys.audio.balance"
    static let navPresets       = "netRemote.nav.presets"
    static let navSelectPreset  = "netRemote.nav.action.selectPreset"
}

// MARK: - XML Parser

final class FSXMLParser: NSObject, XMLParserDelegate {
    var response = FSAPIResponse()
    private var stack: [String] = []
    private var text = ""
    private var currentListItem: FSListItem?
    private var currentFieldName = ""
    private var inValue = false

    func parse(data: Data) throws -> FSAPIResponse {
        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse() else { throw FSAPIError.invalidResponse }
        return response
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        stack.append(name)
        text = ""
        if name == "value" { inValue = true }
        if name == "item", let key = attributes["key"].flatMap(Int.init) {
            currentListItem = FSListItem(id: key, fields: [:])
        }
        if name == "field" { currentFieldName = attributes["name"] ?? "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                qualifiedName: String?) {
        stack.removeLast()
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)

        switch name {
        case "status":
            response.status = t
        case "sessionId":
            response.sessionId = t
        case "u8", "u16", "u32", "s8", "s16", "s32", "e8":
            if inValue { response.value = .integer(Int(t) ?? 0) }
            else if currentListItem != nil, !currentFieldName.isEmpty {
                currentListItem?.fields[currentFieldName] = t
            }
        case "c8_array":
            if inValue { response.value = .string(t) }
            else if currentListItem != nil, !currentFieldName.isEmpty {
                currentListItem?.fields[currentFieldName] = t
            }
        case "value":
            inValue = false
        case "item":
            if let item = currentListItem { response.listItems.append(item); currentListItem = nil }
        case "field":
            currentFieldName = ""
        case "moreItems":
            response.moreItems = t.lowercased() == "true"
        default:
            break
        }
        text = ""
    }
}

// MARK: - Client

/// Talks to one FSAPI device. An actor so that session creation is coalesced:
/// Frontier devices allow only one session at a time, and every CREATE_SESSION
/// invalidates the previous one, so concurrent callers must share a single sid.
actor FSAPIClient {
    let device: Device
    private var sessionId: String?
    private var sessionTask: Task<String, Error>?
    private let httpSession: URLSession

    init(device: Device) {
        self.device = device
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 12
        // The embedded web server handles requests poorly in parallel.
        config.httpMaximumConnectionsPerHost = 2
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        #if DEBUG
        if device.host == DemoFSAPIProtocol.host { config.protocolClasses = [DemoFSAPIProtocol.self] }
        #endif
        self.httpSession = URLSession(configuration: config)
    }

    // MARK: - Session

    @discardableResult
    func createSession() async throws -> String {
        sessionId = nil
        if let t = sessionTask { return try await t.value }
        let task = Task { [device, httpSession] () throws -> String in
            let url = try Self.makeURL(device: device, path: "fsapi/CREATE_SESSION",
                                       query: [URLQueryItem(name: "pin", value: device.pin)])
            let data: Data, resp: URLResponse
            do { (data, resp) = try await httpSession.data(from: url) }
            catch { throw FSAPIError.networkError(error) }
            if (resp as? HTTPURLResponse)?.statusCode == 403 { throw FSAPIError.forbidden }
            let r = try FSXMLParser().parse(data: data)
            if r.status == "FS_FORBIDDEN" { throw FSAPIError.forbidden }
            guard r.status == "FS_OK", let sid = r.sessionId, !sid.isEmpty else { throw FSAPIError.invalidResponse }
            return sid
        }
        sessionTask = task
        defer { sessionTask = nil }
        let sid = try await task.value
        sessionId = sid
        return sid
    }

    private func ensureSession() async throws -> String {
        if let sid = sessionId { return sid }
        if let t = sessionTask { return try await t.value }
        return try await createSession()
    }

    func invalidateSession() {
        sessionId = nil
        sessionTask?.cancel()
        sessionTask = nil
    }

    // MARK: - Public API

    func get(_ node: String) async throws -> FSValue {
        try await withSessionRetry { sid in
            let r = try await self.request("fsapi/GET/\(node)", sid: sid)
            guard let v = r.value else { throw FSAPIError.invalidResponse }
            return v
        }
    }

    func set(_ node: String, value: String) async throws {
        _ = try await withSessionRetry { sid in
            try await self.request("fsapi/SET/\(node)", sid: sid, extra: [URLQueryItem(name: "value", value: value)])
        }
    }

    func list(_ node: String, maxItems: Int = 100) async throws -> [FSListItem] {
        try await withSessionRetry { sid in
            var all: [FSListItem] = []
            var start = -1
            while all.count < maxItems {
                let r = try await self.request("fsapi/LIST_GET_NEXT/\(node)/\(start)", sid: sid,
                                               extra: [URLQueryItem(name: "maxItems", value: "50")])
                all.append(contentsOf: r.listItems)
                guard r.moreItems, let last = r.listItems.last else { break }
                start = last.id
            }
            return all
        }
    }

    /// Unauthenticated-session probe (pin only), used by discovery so that
    /// scanning does not kick other controllers off the device.
    static func probeFriendlyName(host: String, port: Int, pin: String, timeout: TimeInterval = 2) async -> String? {
        let d = Device(host: host, port: port, pin: pin)
        guard let url = try? makeURL(device: d, path: "fsapi/GET/\(FSNode.friendlyName)",
                                     query: [URLQueryItem(name: "pin", value: pin)]) else { return nil }
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let r = try? FSXMLParser().parse(data: data) else { return nil }
        if r.status == "FS_OK" { return r.value?.string ?? "" }
        // Device speaks FSAPI but the PIN is wrong — still report it.
        if r.status == "FS_FORBIDDEN" || r.status.hasPrefix("FS_") { return "" }
        return nil
    }

    // MARK: - Helpers

    private func withSessionRetry<T>(_ body: (String) async throws -> T) async throws -> T {
        let sid = try await ensureSession()
        do {
            return try await body(sid)
        } catch FSAPIError.sessionExpired {
            // Only recreate if nobody else already did.
            if sessionId == sid || sessionId == nil {
                try await createSession()
            }
            return try await body(try await ensureSession())
        }
    }

    private func request(_ path: String, sid: String, extra: [URLQueryItem] = []) async throws -> FSAPIResponse {
        let url = try Self.makeURL(device: device, path: path,
                                   query: [URLQueryItem(name: "pin", value: device.pin),
                                           URLQueryItem(name: "sid", value: sid)] + extra)
        let data: Data, resp: URLResponse
        do { (data, resp) = try await httpSession.data(from: url) }
        catch { throw FSAPIError.networkError(error) }

        let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
        guard let r = try? FSXMLParser().parse(data: data), !r.status.isEmpty else {
            // An unknown/expired sid is answered with a bare HTTP 404.
            if code == 404 { throw FSAPIError.sessionExpired }
            if code == 403 { throw FSAPIError.forbidden }
            throw FSAPIError.invalidResponse
        }
        try Self.checkStatus(r.status)
        return r
    }

    private static func makeURL(device: Device, path: String, query: [URLQueryItem]) throws -> URL {
        var c = URLComponents()
        c.scheme = "http"
        c.host = device.host
        c.port = device.port
        c.path = "/" + path
        c.queryItems = query
        guard let url = c.url else { throw FSAPIError.invalidURL }
        return url
    }

    private static func checkStatus(_ status: String) throws {
        switch status {
        case "FS_OK", "FS_LIST_END": return
        case "FS_TIMEOUT", "FS_INVALID_SESSION": throw FSAPIError.sessionExpired
        case "FS_NODE_DOES_NOT_EXIST", "FS_NODE_BLOCKED": throw FSAPIError.nodeNotFound
        case "FS_FORBIDDEN": throw FSAPIError.forbidden
        case "FS_DEVICE_BUSY": throw FSAPIError.deviceBusy
        default: throw FSAPIError.deviceError(status)
        }
    }
}
