#if DEBUG
import Foundation

/// Debug-only in-process FSAPI amplifier, used with the `-demo` launch argument
/// for UI tests, accessibility audits and screenshots without real hardware.
final class DemoFSAPIProtocol: URLProtocol {
    static let host = "demo.invalid"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state: [String: Int] = [
        "netRemote.sys.power": 1, "netRemote.sys.audio.volume": 12, "netRemote.sys.audio.mute": 0,
        "netRemote.sys.mode": 2, "netRemote.sys.audio.eqPreset": 0, "netRemote.sys.sleep": 0,
        "netRemote.play.status": 2,
    ]
    private static let strings: [String: String] = [
        "netRemote.sys.info.friendlyName": "M-One Demo",
        "netRemote.sys.info.version": "Demo 1.0",
        "netRemote.play.info.name": "So What", "netRemote.play.info.artist": "Miles Davis",
        "netRemote.play.info.album": "Kind of Blue", "netRemote.play.info.text": "",
        "netRemote.play.info.graphicUri": "",
    ]
    private static let modes = ["Internet Radio", "Spotify", "AirPlay", "Bluetooth", "Optical 1",
                                "Optical 2", "Coax", "USB", "Analog 1", "Analog 2"]
    private static let eq = ["Flat", "Warm", "Bright"]

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = Self.respond(to: request.url!)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "text/xml"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func respond(to url: URL) -> String {
        let parts = url.path.split(separator: "/").map(String.init)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = query.first { $0.name == "value" }?.value
        func ok(_ inner: String = "") -> String {
            "<fsapiResponse><status>FS_OK</status>\(inner)</fsapiResponse>"
        }
        guard parts.count >= 2 else { return "<fsapiResponse><status>FS_FAIL</status></fsapiResponse>" }
        let command = parts[1], node = parts.count > 2 ? parts[2] : ""
        lock.lock(); defer { lock.unlock() }
        switch command {
        case "CREATE_SESSION":
            return ok("<sessionId>4242</sessionId>")
        case "GET":
            if let v = state[node] { return ok("<value><u32>\(v)</u32></value>") }
            if node == "netRemote.sys.caps.volumeSteps" { return ok("<value><u8>33</u8></value>") }
            if let s = strings[node] { return ok("<value><c8_array>\(s)</c8_array></value>") }
        case "SET":
            if node == "netRemote.play.control", let v = value {
                state["netRemote.play.status"] = v == "2" ? 3 : 2
                return ok()
            }
            if state[node] != nil, let v = value.flatMap(Int.init) { state[node] = v; return ok() }
        case "LIST_GET_NEXT":
            let labels = node.hasSuffix("validModes") ? modes : node.hasSuffix("eqPresets") ? eq : []
            guard !labels.isEmpty else { break }
            let items = labels.enumerated().map { i, label in
                "<item key=\"\(i)\"><field name=\"label\"><c8_array>\(label)</c8_array></field>"
                + "<field name=\"selectable\"><u8>1</u8></field></item>"
            }.joined()
            return ok(items + "<listend/>")
        default: break
        }
        return "<fsapiResponse><status>FS_NODE_DOES_NOT_EXIST</status></fsapiResponse>"
    }
}
#endif
