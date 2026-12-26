import Foundation

/// The sound of ZDF's programs, from the API of the ZDF Mediathek app.
///
/// - Token: `https://zdf-prod-futura.zdf.de/mediathekV2/token` (a Bearer token
///   for a few hours), sent as `Api-Auth` on every request.
/// - Day: `…/mediathekV2/broadcast-missed/yyyy-MM-dd` ("Sendung verpasst"),
///   the day's programs of ZDF, ZDFneo, ZDFinfo and others with a video;
///   `airtime` "23.12.2026 12:25" is Berlin time. `geoLocation` tells where a
///   program may be played: "none" everywhere, "dach" in DE, AT and CH,
///   "de" in Germany only. Programs not for the phone's region are left out.
/// - Program: the teaser's document → `streamApiUrlAndroid` (PTMD) → HLS master
///   (MPEG-TS, sound tracks "TV Ton" and "Audiodeskription"), as for 3sat.
struct ZDFArchive: BroadcastArchive {
    static let api = URL(string: "https://zdf-prod-futura.zdf.de/mediathekV2/")!

    /// The channel's name in the list: "ZDF".
    let channel: String
    private let session: URLSession

    init(channel: String) {
        self.channel = channel
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        session = URLSession(configuration: config)
    }

    func broadcasts(on day: Date, now: Date) async throws -> [ArchiveBroadcast] {
        let page = try await json(Self.api.appendingPathComponent("broadcast-missed/\(DreiSatArchive.isoDay(day))"))
        return Self.parseMissed(page, channel: channel, region: Locale.current.region?.identifier, now: now)
    }

    func items(for broadcast: ArchiveBroadcast, audioDescription: Bool) async throws -> [PlayItem] {
        let document = try await json(broadcast.href)["document"] as? [String: Any] ?? [:]
        let ptmdText = (document["streamApiUrlAndroid"] as? String)
            ?? ((document["streams"] as? [[String: Any]])?.first?["streamApiUrlAndroid"] as? String)
        guard let ptmdURL = ptmdText.flatMap(URL.init(string:)) else { throw ArchiveError.noRecording }
        let ptmd = try await json(ptmdURL)
        guard let master = DreiSatArchive.hlsMaster(ptmd, audioDescription: audioDescription) else { throw ArchiveError.noRecording }
        let sound = try await HLSAudio.audioPlaylist(master, audioDescription: audioDescription, session: session)

        var title = broadcast.title
        if sound.isAudioDescription { title += " – " + String(localized: "Audio description") }
        let pictures = document["teaserBild"] as? [String: [String: Any]]
        let artwork = (pictures?["384"]?["url"] ?? pictures?["768"]?["url"]).flatMap { $0 as? String }.flatMap(URL.init(string:))
        let duration = (document["length"] as? Double) ?? broadcast.end.timeIntervalSince(broadcast.start)
        return [PlayItem(id: "zdf-\(broadcast.href.lastPathComponent)\(sound.isAudioDescription ? "-ad" : "")",
                         title: title, artist: "\(channel), \(broadcast.start.formatted(ORFArchive.dateStyle))",
                         url: sound.url, mimeType: "audio/aac", artworkURL: artwork, duration: max(0, duration))]
    }

    // MARK: - Network

    /// The app token, kept until shortly before it expires.
    private actor TokenStore {
        static let shared = TokenStore()
        private var token: (value: String, expires: Date)?

        func token(session: URLSession) async throws -> String {
            if let token, token.expires > Date().addingTimeInterval(60) { return token.value }
            let (data, response) = try await session.data(from: ZDFArchive.api.appendingPathComponent("token"))
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let value = object["token"] as? String else { throw ArchiveError.badResponse }
            let type = object["type"] as? String ?? "Bearer"
            let expires = (object["expires"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date().addingTimeInterval(3600)
            token = ("\(type) \(value)", expires)
            return "\(type) \(value)"
        }
    }

    private func json(_ url: URL) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.setValue(try await TokenStore.shared.token(session: session), forHTTPHeaderField: "Api-Auth")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ArchiveError.badResponse
        }
        return object
    }

    // MARK: - Parsing

    /// The channel's programs of a "Sendung verpasst" page that may be played
    /// in `region` (e.g. "AT"), in broadcast order.
    static func parseMissed(_ page: [String: Any], channel: String, region: String?, now: Date) -> [ArchiveBroadcast] {
        let teasers = (page["broadcastCluster"] as? [[String: Any]] ?? []).flatMap { $0["teaser"] as? [[String: Any]] ?? [] }
        let iso = ISO8601DateFormatter()
        var seen = Set<String>()
        var result: [ArchiveBroadcast] = []
        for t in teasers {
            guard t["channel"] as? String == channel, t["type"] as? String == "video", t["hasVideo"] as? Bool != false,
                  let id = t["id"] as? String, !seen.contains(id),
                  let url = (t["url"] as? String).flatMap(URL.init(string:)),
                  let start = (t["airtime"] as? String).flatMap(parseAirtime), start <= now,
                  mayPlay(geo: t["geoLocation"] as? String, region: region) else { continue }
            seen.insert(id)
            // "headline" is a series or just a category ("Filme"): the title alone reads best.
            let title = (t["titel"] as? String) ?? (t["headline"] as? String) ?? ""
            let length = t["length"] as? Double ?? 0
            result.append(ArchiveBroadcast(href: url, title: title, subtitle: t["beschreibung"] as? String,
                                           scheduledStartISO: iso.string(from: start),
                                           scheduledEndISO: iso.string(from: start.addingTimeInterval(length)),
                                           isOnDemand: true))
        }
        return result.sorted { $0.start < $1.start }
    }

    /// "none": everywhere; "dach": Germany, Austria and Switzerland; "de": Germany.
    static func mayPlay(geo: String?, region: String?) -> Bool {
        switch geo?.lowercased() {
        case "de": return region == "DE"
        case "dach": return ["DE", "AT", "CH"].contains(region ?? "")
        default: return true
        }
    }

    /// "23.12.2026 12:25", Berlin (= Vienna) time.
    static func parseAirtime(_ text: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = ORFArchive.vienna
        f.dateFormat = "dd.MM.yyyy HH:mm"
        return f.date(from: text)
    }
}
