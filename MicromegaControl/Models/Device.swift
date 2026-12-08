import Foundation

/// A UPnP media renderer (the M-One's network module), identified by the URL
/// of its device description, e.g. http://192.168.31.125:49152/amr.xml.
struct Device: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var location: URL

    init(id: UUID = UUID(), name: String = "Micromega M-One", location: URL) {
        self.id = id
        self.name = name
        self.location = location
    }

    var host: String { location.host ?? "" }
    var address: String { host }
}

/// One playable item: a song from the music server or a radio station.
struct PlayItem: Identifiable, Hashable, Codable {
    var id: String
    var title: String
    var artist: String = ""
    var album: String = ""
    var url: URL
    var mimeType: String = "audio/mpeg"
    var artworkURL: URL? = nil
    var duration: Double = 0
    var isRadio = false

    /// What VoiceOver says for the item, e.g. "So What, Miles Davis".
    var spokenSummary: String {
        [title, artist, album].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

extension UserDefaults {
    var savedDevices: [Device] {
        get {
            guard let data = data(forKey: "savedRenderers") else { return [] }
            return (try? JSONDecoder().decode([Device].self, from: data)) ?? []
        }
        set { set(try? JSONEncoder().encode(newValue), forKey: "savedRenderers") }
    }

    var favoriteStations: [PlayItem] {
        get {
            guard let data = data(forKey: "favoriteStations") else { return [] }
            return (try? JSONDecoder().decode([PlayItem].self, from: data)) ?? []
        }
        set { set(try? JSONEncoder().encode(newValue), forKey: "favoriteStations") }
    }
}
