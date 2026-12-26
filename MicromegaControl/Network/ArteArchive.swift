import Foundation

/// The sound of ARTE's programs from its mediathek.
///
/// - Day: `https://api.arte.tv/api/emac/v4/de/web/pages/TV_GUIDE/?day=yyyy-MM-dd`,
///   the programs of the day that can be watched (`availability.type` VOD);
///   `upcomingDate` is the broadcast time.
/// - Program: `https://api.arte.tv/api/player/v2/config/de/<programId>` lists
///   one HLS master per version (German "VA", original "VOA", "AUD": audio
///   description, "STA": subtitles). Some programs may only be played in
///   Germany and France (`ERROR_GEOLOCATION`): those cannot be played here.
///   The masters are CMAF (fMP4 with byte ranges), read by `HLSAudio`.
struct ArteArchive: BroadcastArchive {
    static let guide = URL(string: "https://api.arte.tv/api/emac/v4/de/web/pages/TV_GUIDE/")!
    static let player = URL(string: "https://api.arte.tv/api/player/v2/config/de/")!

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config)
    }

    func broadcasts(on day: Date, now: Date) async throws -> [ArchiveBroadcast] {
        var c = URLComponents(url: Self.guide, resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "day", value: DreiSatArchive.isoDay(day))]
        return Self.parseGuide(try await json(c.url!), now: now)
    }

    func items(for broadcast: ArchiveBroadcast, audioDescription: Bool) async throws -> [PlayItem] {
        let config = try await json(broadcast.href)
        let attributes = (config["data"] as? [String: Any])?["attributes"] as? [String: Any] ?? [:]
        if let code = (attributes["error"] as? [String: Any])?["code"] as? String {
            throw code == "ERROR_GEOLOCATION" ? ArchiveError.notInThisCountry : ArchiveError.noRecording
        }
        guard let master = Self.master(attributes, audioDescription: audioDescription) else { throw ArchiveError.noRecording }
        let sound = try await HLSAudio.audioPlaylist(master, audioDescription: audioDescription, session: session)

        var title = broadcast.title
        if sound.isAudioDescription { title += " – " + String(localized: "Audio description") }
        let metadata = attributes["metadata"] as? [String: Any]
        let images = metadata?["images"] as? [[String: Any]]
        let artwork = (images?.first?["url"] as? String).flatMap(URL.init(string:))
        let duration = ((metadata?["duration"] as? [String: Any])?["seconds"] as? Double)
            ?? broadcast.end.timeIntervalSince(broadcast.start)
        let id = broadcast.href.lastPathComponent
        return [PlayItem(id: "arte-\(id)\(sound.isAudioDescription ? "-ad" : "")", title: title,
                         artist: "ARTE, \(broadcast.start.formatted(ORFArchive.dateStyle))", url: sound.url,
                         mimeType: "audio/aac", artworkURL: artwork, duration: max(0, duration))]
    }

    private func json(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ArchiveError.badResponse
        }
        return object
    }

    // MARK: - Parsing

    /// The guide's programs that can be played now, in broadcast order.
    static func parseGuide(_ page: [String: Any], now: Date) -> [ArchiveBroadcast] {
        let zones = page["zones"] as? [[String: Any]] ?? []
        let items = zones.flatMap { ($0["content"] as? [String: Any])?["data"] as? [[String: Any]] ?? [] }
        let iso = ISO8601DateFormatter()
        var seen = Set<String>()
        var result: [ArchiveBroadcast] = []
        for item in items {
            guard let id = item["programId"] as? String, !seen.contains(id),
                  let title = item["title"] as? String,
                  let availability = item["availability"] as? [String: Any],
                  availability["type"] as? String == "VOD",
                  let startText = (availability["upcomingDate"] ?? availability["start"]) as? String,
                  let start = ORFArchive.parseDate(startText) else { continue }
            if let from = (availability["start"] as? String).flatMap(ORFArchive.parseDate), from > now { continue }
            if let until = (availability["end"] as? String).flatMap(ORFArchive.parseDate), until < now { continue }
            guard start <= now else { continue }
            seen.insert(id)
            let duration = item["duration"] as? Double ?? 0
            var name = title
            if let subtitle = item["subtitle"] as? String, !subtitle.isEmpty { name += " – " + subtitle }
            result.append(ArchiveBroadcast(
                href: player.appendingPathComponent(id), title: name,
                subtitle: (item["shortDescription"] ?? item["teaserText"]) as? String,
                scheduledStartISO: iso.string(from: start),
                scheduledEndISO: iso.string(from: start.addingTimeInterval(duration)), isOnDemand: true))
        }
        return result.sorted { $0.start < $1.start }
    }

    /// The HLS master of the version to play: with audio description ("AUD")
    /// if wanted, else German ("VA"), then the original ("VO…"), without
    /// subtitles where possible.
    static func master(_ attributes: [String: Any], audioDescription: Bool) -> URL? {
        let streams: [(code: String, url: URL)] = (attributes["streams"] as? [[String: Any]] ?? []).compactMap { s in
            guard let url = (s["url"] as? String).flatMap(URL.init(string:)) else { return nil }
            let version = (s["versions"] as? [[String: Any]])?.first
            let code = ((version?["eStat"] as? [String: Any])?["ml5"] as? String) ?? (version?["code"] as? String) ?? ""
            return (code.uppercased(), url)
        }
        func rank(_ code: String) -> Int {
            let ad = code.contains("AUD")
            var score = 0
            if ad != audioDescription { score += 100 }
            if !code.hasPrefix("VA") { score += code.hasPrefix("VOA") ? 10 : 20 }
            if code.contains("ST") { score += 1 }
            return score
        }
        return streams.min { rank($0.code) < rank($1.code) }?.url
    }
}
