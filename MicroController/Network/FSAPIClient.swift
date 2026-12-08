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
        case .invalidURL:        return "Invalid device URL"
        case .invalidResponse:   return "Invalid response from device"
        case .sessionExpired:    return "Session expired — reconnecting"
        case .nodeNotFound:      return "Feature not supported by this device"
        case .forbidden:         return "Access denied — check PIN"
        case .deviceBusy:        return "Device is busy"
        case .deviceError(let s): return "Device error: \(s)"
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
    var isSelectable: Bool { fields["isSelectable"].map { $0 == "1" } ?? true }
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

private class FSXMLParser: NSObject, XMLParserDelegate {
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
        case "u8", "u32", "u16", "s16", "s32":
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

final class FSAPIClient: @unchecked Sendable {
    let device: Device
    private let lock = NSLock()
    private var _sessionId: String?
    private let httpSession: URLSession

    var sessionId: String? {
        get { lock.withLock { _sessionId } }
        set { lock.withLock { _sessionId = newValue } }
    }

    init(device: Device) {
        self.device = device
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        self.httpSession = URLSession(configuration: config)
    }

    // MARK: - Session

    func createSession() async throws {
        guard var c = URLComponents(url: device.baseURL.appendingPathComponent("fsapi/CREATE_SESSION"),
                                    resolvingAgainstBaseURL: false) else { throw FSAPIError.invalidURL }
        c.queryItems = [URLQueryItem(name: "pin", value: device.pin)]
        let (data, _) = try await httpSession.data(from: c.url!)
        let r = try FSXMLParser().parse(data: data)
        if r.status == "FS_FORBIDDEN" { throw FSAPIError.forbidden }
        guard r.status == "FS_OK", let sid = r.sessionId else { throw FSAPIError.invalidResponse }
        sessionId = sid
    }

    private func ensureSession() async throws -> String {
        if let sid = sessionId { return sid }
        try await createSession()
        return sessionId!
    }

    func invalidateSession() { sessionId = nil }

    // MARK: - Public API

    func get(_ node: String) async throws -> FSValue {
        let sid = try await ensureSession()
        return try await withSessionRetry(sid: sid) { [self] s in
            let r = try await rawRequest("GET", node: node, sid: s, value: nil)
            guard let v = r.value else { throw FSAPIError.invalidResponse }
            return v
        }
    }

    func set(_ node: String, value: String) async throws {
        let sid = try await ensureSession()
        _ = try await withSessionRetry(sid: sid) { [self] s in
            try await rawRequest("SET", node: node, sid: s, value: value)
        }
    }

    func list(_ node: String, maxItems: Int = 100) async throws -> [FSListItem] {
        let sid = try await ensureSession()
        return try await withSessionRetry(sid: sid) { [self] s in
            var allItems: [FSListItem] = []
            var start = -1
            repeat {
                guard var c = URLComponents(
                    url: self.device.baseURL.appendingPathComponent("fsapi/LIST_GET_NEXT/\(node)/\(start)"),
                    resolvingAgainstBaseURL: false
                ) else { throw FSAPIError.invalidURL }
                c.queryItems = [
                    URLQueryItem(name: "pin", value: self.device.pin),
                    URLQueryItem(name: "sid", value: s),
                    URLQueryItem(name: "maxItems", value: "50")
                ]
                let (data, _) = try await self.httpSession.data(from: c.url!)
                let r = try FSXMLParser().parse(data: data)
                try self.checkStatus(r.status)
                allItems.append(contentsOf: r.listItems)
                if !r.moreItems || allItems.count >= maxItems { break }
                if let last = allItems.last { start = last.id } else { break }
            } while allItems.count < maxItems
            return allItems
        }
    }

    // MARK: - Helpers

    private func withSessionRetry<T>(sid: String, _ body: (String) async throws -> T) async throws -> T {
        do {
            return try await body(sid)
        } catch FSAPIError.sessionExpired {
            sessionId = nil
            let newSid = try await ensureSession()
            return try await body(newSid)
        }
    }

    private func rawRequest(_ command: String, node: String, sid: String, value: String?) async throws -> FSAPIResponse {
        guard var c = URLComponents(
            url: device.baseURL.appendingPathComponent("fsapi/\(command)/\(node)"),
            resolvingAgainstBaseURL: false
        ) else { throw FSAPIError.invalidURL }

        var items = [URLQueryItem(name: "pin", value: device.pin), URLQueryItem(name: "sid", value: sid)]
        if let v = value { items.append(URLQueryItem(name: "value", value: v)) }
        c.queryItems = items

        do {
            let (data, _) = try await httpSession.data(from: c.url!)
            let r = try FSXMLParser().parse(data: data)
            try checkStatus(r.status)
            return r
        } catch let e as FSAPIError { throw e }
        catch { throw FSAPIError.networkError(error) }
    }

    private func checkStatus(_ status: String) throws {
        switch status {
        case "FS_OK": return
        case "FS_TIMEOUT": sessionId = nil; throw FSAPIError.sessionExpired
        case "FS_NODE_DOES_NOT_EXIST": throw FSAPIError.nodeNotFound
        case "FS_FORBIDDEN": throw FSAPIError.forbidden
        case "FS_DEVICE_BUSY": throw FSAPIError.deviceBusy
        default: throw FSAPIError.deviceError(status)
        }
    }
}
