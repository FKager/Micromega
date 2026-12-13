import Foundation

/// Internet radio: a built-in list of stations plus a search in the free
/// community directory radio-browser.info.
///
/// Only plain http streams are offered: the M-One's network module has no
/// working clock (it reports the year 2000), so it cannot check the
/// certificates of https streams.
enum RadioDirectory {

    static let orf: [PlayItem] = [
        station("orf-oe1", "Ö1", "ORF", "http://orf-live.ors-shoutcast.at/oe1-q2a"),
        station("orf-oe3", "Hitradio Ö3", "ORF", "http://orf-live.ors-shoutcast.at/oe3-q2a"),
        station("orf-fm4", "FM4", "ORF", "http://orf-live.ors-shoutcast.at/fm4-q2a"),
        station("orf-stm", "Radio Steiermark", "ORF", "http://orf-live.ors-shoutcast.at/stm-q2a"),
        station("orf-wie", "Radio Wien", "ORF", "http://orf-live.ors-shoutcast.at/wie-q2a"),
        station("orf-noe", "Radio Niederösterreich", "ORF", "http://orf-live.ors-shoutcast.at/noe-q2a"),
        station("orf-ooe", "Radio Oberösterreich", "ORF", "http://orf-live.ors-shoutcast.at/ooe-q2a"),
        station("orf-bgl", "Radio Burgenland", "ORF", "http://orf-live.ors-shoutcast.at/bgl-q2a"),
        station("orf-ktn", "Radio Kärnten", "ORF", "http://orf-live.ors-shoutcast.at/ktn-q2a"),
        station("orf-sbg", "Radio Salzburg", "ORF", "http://orf-live.ors-shoutcast.at/sbg-q2a"),
        station("orf-tir", "Radio Tirol", "ORF", "http://orf-live.ors-shoutcast.at/tir-q2a"),
        station("orf-vbg", "Radio Vorarlberg", "ORF", "http://orf-live.ors-shoutcast.at/vbg-q2a"),
    ]

    /// Austrian private stations, shown after the ORF ones.
    static let austrianPrivate: [PlayItem] = [
        station("kronehit", "Kronehit", "", "http://onair.krone.at/kronehit.mp3"),
        station("antenne-stmk", "Antenne Steiermark", "", "http://live.antenne.at/as"),
        station("antenne-ktn", "Antenne Kärnten", "", "http://live.antenne.at/ak"),
        station("soundportal", "Soundportal", "", "http://rs8.stream24.net/radio-soundportal.mp3"),
        station("energy-at", "Energy Österreich", "", "http://stream1.energy.at:8000/aut"),
        station("rockantenne-at", "Rock Antenne Österreich", "", "http://s6-webradio.webradio.de/rockantenne-oesterreich"),
        station("stephansdom", "Radio Klassik Stephansdom", "",
                "http://radioklassikstephansdom.ice.infomaniak.ch/radioklassikstephansdom.mp3"),
    ]

    static var austria: [PlayItem] { orf + austrianPrivate }

    /// A music style: a few chosen stations plus the most listened ones the
    /// directory has under `tag`.
    struct Genre: Identifiable {
        let id: String
        let name: LocalizedStringResource
        let symbol: String
        let tag: String
        let stations: [PlayItem]
    }

    static let genres: [Genre] = [
        Genre(id: "classical", name: "Classical", symbol: "music.quarternote.3", tag: "classical", stations: [
            station("br-klassik", "BR-Klassik", "BR", "http://dispatcher.rndfnk.com/br/brklassik/live/mp3/mid"),
            station("rsc", "Radio Swiss Classic", "SRG SSR", "http://stream.srg-ssr.ch/m/rsc_de/mp3_128"),
            station("klassikradio", "Klassik Radio", "", "http://stream.klassikradio.de/live/mp3-128/"),
        ]),
        Genre(id: "jazz", name: "Jazz", symbol: "music.note", tag: "jazz", stations: [
            station("rsj", "Radio Swiss Jazz", "SRG SSR", "http://stream.srg-ssr.ch/m/rsj/mp3_128"),
        ]),
        Genre(id: "pop", name: "Pop", symbol: "music.mic", tag: "pop", stations: [
            station("rsp", "Radio Swiss Pop", "SRG SSR", "http://stream.srg-ssr.ch/m/rsp/mp3_128"),
        ]),
        Genre(id: "rock", name: "Rock", symbol: "guitars", tag: "rock", stations: []),
        Genre(id: "oldies", name: "Oldies", symbol: "record.circle", tag: "oldies", stations: []),
        Genre(id: "electronic", name: "Electronic", symbol: "waveform", tag: "electronic", stations: []),
        Genre(id: "chillout", name: "Chillout", symbol: "leaf", tag: "chillout", stations: []),
        Genre(id: "culture", name: "Culture and news", symbol: "text.bubble", tag: "news", stations: [
            station("dlf", "Deutschlandfunk", "Deutschlandradio", "http://st01.dlf.de/dlf/01/128/mp3/stream.mp3"),
            station("dlf-kultur", "Deutschlandfunk Kultur", "Deutschlandradio", "http://st02.dlf.de/dlf/02/128/mp3/stream.mp3"),
            station("dlf-nova", "Deutschlandfunk Nova", "Deutschlandradio", "http://st03.dlf.de/dlf/03/128/mp3/stream.mp3"),
            station("bayern2", "Bayern 2", "BR", "http://dispatcher.rndfnk.com/br/br2/live/mp3/mid"),
            station("wdr3", "WDR 3", "WDR", "http://wdr-wdr3-live.icecast.wdr.de/wdr/wdr3/live/mp3/128/stream.mp3"),
            station("wdr5", "WDR 5", "WDR", "http://wdr-wdr5-live.icecast.wdr.de/wdr/wdr5/live/mp3/128/stream.mp3"),
            station("swr2", "SWR2", "SWR", "http://liveradio.swr.de/sw282p3/swr2/"),
            station("ndr-kultur", "NDR Kultur", "NDR", "http://icecast.ndr.de/ndr/ndrkultur/live/mp3/128/stream.mp3"),
            station("ndr-info", "NDR Info", "NDR", "http://icecast.ndr.de/ndr/ndrinfo/hamburg/mp3/128/stream.mp3"),
            station("srf2", "Radio SRF 2 Kultur", "SRG SSR", "http://stream.srg-ssr.ch/m/drs2/mp3_128"),
        ]),
    ]

    static var builtIn: [PlayItem] { austria + genres.flatMap(\.stations) }

    private static func station(_ id: String, _ name: String, _ provider: String, _ url: String) -> PlayItem {
        PlayItem(id: "radio-\(id)", title: name, artist: provider, url: URL(string: url)!, isRadio: true)
    }

    // MARK: - Search

    private struct Station: Decodable {
        let stationuuid: String
        let name: String
        let url_resolved: String
        let codec: String
        let bitrate: Int
        let country: String
        let countrycode: String
        let tags: String
    }

    /// Searches stations by name.
    static func search(_ text: String) async throws -> [PlayItem] {
        try await query([.init(name: "name", value: text), .init(name: "limit", value: "100")])
    }

    /// The most listened stations of a genre the amplifier can play, those from
    /// Austria, Germany and Switzerland first. Asks for many, since most
    /// directory streams are https and get left out.
    static func stations(of genre: Genre) async throws -> [PlayItem] {
        let found = try await query([.init(name: "tag", value: genre.tag), .init(name: "tagExact", value: "true"),
                                     .init(name: "limit", value: "400")], nearbyFirst: true)
        let chosen = Set(genre.stations.map(\.url))
        var seen = Set<String>()
        return found.filter { !chosen.contains($0.url) && seen.insert($0.title.lowercased()).inserted }
    }

    /// Tries several directory servers, since single ones are often down.
    private static func query(_ items: [URLQueryItem], nearbyFirst: Bool = false) async throws -> [PlayItem] {
        var lastError: Error = LyrionError.unreachable
        for server in ["de1", "de2", "fi1", "at1", "nl1"] {
            var c = URLComponents(string: "https://\(server).api.radio-browser.info/json/stations/search")!
            c.queryItems = items + [
                .init(name: "hidebroken", value: "true"),
                .init(name: "order", value: "clickcount"), .init(name: "reverse", value: "true"),
            ]
            var request = URLRequest(url: c.url!, timeoutInterval: 8)
            request.setValue("MicromegaControl/1.1", forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                var stations = try JSONDecoder().decode([Station].self, from: data)
                if nearbyFirst {
                    let nearby = ["AT", "DE", "CH"]
                    stations = stations.filter { nearby.contains($0.countrycode) }
                        + stations.filter { !nearby.contains($0.countrycode) }
                }
                return stations.compactMap(item(from:))
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func item(from s: Station) -> PlayItem? {
        guard s.url_resolved.lowercased().hasPrefix("http://"), let url = URL(string: s.url_resolved) else { return nil }
        let codec = s.codec.uppercased()
        let mime: String
        switch codec {
        case "MP3": mime = "audio/mpeg"
        case "AAC", "AAC+": mime = "audio/aac"
        case "FLAC": mime = "audio/flac"
        default: return nil   // formats the M-One does not list (OGG, HLS, …)
        }
        let details = [s.country, s.bitrate > 0 ? "\(s.bitrate) kbit/s" : ""].filter { !$0.isEmpty }
        return PlayItem(id: "rb-\(s.stationuuid)", title: s.name.trimmingCharacters(in: .whitespaces),
                        artist: details.joined(separator: ", "), url: url, mimeType: mime, isRadio: true)
    }
}
