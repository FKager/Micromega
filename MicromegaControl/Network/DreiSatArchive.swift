import Foundation

/// The sound of 3sat's programs from its mediathek (reachable from Germany,
/// Austria and Switzerland).
///
/// - Day: the schedule page `https://www.3sat.de/programm?airtimeDate=yyyy-MM-dd`;
///   programs marked `is-video` are in the mediathek and link to their page.
///   (The search API `api.3sat.de/search/documents` answers empty since 2026.)
/// - Program: the page's `data-zdfplayer-jsb` holds the content address and an
///   API token. Content → PTMD template → PTMD (ZDF's stream list) → HLS
///   master → audio track ("Audiodeskription" or "TV Ton") → MPEG-TS segments,
///   which `StreamRelay` turns into one AAC file for the amplifier.
struct DreiSatArchive: BroadcastArchive {
    static let site = URL(string: "https://www.3sat.de")!
    static let api = URL(string: "https://api.3sat.de")!
    static let station = ArchiveStation.dreiSat

    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = ["Accept-Language": "de-DE,de;q=0.9"]
        session = URLSession(configuration: config)
    }

    func broadcasts(on day: Date, now: Date) async throws -> [ArchiveBroadcast] {
        var c = URLComponents(url: Self.site.appendingPathComponent("programm"), resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "airtimeDate", value: Self.isoDay(day))]
        let html = try await text(c.url!)
        return Self.parseSchedule(html).filter { $0.start <= now }
    }

    func items(for broadcast: ArchiveBroadcast, audioDescription: Bool) async throws -> [PlayItem] {
        let player = try Self.parsePlayer(try await text(broadcast.href))
        let auth = ["Api-Auth": "Bearer \(player.apiToken)"]
        let content = try await json(player.content, headers: auth)
        guard let target = (content["mainVideoContent"] as? [String: Any])?["http://zdf.de/rels/target"] as? [String: Any],
              let template = Self.ptmdTemplate(target) else { throw ArchiveError.noRecording }
        let ptmdURL = URL(string: template.replacingOccurrences(of: "{playerId}", with: "android_native_6"),
                          relativeTo: player.content)!.absoluteURL
        let ptmd = try await json(ptmdURL, headers: auth)
        guard let master = Self.hlsMaster(ptmd, audioDescription: audioDescription) else { throw ArchiveError.noRecording }
        let sound = try await HLSAudio.audioPlaylist(master, audioDescription: audioDescription, session: session)

        var title = broadcast.title
        if sound.isAudioDescription { title += " – " + String(localized: "Audio description") }
        let layouts = (content["teaserImageRef"] as? [String: Any])?["layouts"] as? [String: String]
        let artwork = (layouts?["384x216"] ?? layouts?["768x432"]).flatMap(URL.init(string:))
        let duration = (target["duration"] as? Double) ?? broadcast.end.timeIntervalSince(broadcast.start)
        let when = broadcast.start.formatted(ORFArchive.dateStyle)
        return [PlayItem(id: "3sat-\(broadcast.href.lastPathComponent)\(sound.isAudioDescription ? "-ad" : "")",
                         title: title, artist: "3sat, \(when)", url: sound.url, mimeType: "audio/aac",
                         artworkURL: artwork, duration: max(0, duration))]
    }

    // MARK: - Network

    private func text(_ url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ArchiveError.badResponse }
        return String(decoding: data, as: UTF8.self)
    }

    private func json(_ url: URL, headers: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ArchiveError.badResponse
        }
        return object
    }

    // MARK: - Parsing

    /// The programs of a schedule page that are in the mediathek.
    static func parseSchedule(_ html: String) -> [ArchiveBroadcast] {
        var result: [ArchiveBroadcast] = []
        var seen = Set<URL>()
        for article in matches(#"<article\b[^>]*\bis-video\b.*?</article>"#, in: html) {
            guard let begin = first(#"data-airtime-begin="([^"]+)""#, in: article),
                  let end = first(#"data-airtime-end="([^"]+)""#, in: article),
                  let path = first(#"href="([^"]+\.html)""#, in: article),
                  let href = URL(string: path, relativeTo: site)?.absoluteURL,
                  let rawTitle = first(#"<h3[^>]*>(.*?)</h3>"#, in: article),
                  !seen.contains(href) else { continue }
            seen.insert(href)
            let subtitle = first(#"class="teaser-epg-text"[^>]*>(.*?)</"#, in: article)
            result.append(ArchiveBroadcast(href: href, title: ORFArchive.plainText(rawTitle), subtitle: subtitle,
                                           scheduledStartISO: begin, scheduledEndISO: end, isOnDemand: true))
        }
        return result.sorted { $0.start < $1.start }
    }

    struct Player: Equatable {
        let content: URL
        let apiToken: String
    }

    /// The player settings in a program page's `data-zdfplayer-jsb='{…}'`.
    static func parsePlayer(_ html: String) throws -> Player {
        guard let raw = first(#"data-zdfplayer-jsb='(\{.*?\})'"#, in: html),
              let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let content = (object["content"] as? String).flatMap({ URL(string: $0, relativeTo: api)?.absoluteURL }),
              let token = object["apiToken"] as? String else { throw ArchiveError.noRecording }
        return Player(content: content, apiToken: token)
    }

    static func ptmdTemplate(_ target: [String: Any]) -> String? {
        let key = "http://zdf.de/rels/streams/ptmd-template"
        let streams = (target["streams"] as? [String: Any])?["default"] as? [String: Any]
        return streams?[key] as? String ?? target[key] as? String ?? target["http://zdf.de/rels/streams/ptmd"] as? String
    }

    /// The HLS master of the PTMD: the track of class "ad" if wanted, else "main".
    /// Both usually name the same master, which lists both sounds.
    static func hlsMaster(_ ptmd: [String: Any], audioDescription: Bool) -> URL? {
        var tracks: [(cls: String, url: URL)] = []
        for priority in ptmd["priorityList"] as? [[String: Any]] ?? [] {
            for format in priority["formitaeten"] as? [[String: Any]] ?? [] {
                guard (format["type"] as? String)?.contains("m3u8") == true else { continue }
                for quality in format["qualities"] as? [[String: Any]] ?? [] {
                    let list = (quality["audio"] as? [String: Any])?["tracks"] as? [[String: Any]] ?? []
                    for track in list {
                        guard let uri = track["uri"] as? String, let url = URL(string: uri) else { continue }
                        tracks.append(((track["class"] as? String) ?? "", url))
                    }
                }
            }
        }
        let wanted = audioDescription ? "ad" : "main"
        return tracks.first { $0.cls == wanted }?.url ?? tracks.first { $0.cls == "main" }?.url ?? tracks.first?.url
    }

    /// "2026-12-03", Vienna time.
    static func isoDay(_ day: Date) -> String {
        let c = ORFArchive.calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
