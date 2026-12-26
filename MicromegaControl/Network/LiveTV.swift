import Foundation

/// TV channels whose live sound the M-One can play, through the relay
/// (`LiveHLSRelaySource`). Only channels that may be watched from Austria
/// without DRM:
///
/// - 3sat: ZDF's live API (`…/mediathekV2/live-tv/<day>` for the schedule,
///   PTMD `…/live/ptmd/247onAir-204` for the stream, geo "dach"). ZDF,
///   ZDFneo, ZDFinfo, phoenix, KiKA and ARTE live are Germany only ("de").
/// - ORF III: ORF ON `…/livestreams` (now and next per channel) and
///   `…/livestream/<id>` `sources.hls`; QXA is the one stream without DRM
///   that answers. ORF 1, ORF 2 and ORF SPORT+ live are DRM protected.
///
/// Both deliver packed AAC segments with separate tracks: TV sound and
/// audio description.
struct LiveChannel: Identifiable, Hashable {
    enum Source: Hashable {
        /// The PTMD basename of a ZDF live stream ("247onAir-204") and the
        /// channel's name in the schedule ("3sat").
        case zdf(basename: String, scheduleName: String)
        /// The key in ORF ON's livestreams list ("orf3").
        case orfOn(key: String)
    }

    let id: String
    let name: String
    let source: Source

    static let dreiSat = LiveChannel(id: "3sat-live", name: "3sat", source: .zdf(basename: "247onAir-204", scheduleName: "3sat"))
    static let orf3 = LiveChannel(id: "orf3-live", name: "ORF III", source: .orfOn(key: "orf3"))
    static let all = [dreiSat, orf3]
}

enum LiveTV {
    /// What a channel shows now, for the list; nil if unknown.
    static func nowShowing(_ channel: LiveChannel, now: Date = Date()) async -> String? {
        switch channel.source {
        case .zdf(_, let name):
            let api = ZDFArchive(channel: name)
            guard let page = try? await api.json(ZDFArchive.api.appendingPathComponent("live-tv/\(DreiSatArchive.isoDay(now))"))
            else { return nil }
            return zdfNow(page, channel: name, now: now)
        case .orfOn(let key):
            guard let list = try? await ORFOnArchive.client.json(ORFOnArchive.api.appendingPathComponent("livestreams"))
                    as? [String: Any] else { return nil }
            return orfCurrent(list, key: key, now: now).flatMap { $0["title"] as? String }
        }
    }

    /// The live sound as one play item: an endless stream (`isRadio`).
    static func item(_ channel: LiveChannel, audioDescription: Bool) async throws -> PlayItem {
        let master: URL
        var showing: String?
        switch channel.source {
        case .zdf(let basename, let name):
            let api = ZDFArchive(channel: name)
            let ptmd = try await api.json(URL(string: "https://api.zdf.de/tmd/2/android_native_5/live/ptmd/\(basename)")!)
            guard let url = DreiSatArchive.hlsMaster(ptmd, audioDescription: audioDescription) else {
                throw ArchiveError.noRecording
            }
            master = url
            showing = await nowShowing(channel)
        case .orfOn(let key):
            let client = ORFOnArchive.client
            guard let list = try await client.json(ORFOnArchive.api.appendingPathComponent("livestreams")) as? [String: Any],
                  let current = orfCurrent(list, key: key, now: Date()),
                  let link = ((current["_links"] as? [String: Any])?["self"] as? [String: Any])?["href"] as? String,
                  let url = URL(string: link) else { throw ArchiveError.noRecording }
            guard let stream = try await client.json(url) as? [String: Any] else { throw ArchiveError.badResponse }
            guard let found = orfMaster(stream) else { throw HLSAudio.Failure.encrypted }
            master = found
            showing = current["title"] as? String
        }
        let sound = try await HLSAudio.audioPlaylist(master, audioDescription: audioDescription)
        var live = URLComponents(url: sound.url, resolvingAgainstBaseURL: false)!
        live.fragment = "live"
        var title = String(localized: "\(channel.name) live")
        if sound.isAudioDescription { title += " – " + String(localized: "Audio description") }
        return PlayItem(id: channel.id + (sound.isAudioDescription ? "-ad" : ""), title: title,
                        artist: showing ?? "", url: live.url!, mimeType: "audio/aac", isRadio: true)
    }

    // MARK: - Parsing

    /// The title of the program on air: the last one of the channel that started.
    static func zdfNow(_ page: [String: Any], channel: String, now: Date) -> String? {
        let clusters = page["epgCluster"] as? [[String: Any]] ?? []
        let teasers = clusters.first { $0["channel"] as? String == channel }?["teaser"] as? [[String: Any]] ?? []
        let started = teasers.compactMap { t -> (Date, String)? in
            guard let start = (t["airtime"] as? String).flatMap(ZDFArchive.parseAirtime), start <= now,
                  let title = t["titel"] as? String else { return nil }
            return (start, title)
        }
        return started.max { $0.0 < $1.0 }?.1
    }

    /// The channel's program on air in ORF ON's livestreams list.
    static func orfCurrent(_ list: [String: Any], key: String, now: Date) -> [String: Any]? {
        let items = (list[key] as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return items.first {
            guard let start = ($0["start"] as? String).flatMap(ORFArchive.parseDate),
                  let end = ($0["end"] as? String).flatMap(ORFArchive.parseDate) else { return false }
            return start <= now && now < end
        } ?? items.first
    }

    /// The HLS master without DRM, QXA first (the others refuse apps).
    static func orfMaster(_ stream: [String: Any]) -> URL? {
        let sources = (stream["sources"] as? [String: Any])?["hls"] as? [[String: Any]] ?? []
        let open = sources.filter { $0["is_drm_protected"] as? Bool != true }
        let ranked = open.sorted { a, b in
            let order = ["QXA", "QXB"]
            let ia = order.firstIndex(of: a["quality_key"] as? String ?? "") ?? 9
            let ib = order.firstIndex(of: b["quality_key"] as? String ?? "") ?? 9
            return ia < ib
        }
        return ranked.first.flatMap { $0["src"] as? String }.flatMap(URL.init(string:))
    }
}
