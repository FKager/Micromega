import Foundation

struct Device: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var pin: String

    init(id: UUID = UUID(), name: String = "Micromega M-One", host: String, port: Int = 80, pin: String = "1234") {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.pin = pin
    }

    var baseURL: URL? {
        var c = URLComponents()
        c.scheme = "http"
        c.host = host
        c.port = port
        return c.url
    }

    var address: String { port == 80 ? host : "\(host):\(port)" }
}

struct InputMode: Identifiable, Equatable {
    let id: Int
    let label: String
    let isSelectable: Bool

    var icon: String {
        let lower = label.lowercased()
        if lower.contains("bluetooth") { return "wave.3.right" }
        if lower.contains("airplay") || lower.contains("airdream") { return "airplay.audio" }
        if lower.contains("spotify") { return "music.note" }
        if lower.contains("radio") || lower == "ir" || lower.hasPrefix("internet") { return "radio" }
        if lower.contains("phono") { return "record.circle" }
        if lower.contains("dab") || lower.contains("fm") { return "antenna.radiowaves.left.and.right" }
        if lower.contains("line") || lower.contains("aux") || lower.contains("analog") { return "cable.connector" }
        if lower.contains("optical") || lower.contains("toslink") { return "fiberchannel" }
        if lower.contains("usb") { return "externaldrive" }
        if lower.contains("cd") { return "opticaldisc" }
        if lower.contains("dlna") || lower.contains("upnp") || lower.contains("server") { return "server.rack" }
        if lower.contains("tidal") || lower.contains("qobuz") { return "music.quarternote.3" }
        if lower.contains("coax") || lower.contains("digital") { return "waveform" }
        return "hifispeaker"
    }
}

extension UserDefaults {
    var savedDevices: [Device] {
        get {
            guard let data = data(forKey: "savedDevices") else { return [] }
            return (try? JSONDecoder().decode([Device].self, from: data)) ?? []
        }
        set {
            set(try? JSONEncoder().encode(newValue), forKey: "savedDevices")
        }
    }
}
