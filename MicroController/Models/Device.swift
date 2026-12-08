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

    var baseURL: URL {
        URL(string: "http://\(host):\(port)")!
    }
}

struct InputMode: Identifiable, Equatable {
    let id: Int
    let label: String
    let isSelectable: Bool

    var icon: String {
        let lower = label.lowercased()
        if lower.contains("bluetooth") { return "bluetooth" }
        if lower.contains("airplay") || lower.contains("airdream") { return "airplayvideo" }
        if lower.contains("spotify") { return "music.note" }
        if lower.contains("radio") || lower.contains("ir") { return "radio" }
        if lower.contains("dab") || lower.contains("fm") { return "antenna.radiowaves.left.and.right" }
        if lower.contains("line") || lower.contains("aux") { return "cable.connector" }
        if lower.contains("optical") || lower.contains("toslink") { return "fiberchannel" }
        if lower.contains("cd") || lower.contains("usb") { return "opticaldisc" }
        if lower.contains("dlna") || lower.contains("upnp") || lower.contains("server") { return "server.rack" }
        if lower.contains("tidal") || lower.contains("qobuz") { return "music.quarternote.3" }
        if lower.contains("coax") || lower.contains("digital") { return "waveform" }
        return "headphones"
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
