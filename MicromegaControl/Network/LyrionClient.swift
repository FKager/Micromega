import Foundation

struct LibraryArtist: Identifiable, Hashable { let id: Int; let name: String }
struct LibraryAlbum: Identifiable, Hashable { let id: Int; let title: String; let artist: String; let year: Int }
/// A directory of the server's music folder.
struct LibraryFolder: Identifiable, Hashable { let id: Int; let name: String }
/// A genre; tags that differ only in invisible characters ("\u{5}Classical")
/// are one genre with several server ids.
struct LibraryGenre: Identifiable, Hashable {
    let ids: [Int]
    let name: String
    var id: String { name }
}

enum LyrionError: LocalizedError {
    case unreachable
    /// Connected, but no answer in time: Lyrion answers slowly while it scans.
    case busy
    case badResponse

    var errorDescription: String? {
        switch self {
        case .unreachable: return String(localized: "The music server does not answer.")
        case .busy: return String(localized: "The music server is busy, perhaps scanning the library. Try again in a moment.")
        case .badResponse: return String(localized: "The music server sent an unexpected answer.")
        }
    }
}

/// Reads the music library of a Lyrion Music Server (formerly Logitech Media
/// Server) through its JSON-RPC interface. Songs are streamed from the server
/// straight to the amplifier; the phone only tells the amplifier what to fetch.
actor LyrionClient {
    nonisolated let host: String
    nonisolated let port: Int
    private let session: URLSession
    private let attempts: Int

    /// Lyrion is single-threaded and answers slowly while it scans the
    /// library, so normal use waits long and retries a failed connection once.
    /// The network search passes `patient: false`: short timeout, no retry.
    init(host: String, port: Int = 9000, patient: Bool = true) {
        self.host = host
        self.port = port
        attempts = patient ? 2 : 1
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = patient ? 30 : 8
        #if DEBUG
        if host == DemoAmplifier.host { config.protocolClasses = [DemoAmplifier.self] }
        #endif
        session = URLSession(configuration: config)
    }

    /// "192.168.31.80:9000" or "nuc" -> client.
    init?(address: String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "http://", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        if let colon = trimmed.lastIndex(of: ":"), let port = Int(trimmed[trimmed.index(after: colon)...]) {
            self.init(host: String(trimmed[..<colon]), port: port)
        } else {
            self.init(host: trimmed)
        }
    }

    private var base: String { "http://\(host):\(port)" }

    // MARK: - Library

    /// Server name and song count; also used to check the address.
    func serverStatus() async throws -> (version: String, songs: Int) {
        let r = try await query(["serverstatus", "0", "0"])
        guard let version = r["version"] as? String else { throw LyrionError.badResponse }
        return (version, Self.int(r["info total songs"]))
    }

    func artists() async throws -> [LibraryArtist] {
        try await loop(["artists", "0", "5000"], key: "artists_loop").compactMap {
            guard let id = Self.optionalInt($0["id"]), let name = $0["artist"] as? String else { return nil }
            return LibraryArtist(id: id, name: name)
        }
    }

    func albums(artistID: Int? = nil, search: String? = nil) async throws -> [LibraryAlbum] {
        var params = ["albums", "0", "5000", "tags:lay", "sort:album"]
        if let artistID { params.append("artist_id:\(artistID)") }
        if let search, !search.isEmpty { params.append("search:\(search)") }
        return try await albums(params)
    }

    private func albums(_ params: [String]) async throws -> [LibraryAlbum] {
        try await loop(params, key: "albums_loop").compactMap {
            guard let id = Self.optionalInt($0["id"]) else { return nil }
            return LibraryAlbum(id: id, title: $0["album"] as? String ?? "", artist: $0["artist"] as? String ?? "",
                                year: Self.int($0["year"]))
        }
    }

    /// All genres, by name.
    func genres() async throws -> [LibraryGenre] {
        let raw: [(Int, String)] = try await loop(["genres", "0", "5000"], key: "genres_loop").compactMap {
            guard let id = Self.optionalInt($0["id"]), let name = $0["genre"] as? String else { return nil }
            return (id, name)
        }
        return Self.mergeGenres(raw)
    }

    /// Removes invisible characters from genre names and joins genres whose
    /// names are then the same.
    static func mergeGenres(_ raw: [(id: Int, name: String)]) -> [LibraryGenre] {
        var ids: [String: [Int]] = [:]
        for (id, name) in raw {
            let clean = String(String.UnicodeScalarView(name.unicodeScalars.filter {
                !CharacterSet.controlCharacters.contains($0)
            })).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            ids[clean, default: []].append(id)
        }
        return ids.map { LibraryGenre(ids: $0.value.sorted(), name: $0.key) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The albums of a genre, by title.
    func albums(genre: LibraryGenre) async throws -> [LibraryAlbum] {
        var seen = Set<Int>()
        var result: [LibraryAlbum] = []
        for id in genre.ids {
            for album in try await albums(["albums", "0", "5000", "tags:lay", "sort:album", "genre_id:\(id)"])
            where seen.insert(album.id).inserted {
                result.append(album)
            }
        }
        return result.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Up to `limit` songs of a genre, in random order.
    func shuffledTracks(genre: LibraryGenre, limit: Int = 500) async throws -> [PlayItem] {
        var songs: [PlayItem] = []
        for id in genre.ids {
            songs += try await tracks(["titles", "0", "5000", "genre_id:\(id)", "tags:altdoJ"])
        }
        return Array(songs.shuffled().prefix(limit))
    }

    /// The subfolders and songs of a directory, in the order of the file
    /// names; `nil` is the music folder itself. Playlists and other files are left out.
    func folder(id: Int?) async throws -> (folders: [LibraryFolder], songs: [PlayItem]) {
        var params = ["musicfolder", "0", "5000"]
        if let id { params.append("folder_id:\(id)") }
        var folders: [LibraryFolder] = []
        var trackIDs: [Int] = []
        for entry in try await loop(params, key: "folder_loop") {
            guard let id = Self.optionalInt(entry["id"]) else { continue }
            switch entry["type"] as? String {
            case "folder": folders.append(LibraryFolder(id: id, name: entry["filename"] as? String ?? ""))
            case "track":  trackIDs.append(id)
            default:       break
            }
        }
        guard !trackIDs.isEmpty else { return (folders, []) }
        // One request for the song details; it does not keep the order asked for.
        let ids = trackIDs.map(String.init).joined(separator: ",")
        let found = try await tracks(["titles", "0", "\(trackIDs.count)", "track_id:\(ids)", "tags:altdoJ"])
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (folders, trackIDs.compactMap { byID["lms-\($0)"] })
    }

    func tracks(albumID: Int) async throws -> [PlayItem] {
        try await tracks(["titles", "0", "1000", "album_id:\(albumID)", "sort:tracknum", "tags:altdoJ"])
    }

    func searchTracks(_ text: String) async throws -> [PlayItem] {
        try await tracks(["titles", "0", "200", "search:\(text)", "tags:altdoJ"])
    }

    private func tracks(_ params: [String]) async throws -> [PlayItem] {
        try await loop(params, key: "titles_loop").compactMap { t in
            guard let id = Self.optionalInt(t["id"]),
                  let url = Self.downloadURL(base: base, id: id, type: t["type"] as? String) else { return nil }
            let artwork = (t["artwork_track_id"] as? String).flatMap { URL(string: "\(base)/music/\($0)/cover_300x300") }
            return PlayItem(id: "lms-\(id)", title: t["title"] as? String ?? "",
                            artist: t["artist"] as? String ?? "", album: t["album"] as? String ?? "",
                            url: url, mimeType: Self.mimeType(t["type"] as? String), artworkURL: artwork,
                            duration: Self.double(t["duration"]))
        }
    }

    /// The file of a song. The M-One accepts an MP3 file but never starts it
    /// unless the address ends in ".mp3"; FLAC and AAC files play without an
    /// extension (and Lyrion refuses ".m4a" for some of them), so only MP3s get one.
    static func downloadURL(base: String, id: Int, type: String?) -> URL? {
        let ext = type?.lowercased() == "mp3" ? ".mp3" : ""
        return URL(string: "\(base)/music/\(id)/download\(ext)")
    }

    /// Lyrion's short file types -> MIME types the M-One lists in GetProtocolInfo.
    static func mimeType(_ type: String?) -> String {
        switch type?.lowercased() {
        case "flc", "flac": return "audio/flac"
        case "mp3": return "audio/mpeg"
        case "alc", "mp4", "aac", "m4a", "mp4x": return "audio/mp4"
        case "wav": return "audio/wav"
        case "aif", "aiff": return "audio/aiff"
        case "dsf": return "audio/dsf"
        case "dff": return "audio/dff"
        default: return "audio/mpeg"
        }
    }

    // MARK: - JSON-RPC

    private func loop(_ params: [String], key: String) async throws -> [[String: Any]] {
        try await query(params)[key] as? [[String: Any]] ?? []
    }

    private func query(_ params: [String]) async throws -> [String: Any] {
        guard let url = URL(string: "\(base)/jsonrpc.js") else { throw LyrionError.unreachable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "id": 1, "method": "slim.request", "params": ["", params],
        ] as [String: Any])
        let data = try await send(request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any] else { throw LyrionError.badResponse }
        return result
    }

    private func send(_ request: URLRequest) async throws -> Data {
        var attempt = 1
        while true {
            do {
                return try await session.data(for: request).0
            } catch {
                let failure = Self.failure(error)
                // A timeout already waited long; asking again only queues a second request.
                guard failure == .unreachable, attempt < attempts, !Task.isCancelled else { throw failure }
                attempt += 1
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// A timeout means the server took the request but did not answer in time.
    static func failure(_ error: Error) -> LyrionError {
        (error as? URLError)?.code == .timedOut ? .busy : .unreachable
    }

    private static func optionalInt(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let s = v as? String { return Int(s) }
        if let d = v as? Double { return Int(d) }
        return nil
    }
    private static func int(_ v: Any?) -> Int { optionalInt(v) ?? 0 }
    private static func double(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        if let s = v as? String { return Double(s) ?? 0 }
        return Double(int(v))
    }
}
