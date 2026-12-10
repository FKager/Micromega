#if DEBUG
import Foundation

/// Debug-only in-process amplifier and music server, used with the `-demo`
/// launch argument for UI tests, accessibility audits and screenshots
/// without real hardware. Answers UPnP (description + SOAP) and Lyrion JSON-RPC.
final class DemoAmplifier: URLProtocol {
    static let host = "demo.invalid"
    static let location = URL(string: "http://\(host):49152/amr.xml")!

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
        if url.path.hasSuffix(".xml") {
            (type, text) = ("text/xml", Self.description)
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

    // MARK: - Harmony

    nonisolated(unsafe) static var harmonyPresses: [String] = []

    static func harmonyPressed(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        harmonyPresses.append(name)
    }

    static var harmonyDevices: [HarmonyDevice] {
        func cmd(_ name: String, _ label: String) -> HarmonyCommand {
            HarmonyCommand(name: name, label: label, action: #"{"command":"\#(name)","type":"IRCommand","deviceId":"1"}"#)
        }
        return [
            HarmonyDevice(id: "2", label: "Fernseher", manufacturer: "Samsung", model: "TV", groups: []),
            HarmonyDevice(id: "1", label: "Micromega Verstärker", manufacturer: "Micromega", model: "M-One", groups: [
                HarmonyCommandGroup(name: "Power", commands: [cmd("PowerToggle", "Power Toggle")]),
                HarmonyCommandGroup(name: "Volume", commands: [cmd("Mute", "Mute"), cmd("VolumeDown", "Volume Down"),
                                                               cmd("VolumeUp", "Volume Up")]),
                HarmonyCommandGroup(name: "Inputs", commands: [cmd("InputUsb", "Input Usb"), cmd("InputOptical1", "Input Optical 1")]),
            ]),
        ]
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
        case "albums": result = ["albums_loop": [["id": 10, "album": "Kind of Blue", "artist": "Miles Davis", "year": 1959]]]
        case "titles":
            let titles = ["So What", "Freddie Freeloader", "Blue in Green"]
            result = ["titles_loop": titles.enumerated().map { i, t in
                ["id": 100 + i, "title": t, "artist": "Miles Davis", "album": "Kind of Blue",
                 "duration": 300.0, "type": "flc"] as [String: Any]
            }]
        default: result = [:]
        }
        let data = try? JSONSerialization.data(withJSONObject: ["id": 1, "result": result])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
#endif
