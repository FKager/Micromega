import Foundation

/// Internet radio: a built-in list of stations plus a search in the free
/// community directory radio-browser.info.
///
/// Only plain http streams are offered: the M-One's network module has no
/// working clock (it reports the year 2000), so it cannot check the
/// certificates of https streams.
enum RadioDirectory {

    static let builtIn: [PlayItem] = [
        station("orf-oe1", "Ö1", "ORF", "http://orf-live.ors-shoutcast.at/oe1-q2a"),
        station("orf-oe3", "Hitradio Ö3", "ORF", "http://orf-live.ors-shoutcast.at/oe3-q2a"),
        station("orf-fm4", "FM4", "ORF", "http://orf-live.ors-shoutcast.at/fm4-q2a"),
        station("orf-stm", "Radio Steiermark", "ORF", "http://orf-live.ors-shoutcast.at/stm-q2a"),
        station("orf-wie", "Radio Wien", "ORF", "http://orf-live.ors-shoutcast.at/wie-q2a"),
        station("dlf", "Deutschlandfunk", "Deutschlandradio", "http://st01.dlf.de/dlf/01/128/mp3/stream.mp3"),
        station("dlf-kultur", "Deutschlandfunk Kultur", "Deutschlandradio", "http://st02.dlf.de/dlf/02/128/mp3/stream.mp3"),
        station("ndr-kultur", "NDR Kultur", "NDR", "http://icecast.ndr.de/ndr/ndrkultur/live/mp3/128/stream.mp3"),
        station("rsc", "Radio Swiss Classic", "SRG SSR", "http://stream.srg-ssr.ch/m/rsc_de/mp3_128"),
        station("klassikradio", "Klassik Radio", "", "http://stream.klassikradio.de/live/mp3-128/"),
    ]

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
        let tags: String
    }

    /// Searches stations by name. Tries several directory servers, since
    /// single ones are often down.
    static func search(_ text: String) async throws -> [PlayItem] {
        var lastError: Error = LyrionError.unreachable
        for server in ["de1", "de2", "fi1", "at1", "nl1"] {
            var c = URLComponents(string: "https://\(server).api.radio-browser.info/json/stations/search")!
            c.queryItems = [
                .init(name: "name", value: text), .init(name: "hidebroken", value: "true"),
                .init(name: "order", value: "clickcount"), .init(name: "reverse", value: "true"),
                .init(name: "limit", value: "100"),
            ]
            var request = URLRequest(url: c.url!, timeoutInterval: 8)
            request.setValue("MicromegaControl/1.1", forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                let stations = try JSONDecoder().decode([Station].self, from: data)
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
