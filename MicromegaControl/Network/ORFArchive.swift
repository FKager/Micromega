import Foundation

/// A station whose past programs can be played again: ORF radio stations
/// ("Sendungen nachhören") and the sound of TV channels ("Fernsehen nachhören").
struct ArchiveStation: Identifiable, Hashable {
    enum Source: Hashable {
        /// Host and channel of the station's recordings. Regional stations have
        /// their own host, not the shared loopstream01 of Ö1, Ö3 and FM4.
        case orfRadio(loopstreamHost: String, channel: String)
        /// 3sat's mediathek (`DreiSatArchive`).
        case dreiSat
        /// ARTE's mediathek (`ArteArchive`).
        case arte
        /// A channel of the ZDF Mediathek (`ZDFArchive`), by its name there.
        case zdf(channel: String)
        /// One channel of ORF ON (`ORFOnArchive`), by its `main_channel_id`.
        case orfOn(channelID: Int)
    }

    /// Station key in the ORF audio API ("oe1", "stm"), or the TV channel.
    let id: String
    let name: String
    let source: Source

    static let oe1 = ArchiveStation(id: "oe1", name: "Ö1",
                                    source: .orfRadio(loopstreamHost: "loopstream01.apa.at", channel: "oe1"))
    static let steiermark = ArchiveStation(id: "stm", name: "Radio Steiermark",
                                           source: .orfRadio(loopstreamHost: "loopstreamoe2st.apa.at", channel: "oe2st"))
    static let dreiSat = ArchiveStation(id: "3sat", name: "3sat", source: .dreiSat)
    static let arte = ArchiveStation(id: "arte", name: "ARTE", source: .arte)
    static let zdf = ArchiveStation(id: "zdf", name: "ZDF", source: .zdf(channel: "ZDF"))
    static let zdfneo = ArchiveStation(id: "zdfneo", name: "ZDFneo", source: .zdf(channel: "ZDFneo"))
    static let zdfinfo = ArchiveStation(id: "zdfinfo", name: "ZDFinfo", source: .zdf(channel: "ZDFinfo"))
    static let orf1 = ArchiveStation(id: "orf1", name: "ORF 1", source: .orfOn(channelID: 1180))
    static let orf2 = ArchiveStation(id: "orf2", name: "ORF 2", source: .orfOn(channelID: 1181))
    static let orf3 = ArchiveStation(id: "orf3", name: "ORF III", source: .orfOn(channelID: 3026625))
    static let radio = [oe1, steiermark]
    static let tv = [dreiSat, arte, zdf, zdfneo, zdfinfo, orf1, orf2, orf3]

    var isTV: Bool { if case .orfRadio = source { false } else { true } }

    /// Where its programs come from.
    var archive: any BroadcastArchive {
        switch source {
        case .orfRadio: return ORFArchive(station: self)
        case .dreiSat: return DreiSatArchive()
        case .arte: return ArteArchive()
        case .zdf(let channel): return ZDFArchive(channel: channel)
        case .orfOn(let channelID): return ORFOnArchive(station: self, channelID: channelID)
        }
    }

    /// The recording, e.g. https://loopstream01.apa.at/?channel=oe1&id=2026-12-03_1405_tl_51_….mp3.
    /// Only served over https; the amplifier gets it through `StreamRelay`.
    func recordingURL(_ loopStreamID: String) -> URL {
        guard case .orfRadio(let host, let channel) = source else { preconditionFailure("not an ORF radio station") }
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = "/"
        c.queryItems = [.init(name: "channel", value: channel), .init(name: "id", value: loopStreamID)]
        return c.url!
    }
}

/// The programs of a station's past days, and how to play one.
protocol BroadcastArchive {
    /// Programs of one day (Vienna time) that can be played, in broadcast order.
    func broadcasts(on day: Date, now: Date) async throws -> [ArchiveBroadcast]
    /// What to play for a program. TV channels give the audio description
    /// when `audioDescription` is set and the program has one.
    func items(for broadcast: ArchiveBroadcast, audioDescription: Bool) async throws -> [PlayItem]
}

/// One program in the archive's schedule.
struct ArchiveBroadcast: Identifiable, Hashable, Decodable {
    let href: URL
    let title: String
    let subtitle: String?
    let scheduledStartISO: String
    let scheduledEndISO: String
    let isOnDemand: Bool

    var id: String { href.absoluteString }
    var start: Date { ORFArchive.parseDate(scheduledStartISO) ?? .distantPast }
    var end: Date { ORFArchive.parseDate(scheduledEndISO) ?? .distantPast }
    var plainSubtitle: String { ORFArchive.plainText(subtitle ?? "") }
}

/// Reads the ORF's on-demand archive (audioapi.orf.at) for Ö1 and Radio
/// Steiermark: about 30 days of programs. Recordings are https only, which
/// the M-One cannot play itself, so they are played through `StreamRelay`.
struct ORFArchive: BroadcastArchive {
    let station: ArchiveStation
    private let apiBase: URL
    private let session: URLSession

    /// How many days the archive goes back (today included).
    static let days = 30

    init(station: ArchiveStation) {
        self.station = station
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        var base = URL(string: "https://audioapi.orf.at")!
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "demo") {
            base = URL(string: "http://\(DemoAmplifier.host)")!
            config.protocolClasses = [DemoAmplifier.self]
        }
        #endif
        apiBase = base
        session = URLSession(configuration: config)
    }

    /// Programs of one day (Vienna time) that can be played, in broadcast order.
    func broadcasts(on day: Date, now: Date = Date()) async throws -> [ArchiveBroadcast] {
        let url = apiBase.appendingPathComponent("\(station.id)/api/json/current/broadcasts/\(Self.dayKey(day))")
        let (data, response) = try await session.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 || data.isEmpty { return [] }
        guard status == 200 else { throw ArchiveError.badResponse }
        return try Self.parseDay(data).filter { $0.isOnDemand && $0.start <= now }
    }

    /// The recordings of a program, ready to play. Most programs have one;
    /// some are split into several parts.
    func items(for broadcast: ArchiveBroadcast, audioDescription: Bool = false) async throws -> [PlayItem] {
        var url = broadcast.href
        #if DEBUG
        if apiBase.host == DemoAmplifier.host, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            c.scheme = "http"; c.host = DemoAmplifier.host; url = c.url ?? url
        }
        #endif
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ArchiveError.badResponse }
        let items = try Self.parseDetail(data, broadcast: broadcast, station: station)
        if items.isEmpty { throw ArchiveError.noRecording }
        return items
    }

    // MARK: - Parsing

    private struct Detail: Decodable {
        struct Stream: Decodable { let loopStreamId: String; let start: Double; let end: Double }
        struct Image: Decodable {
            struct Version: Decodable { let path: URL; let width: Int? }
            let versions: [Version]?
        }
        let streams: [Stream]?
        let images: [Image]?
    }

    /// A day comes as a plain list of programs, or wrapped in {"broadcasts": [...]}.
    static func parseDay(_ data: Data) throws -> [ArchiveBroadcast] {
        struct Wrapped: Decodable { let broadcasts: [ArchiveBroadcast] }
        if let list = try? JSONDecoder().decode([ArchiveBroadcast].self, from: data) { return list }
        if let days = try? JSONDecoder().decode([Wrapped].self, from: data) { return days.flatMap(\.broadcasts) }
        return try JSONDecoder().decode(Wrapped.self, from: data).broadcasts
    }

    static func parseDetail(_ data: Data, broadcast: ArchiveBroadcast, station: ArchiveStation) throws -> [PlayItem] {
        let detail = try JSONDecoder().decode(Detail.self, from: data)
        let versions = detail.images?.first?.versions ?? []
        // A small picture is enough: the smallest one at least 300 pixels wide.
        let artwork = versions.filter { ($0.width ?? 0) >= 300 }.min { ($0.width ?? 0) < ($1.width ?? 0) }?.path
            ?? versions.first?.path
        let streams = detail.streams ?? []
        let when = broadcast.start.formatted(Self.dateStyle)
        return streams.enumerated().map { i, s in
            var title = broadcast.title
            if streams.count > 1 { title += " (\(i + 1)/\(streams.count))" }
            return PlayItem(id: "orf-\(station.id)-\(s.loopStreamId)", title: title,
                            artist: "\(station.name), \(when)", url: station.recordingURL(s.loopStreamId),
                            artworkURL: artwork, duration: max(0, (s.end - s.start) / 1000))
        }
    }

    // MARK: - Dates and text

    static let vienna = TimeZone(identifier: "Europe/Vienna")!

    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = vienna
        return c
    }

    /// Today and the days before it that the archive still has, newest first.
    static func availableDays(now: Date = Date()) -> [Date] {
        let today = calendar.startOfDay(for: now)
        return (0..<days).compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
    }

    /// "20261203" for 3 December 2026, Vienna time.
    static func dayKey(_ day: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func parseDate(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)
    }

    /// "Thu, 3 Dec, 14:05" in the user's language, Vienna time.
    static var dateStyle: Date.FormatStyle {
        var style = Date.FormatStyle(timeZone: vienna).weekday(.abbreviated).day().month(.abbreviated)
            .hour().minute()
        style.calendar = calendar
        return style
    }

    /// "14:05" (or "2:05 PM"), Vienna time.
    static var timeStyle: Date.FormatStyle { Date.FormatStyle(timeZone: vienna).hour().minute() }

    /// Removes HTML tags and decodes the common entities of the program texts.
    static func plainText(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (entity, char) in ["&quot;": "\"", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " ",
                               "&ndash;": "–", "&mdash;": "—", "&hellip;": "…", "&auml;": "ä", "&ouml;": "ö",
                               "&uuml;": "ü", "&Auml;": "Ä", "&Ouml;": "Ö", "&Uuml;": "Ü", "&szlig;": "ß",
                               "&eacute;": "é", "&egrave;": "è", "&agrave;": "à", "&ccedil;": "ç",
                               "&bdquo;": "„", "&ldquo;": "“", "&rdquo;": "”", "&lsquo;": "‘", "&rsquo;": "’",
                               "&sbquo;": "‚", "&laquo;": "«", "&raquo;": "»", "&shy;": ""] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        // Numeric entities: &#39; &#x2013;
        if let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            for m in regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
                guard let whole = Range(m.range, in: s), let digits = Range(m.range(at: 2), in: s) else { continue }
                let hex = m.range(at: 1).length > 0
                if let code = UInt32(s[digits], radix: hex ? 16 : 10), let scalar = Unicode.Scalar(code) {
                    s.replaceSubrange(whole, with: String(Character(scalar)))
                }
            }
        }
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum ArchiveError: LocalizedError {
    case badResponse
    case noRecording
    case notInThisCountry

    var errorDescription: String? {
        switch self {
        case .badResponse: return String(localized: "The archive sent an unexpected answer.")
        case .noRecording: return String(localized: "This program has no recording.")
        case .notInThisCountry: return String(localized: "This program may only be played in other countries.")
        }
    }
}
