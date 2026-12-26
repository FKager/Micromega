import Foundation

/// The sound of ORF 1, ORF 2 and ORF III programs from ORF ON (Austria only).
///
/// - Day: `https://api-tvthek.orf.at/api/v4.3/schedule/yyyy-MM-dd`, all
///   channels' programs in ORF ON; one channel's are kept (`main_channel_id`).
///   Programs with DRM (`is_drm_protected`, some films and series) are left
///   out: their sound is encrypted.
/// - Program: `…/episode/<id>`, `sources.hls`: HLS masters with the sound as
///   separate tracks ("Deutsch", "Deutsch Audiodeskription (AD)"), packed AAC
///   segments. An episode without a combined source plays its segments as parts.
///
/// The API needs the public credentials of the ORF ON apps (as yt-dlp and
/// MediaDump use them).
struct ORFOnArchive: BroadcastArchive {
    static let api = URL(string: "https://api-tvthek.orf.at/api/v4.3/")!
    private static let credentials = Data("orf_on_v43:jFRsbNPFiPSxuwnLbYDfCLUN5YNZ28mt".utf8).base64EncodedString()

    /// For requests outside one channel's archive (live TV).
    static let client = ORFOnArchive(station: .orf3, channelID: 0)

    let station: ArchiveStation
    let channelID: Int
    private let session: URLSession

    init(station: ArchiveStation, channelID: Int) {
        self.station = station
        self.channelID = channelID
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config)
    }

    func broadcasts(on day: Date, now: Date) async throws -> [ArchiveBroadcast] {
        let url = Self.api.appendingPathComponent("schedule/\(DreiSatArchive.isoDay(day))")
        let list = try await json(url) as? [[String: Any]] ?? []
        return Self.parseSchedule(list, channelID: channelID, now: now)
    }

    func items(for broadcast: ArchiveBroadcast, audioDescription: Bool) async throws -> [PlayItem] {
        guard let episode = try await json(broadcast.href) as? [String: Any] else { throw ArchiveError.badResponse }
        let parts = Self.masters(episode)
        if parts.isEmpty {
            throw (episode["is_drm_protected"] as? Bool == true) ? HLSAudio.Failure.encrypted : ArchiveError.noRecording
        }
        let image = ((episode["_embedded"] as? [String: Any])?["image"] as? [String: Any])?["public_urls"] as? [String: Any]
        let artwork = ((image?["highlight_teaser"] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:))
        let when = broadcast.start.formatted(ORFArchive.dateStyle)
        var items: [PlayItem] = []
        for (i, part) in parts.enumerated() {
            let sound = try await HLSAudio.audioPlaylist(part.master, audioDescription: audioDescription, session: session)
            var title = broadcast.title
            if parts.count > 1 { title += " (\(i + 1)/\(parts.count))" }
            if sound.isAudioDescription { title += " – " + String(localized: "Audio description") }
            items.append(PlayItem(id: "orfon-\(broadcast.href.lastPathComponent)-\(i)\(sound.isAudioDescription ? "-ad" : "")",
                                  title: title, artist: "\(station.name), \(when)", url: sound.url,
                                  mimeType: "audio/aac", artworkURL: artwork, duration: part.duration))
        }
        return items
    }

    func json(_ url: URL) async throws -> Any {
        var request = URLRequest(url: url)
        request.setValue("Basic \(Self.credentials)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ArchiveError.badResponse }
        return try JSONSerialization.jsonObject(with: data)
    }

    // MARK: - Parsing

    static func parseSchedule(_ list: [[String: Any]], channelID: Int, now: Date) -> [ArchiveBroadcast] {
        let iso = ISO8601DateFormatter()
        var result: [ArchiveBroadcast] = []
        for item in list {
            guard item["main_channel_id"] as? Int == channelID,
                  item["is_drm_protected"] as? Bool != true,
                  let id = item["id"] as? Int,
                  let title = item["title"] as? String,
                  let dateText = item["date"] as? String,
                  let start = ORFArchive.parseDate(dateText), start <= now else { continue }
            let duration = item["duration_seconds"] as? Double ?? 0
            let subtitle = [item["sub_headline"] as? String, item["description"] as? String]
                .compactMap { $0 }.first { !$0.isEmpty }
            result.append(ArchiveBroadcast(
                href: api.appendingPathComponent("episode/\(id)"), title: title, subtitle: subtitle,
                scheduledStartISO: iso.string(from: start),
                scheduledEndISO: iso.string(from: start.addingTimeInterval(duration)), isOnDemand: true))
        }
        return result.sorted { $0.start < $1.start }
    }

    struct Part: Equatable {
        let master: URL
        let duration: Double
    }

    /// The episode's HLS master, or its segments' masters; none if all are DRM protected.
    static func masters(_ episode: [String: Any]) -> [Part] {
        func hls(_ object: [String: Any]) -> URL? {
            guard object["is_drm_protected"] as? Bool != true else { return nil }
            let sources = (object["sources"] as? [String: Any])?["hls"] as? [[String: Any]] ?? []
            let usable = sources.filter { $0["is_drm_protected"] as? Bool != true }
            // Every quality lists the same sound tracks: the smallest is enough.
            let pick = usable.first { $0["quality_key"] as? String == "Q4A" } ?? usable.first
            return (pick?["src"] as? String).flatMap(URL.init(string:))
        }
        let duration = { (o: [String: Any]) in (o["duration_seconds"] as? Double) ?? 0 }
        if let master = hls(episode) { return [Part(master: master, duration: duration(episode))] }
        let segments = (episode["_embedded"] as? [String: Any])?["segments"] as? [[String: Any]] ?? []
        return segments.compactMap { s in hls(s).map { Part(master: $0, duration: duration(s)) } }
    }
}
