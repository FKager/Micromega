import Foundation

/// Reads HLS playlists and turns the sound of HLS segments into ADTS AAC:
/// a plain stream of AAC frames, each with a 7-byte header, that the M-One
/// plays like an AAC radio station (`audio/aac`). TV archives (3sat, ZDF,
/// ARTE, ORF ON) offer their sound only as HLS, which the M-One cannot play.
///
/// Segments come in three forms, all handled here:
/// - MPEG-TS (`.ts`): the audio packets already hold ADTS frames.
/// - Packed audio (`.aac`): ADTS frames, maybe after an ID3 tag.
/// - Fragmented MP4 (`.m4s`, `.mp4`, with `#EXT-X-MAP`): raw AAC frames;
///   the header values come from the init segment's AudioSpecificConfig.
enum HLSAudio {
    enum Failure: LocalizedError, Equatable {
        case notAPlaylist
        case encrypted
        case noAudio
        case unsupportedAudio
        case malformed

        var errorDescription: String? {
            switch self {
            case .encrypted: return String(localized: "This program is copy protected.")
            case .noAudio, .unsupportedAudio: return String(localized: "The app cannot read the sound of this program.")
            case .notAPlaylist, .malformed: return String(localized: "The archive sent an unexpected answer.")
            }
        }
    }

    // MARK: - Playlists

    /// An audio track of a master playlist (`#EXT-X-MEDIA:TYPE=AUDIO`).
    struct Rendition: Equatable {
        let name: String
        let language: String
        let isDefault: Bool
        let isAudioDescription: Bool
        let url: URL
    }

    /// The segments of a media playlist.
    struct MediaPlaylist: Equatable {
        struct Segment: Equatable {
            let url: URL
            let duration: Double
            /// `#EXT-X-BYTERANGE`: a part of `url`.
            let byteRange: Range<Int>?
        }
        /// `#EXT-X-MAP`: the fMP4 init segment, if the segments are fMP4.
        let initSegment: URL?
        let initByteRange: Range<Int>?
        let segments: [Segment]
        /// `#EXT-X-ENDLIST`: a recording, not a live stream.
        let isComplete: Bool
        /// `#EXT-X-MEDIA-SEQUENCE`: the number of the first segment (live streams).
        var mediaSequence = 0
        /// `#EXT-X-TARGETDURATION`: the longest segment, in seconds.
        var targetDuration = 6.0

        var duration: Double { segments.reduce(0) { $0 + $1.duration } }

        /// Index of the segment playing at `seconds` from the start, and the
        /// time that segment starts at.
        func segment(at seconds: Double) -> (index: Int, start: Double) {
            var start = 0.0
            for (i, s) in segments.enumerated() {
                if seconds < start + s.duration { return (i, start) }
                start += s.duration
            }
            return (max(0, segments.count - 1), max(0, start - (segments.last?.duration ?? 0)))
        }
    }

    /// True for a master playlist (it lists variants or renditions, not segments).
    static func isMasterPlaylist(_ text: String) -> Bool {
        text.contains("#EXT-X-STREAM-INF") || text.contains("#EXT-X-MEDIA:")
    }

    /// The audio tracks of the first audio group, in playlist order. Some
    /// broadcasters list every track twice (backup CDN) in a second group.
    static func audioRenditions(master text: String, url: URL) throws -> [Rendition] {
        guard text.hasPrefix("#EXTM3U") else { throw Failure.notAPlaylist }
        var result: [Rendition] = []
        var firstGroup: String?
        for line in lines(text) where line.hasPrefix("#EXT-X-MEDIA:") {
            let a = attributes(line)
            guard a["TYPE"] == "AUDIO", let uri = a["URI"], let target = URL(string: uri, relativeTo: url) else { continue }
            let group = a["GROUP-ID"] ?? ""
            if firstGroup == nil { firstGroup = group }
            guard group == firstGroup else { continue }
            let name = a["NAME"] ?? ""
            let characteristics = a["CHARACTERISTICS"] ?? ""
            result.append(Rendition(
                name: name,
                language: (a["LANGUAGE"] ?? "").lowercased(),
                isDefault: a["DEFAULT"] == "YES",
                isAudioDescription: characteristics.contains("public.accessibility.describes-video")
                    || name.lowercased().contains("eskription") || name.lowercased().contains("hörfassung"),
                url: target.absoluteURL))
        }
        return result
    }

    /// The variant with the lowest bandwidth: its segments carry the sound
    /// too when the master has no separate audio tracks.
    static func smallestVariant(master text: String, url: URL) -> URL? {
        var best: (bandwidth: Int, url: URL)?
        var pending: Int?
        for line in lines(text) {
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pending = Int(attributes(line)["BANDWIDTH"] ?? "") ?? Int.max
            } else if let bandwidth = pending, !line.hasPrefix("#"), !line.isEmpty {
                pending = nil
                if let target = URL(string: line, relativeTo: url), bandwidth < (best?.bandwidth ?? Int.max) {
                    best = (bandwidth, target.absoluteURL)
                }
            }
        }
        return best?.url
    }

    /// The audio description in German if wanted and there is one, else the
    /// regular German sound, else the default track.
    static func pick(_ renditions: [Rendition], audioDescription: Bool) -> Rendition? {
        let german = { (r: Rendition) in r.language.hasPrefix("de") }
        if audioDescription {
            if let r = renditions.first(where: { $0.isAudioDescription && german($0) }) { return r }
            if let r = renditions.first(where: { $0.isAudioDescription }) { return r }
        }
        let regular = renditions.filter { !$0.isAudioDescription }
        return regular.first { $0.isDefault && german($0) } ?? regular.first(where: german)
            ?? regular.first { $0.isDefault } ?? regular.first ?? renditions.first
    }

    static func mediaPlaylist(_ text: String, url: URL) throws -> MediaPlaylist {
        guard text.hasPrefix("#EXTM3U") else { throw Failure.notAPlaylist }
        var initSegment: URL?
        var initRange: Range<Int>?
        var segments: [MediaPlaylist.Segment] = []
        var duration: Double?
        var range: Range<Int>?
        var nextOffset = 0  // a byte range without "@offset" follows the previous one
        var complete = false
        var sequence = 0
        var target = 6.0
        for line in lines(text) {
            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                sequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if line.hasPrefix("#EXT-X-TARGETDURATION:") {
                target = Double(line.dropFirst("#EXT-X-TARGETDURATION:".count).trimmingCharacters(in: .whitespaces)) ?? 6
            } else if line.hasPrefix("#EXT-X-KEY:") {
                if attributes(line)["METHOD"] != "NONE" { throw Failure.encrypted }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let a = attributes(line)
                guard let uri = a["URI"], let target = URL(string: uri, relativeTo: url) else { throw Failure.malformed }
                initSegment = target.absoluteURL
                initRange = a["BYTERANGE"].flatMap { byteRange($0, after: 0) }
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count).split(separator: ",").first ?? ""
                duration = Double(value.trimmingCharacters(in: .whitespaces))
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                range = byteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)), after: nextOffset)
            } else if line == "#EXT-X-ENDLIST" {
                complete = true
            } else if !line.hasPrefix("#"), !line.isEmpty, let d = duration {
                guard let target = URL(string: line, relativeTo: url) else { throw Failure.malformed }
                segments.append(.init(url: target.absoluteURL, duration: d, byteRange: range))
                if let range { nextOffset = range.upperBound }
                duration = nil
                range = nil
            }
        }
        return MediaPlaylist(initSegment: initSegment, initByteRange: initRange, segments: segments, isComplete: complete,
                             mediaSequence: sequence, targetDuration: target)
    }

    /// "1000@200" → 200..<1200; "1000" → offset..<offset+1000.
    private static func byteRange(_ value: String, after offset: Int) -> Range<Int>? {
        let parts = value.split(separator: "@")
        guard let length = Int(parts[0]) else { return nil }
        let start = parts.count > 1 ? Int(parts[1]) ?? offset : offset
        return start..<(start + length)
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The attributes of a tag line: `NAME="Deutsch",DEFAULT=YES` → ["NAME": "Deutsch", "DEFAULT": "YES"].
    static func attributes(_ line: String) -> [String: String] {
        guard let colon = line.firstIndex(of: ":") else { return [:] }
        var result: [String: String] = [:]
        var key = "", value = "", inKey = true, quoted = false
        func flush() {
            let k = key.trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { result[k] = value }
            key = ""; value = ""; inKey = true
        }
        for c in line[line.index(after: colon)...] {
            if inKey {
                if c == "=" { inKey = false } else if c != "," { key.append(c) }
            } else if c == "\"" {
                quoted.toggle()
            } else if c == ",", !quoted {
                flush()
            } else {
                value.append(c)
            }
        }
        flush()
        return result
    }

    /// The media playlist of a master playlist's sound: the audio description
    /// or the regular German track, else the smallest variant (sound muxed
    /// with the video). A media playlist is returned as it is.
    static func audioPlaylist(_ url: URL, audioDescription: Bool,
                              session: URLSession = .shared) async throws -> (url: URL, isAudioDescription: Bool) {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("MicromegaControl/1.1", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let text = String(data: data, encoding: .utf8) else {
            throw Failure.notAPlaylist
        }
        let base = response.url ?? url
        guard isMasterPlaylist(text) else { return (base, false) }
        if let r = pick(try audioRenditions(master: text, url: base), audioDescription: audioDescription) {
            return (r.url, r.isAudioDescription)
        }
        guard let variant = smallestVariant(master: text, url: base) else { throw Failure.noAudio }
        return (variant, false)
    }

    // MARK: - Segments to ADTS

    /// The first ADTS frame header at or after `offset` (the end if there is none).
    static func frameStart(in data: Data, from offset: Int) -> Int {
        let b = [UInt8](data)
        var i = max(0, offset)
        while i + 1 < b.count {
            if b[i] == 0xFF, b[i + 1] & 0xF6 == 0xF0 { return i }
            i += 1
        }
        return b.count
    }

    /// The sound of one segment as ADTS frames. `initSegment` is needed for fMP4.
    static func adts(segment: Data, initSegment: Data? = nil) throws -> Data {
        let bytes = [UInt8](segment)
        if bytes.first == 0x47, bytes.count < 189 || bytes[188] == 0x47 {
            return try TransportStream.audio(bytes)
        }
        if let packed = packedAudio(bytes) { return packed }
        guard let initSegment else { throw Failure.unsupportedAudio }
        return try FragmentedMP4(initSegment: [UInt8](initSegment)).adts(segment: bytes)
    }

    /// Packed audio: an optional ID3 tag, then ADTS frames.
    private static func packedAudio(_ b: [UInt8]) -> Data? {
        var start = 0
        while b.count >= start + 10, b[start] == 0x49, b[start + 1] == 0x44, b[start + 2] == 0x33 {  // "ID3"
            let size = (Int(b[start + 6] & 0x7F) << 21) | (Int(b[start + 7] & 0x7F) << 14)
                | (Int(b[start + 8] & 0x7F) << 7) | Int(b[start + 9] & 0x7F)
            let footer = b[start + 5] & 0x10 != 0 ? 10 : 0
            start += 10 + size + footer
        }
        guard b.count > start + 1, b[start] == 0xFF, b[start + 1] & 0xF6 == 0xF0 else { return nil }
        return Data(b[start...])
    }

    /// The 7-byte ADTS header of a frame of `payloadLength` bytes.
    static func adtsHeader(_ config: AudioConfig, payloadLength: Int) -> [UInt8] {
        let length = payloadLength + 7
        let profile = UInt8(max(0, min(3, config.objectType - 1)))
        let freq = UInt8(config.frequencyIndex & 0x0F)
        let channels = UInt8(config.channels & 0x07)
        return [
            0xFF, 0xF1,
            profile << 6 | freq << 2 | channels >> 2,
            (channels & 3) << 6 | UInt8((length >> 11) & 0x03),
            UInt8((length >> 3) & 0xFF),
            UInt8(length & 0x07) << 5 | 0x1F,
            0xFC,
        ]
    }

    /// What an ADTS header says about the stream, from an AudioSpecificConfig.
    struct AudioConfig: Equatable {
        /// 2: AAC-LC. HE-AAC (5, 29) is sent as its AAC-LC core; players find the SBR part.
        let objectType: Int
        let frequencyIndex: Int
        let channels: Int

        init(objectType: Int, frequencyIndex: Int, channels: Int) {
            self.objectType = objectType
            self.frequencyIndex = frequencyIndex
            self.channels = channels
        }

        /// ISO 14496-3 AudioSpecificConfig.
        init(audioSpecificConfig asc: [UInt8]) throws {
            var r = BitReader(asc)
            var type = r.read(5)
            if type == 31 { type = 32 + r.read(6) }
            var freq = r.read(4)
            if freq == 15 { _ = r.read(24); freq = 3 }  // explicit rate: no ADTS index, guess 48 kHz
            let channels = r.read(4)
            if type == 5 || type == 29 {
                // Explicit SBR/PS: the core's rate follows, then the core's object type.
                let extFreq = r.read(4)
                if extFreq == 15 { _ = r.read(24) }
                type = r.read(5)
            }
            guard !r.overrun, (1...4).contains(type) else { throw Failure.unsupportedAudio }
            self.init(objectType: type, frequencyIndex: freq, channels: channels)
        }
    }

    struct BitReader {
        private let bytes: [UInt8]
        private var position = 0
        private(set) var overrun = false
        init(_ bytes: [UInt8]) { self.bytes = bytes }
        mutating func read(_ count: Int) -> Int {
            var value = 0
            for _ in 0..<count {
                let byte = position / 8
                guard byte < bytes.count else { overrun = true; return value }
                value = value << 1 | Int(bytes[byte] >> (7 - UInt8(position % 8)) & 1)
                position += 1
            }
            return value
        }
    }

    // MARK: MPEG-TS

    enum TransportStream {
        static let packetSize = 188
        /// Stream type of ADTS AAC (ISO 13818-7). LATM AAC (0x11) is not supported.
        static let adtsStreamType: UInt8 = 0x0F

        /// The payload of the first AAC stream, which is ADTS already.
        static func audio(_ b: [UInt8]) throws -> Data {
            var pmtPID: Int?
            var audioPID: Int?
            var out = Data()
            var inPES = false
            var offset = 0
            while offset + packetSize <= b.count {
                defer { offset += packetSize }
                guard b[offset] == 0x47 else { throw Failure.malformed }
                let pid = Int(b[offset + 1] & 0x1F) << 8 | Int(b[offset + 2])
                let unitStart = b[offset + 1] & 0x40 != 0
                let control = (b[offset + 3] >> 4) & 0x03
                var start = offset + 4
                if control & 0x02 != 0 { start += 1 + Int(b[offset + 4]) }
                guard control & 0x01 != 0, start < offset + packetSize else { continue }
                let payload = Array(b[start..<(offset + packetSize)])

                if pid == 0, unitStart, pmtPID == nil {
                    pmtPID = programMapPID(payload)
                } else if pid == pmtPID, unitStart, audioPID == nil {
                    audioPID = aacPID(payload)
                } else if pid == audioPID {
                    if unitStart {
                        guard payload.count >= 9, payload[0] == 0, payload[1] == 0, payload[2] == 1 else {
                            inPES = false; continue
                        }
                        let headerEnd = 9 + Int(payload[8])
                        inPES = true
                        if headerEnd < payload.count { out.append(contentsOf: payload[headerEnd...]) }
                    } else if inPES {
                        out.append(contentsOf: payload)
                    }
                }
            }
            guard audioPID != nil else { throw Failure.noAudio }
            return out
        }

        /// The PMT's PID from the first program of a PAT.
        private static func programMapPID(_ p: [UInt8]) -> Int? {
            guard let s = section(p), s.count >= 12 else { return nil }
            var i = 8
            while i + 4 <= s.count - 4 {  // the last 4 bytes are the CRC
                let program = Int(s[i]) << 8 | Int(s[i + 1])
                let pid = Int(s[i + 2] & 0x1F) << 8 | Int(s[i + 3])
                if program != 0 { return pid }
                i += 4
            }
            return nil
        }

        /// The PID of the first ADTS AAC stream in a PMT.
        private static func aacPID(_ p: [UInt8]) -> Int? {
            guard let s = section(p), s.count >= 16 else { return nil }
            var i = 12 + (Int(s[10] & 0x0F) << 8 | Int(s[11]))
            while i + 5 <= s.count - 4 {
                let type = s[i]
                let pid = Int(s[i + 1] & 0x1F) << 8 | Int(s[i + 2])
                if type == adtsStreamType { return pid }
                i += 5 + (Int(s[i + 3] & 0x0F) << 8 | Int(s[i + 4]))
            }
            return nil
        }

        /// A PSI section after the pointer field, cut to its length.
        private static func section(_ p: [UInt8]) -> [UInt8]? {
            guard let pointer = p.first else { return nil }
            let start = 1 + Int(pointer)
            guard start + 3 <= p.count else { return nil }
            let length = Int(p[start + 1] & 0x0F) << 8 | Int(p[start + 2])
            return Array(p[start..<min(p.count, start + 3 + length)])
        }
    }

    // MARK: Fragmented MP4

    struct FragmentedMP4 {
        let config: AudioConfig
        /// The sound track's ID (a muxed init segment has a video track too).
        let trackID: UInt32
        let defaultSampleSize: UInt32?

        init(initSegment b: [UInt8]) throws {
            var found: (AudioConfig, UInt32)?
            var sizes: [UInt32: UInt32] = [:]
            for moov in Box.children(b, in: 0..<b.count) where moov.type == "moov" {
                for child in Box.children(b, in: moov.content) {
                    if child.type == "trak", let track = try Self.soundTrack(b, child), found == nil {
                        found = track
                    } else if child.type == "mvex" {
                        for trex in Box.children(b, in: child.content) where trex.type == "trex" && trex.content.count >= 20 {
                            let c = trex.content.lowerBound
                            sizes[Box.u32(b, c + 4)] = Box.u32(b, c + 16)
                        }
                    }
                }
            }
            guard let found else { throw Failure.noAudio }
            config = found.0
            trackID = found.1
            defaultSampleSize = sizes[trackID].flatMap { $0 == 0 ? nil : $0 }
        }

        /// The config and ID of a trak whose handler is "soun", nil for other tracks.
        private static func soundTrack(_ b: [UInt8], _ trak: Box) throws -> (AudioConfig, UInt32)? {
            var id: UInt32?
            var isSound = false
            var config: AudioConfig?
            for child in Box.children(b, in: trak.content) {
                if child.type == "tkhd" {
                    let c = child.content.lowerBound
                    id = Box.u32(b, c + (b[c] == 1 ? 20 : 12))
                } else if child.type == "mdia" {
                    for m in Box.children(b, in: child.content) {
                        if m.type == "hdlr", m.content.count >= 12 {
                            isSound = Box.fourCC(b, m.content.lowerBound + 8) == "soun"
                        } else if m.type == "minf" {
                            config = try esdsConfig(b, Box.path(b, m, ["stbl", "stsd"]))
                        }
                    }
                }
            }
            guard isSound, let id else { return nil }
            guard let config else { throw Failure.unsupportedAudio }
            return (config, id)
        }

        /// stsd → mp4a (or enca) → esds → DecoderSpecificInfo.
        private static func esdsConfig(_ b: [UInt8], _ stsd: Box?) throws -> AudioConfig? {
            guard let stsd, stsd.content.count > 8 else { return nil }
            let entries = (stsd.content.lowerBound + 8)..<stsd.content.upperBound
            for entry in Box.children(b, in: entries) where entry.type == "mp4a" || entry.type == "enca" {
                if entry.type == "enca" { throw Failure.encrypted }
                let inner = (entry.content.lowerBound + 28)..<entry.content.upperBound
                guard let esds = Box.children(b, in: inner).first(where: { $0.type == "esds" }) else { continue }
                guard let asc = decoderSpecificInfo(Array(b[(esds.content.lowerBound + 4)..<esds.content.upperBound])) else {
                    throw Failure.unsupportedAudio
                }
                return try AudioConfig(audioSpecificConfig: asc)
            }
            throw Failure.unsupportedAudio
        }

        /// ES_Descriptor (0x03) → DecoderConfigDescriptor (0x04) → DecoderSpecificInfo (0x05).
        static func decoderSpecificInfo(_ d: [UInt8]) -> [UInt8]? {
            var i = 0
            func descriptor() -> (tag: UInt8, range: Range<Int>)? {
                guard i < d.count else { return nil }
                let tag = d[i]; i += 1
                var length = 0
                for _ in 0..<4 {
                    guard i < d.count else { return nil }
                    let byte = d[i]; i += 1
                    length = length << 7 | Int(byte & 0x7F)
                    if byte & 0x80 == 0 { break }
                }
                guard i + length <= d.count else { return nil }
                return (tag, i..<(i + length))
            }
            guard let es = descriptor(), es.tag == 0x03, es.range.count >= 3 else { return nil }
            i = es.range.lowerBound + 2
            let flags = d[i]; i += 1
            if flags & 0x80 != 0 { i += 2 }
            if flags & 0x40 != 0, i < d.count { i += 1 + Int(d[i]) }
            if flags & 0x20 != 0 { i += 2 }
            guard let config = descriptor(), config.tag == 0x04 else { return nil }
            i = config.range.lowerBound + 13
            guard let info = descriptor(), info.tag == 0x05 else { return nil }
            return Array(d[info.range])
        }

        /// The AAC frames of a media segment (one or more moof + mdat), each with an ADTS header.
        func adts(segment b: [UInt8]) throws -> Data {
            var out = Data()
            for moof in Box.children(b, in: 0..<b.count) where moof.type == "moof" {
                for traf in Box.children(b, in: moof.content) where traf.type == "traf" {
                    try appendFrames(b, moof: moof, traf: traf, to: &out)
                }
            }
            return out
        }

        private func appendFrames(_ b: [UInt8], moof: Box, traf: Box, to out: inout Data) throws {
            var base = moof.start  // default-base-is-moof, as CMAF requires
            var defaultSize = defaultSampleSize
            var isOurs = false
            for child in Box.children(b, in: traf.content) {
                if child.type == "tfhd" {
                    let c = child.content.lowerBound
                    let flags = Box.u32(b, c) & 0xFFFFFF
                    isOurs = Box.u32(b, c + 4) == trackID
                    var i = c + 8
                    if flags & 0x01 != 0 { base = Int(Box.u64(b, i)); i += 8 }
                    if flags & 0x02 != 0 { i += 4 }
                    if flags & 0x08 != 0 { i += 4 }
                    if flags & 0x10 != 0 { defaultSize = Box.u32(b, i); i += 4 }
                } else if child.type == "trun", isOurs {
                    let c = child.content.lowerBound
                    let flags = Box.u32(b, c) & 0xFFFFFF
                    let count = Int(Box.u32(b, c + 4))
                    var i = c + 8
                    var data = base
                    if flags & 0x001 != 0 { data = base + Int(Int32(bitPattern: Box.u32(b, i))); i += 4 }
                    if flags & 0x004 != 0 { i += 4 }
                    let perSample = [0x100, 0x200, 0x400, 0x800].filter { flags & $0 != 0 }.count * 4
                    for _ in 0..<count {
                        var size = defaultSize
                        var field = i
                        if flags & 0x100 != 0 { field += 4 }
                        if flags & 0x200 != 0 { size = Box.u32(b, field) }
                        i += perSample
                        guard let size, size > 0, data + Int(size) <= b.count else { throw Failure.malformed }
                        out.append(contentsOf: adtsHeader(config, payloadLength: Int(size)))
                        out.append(contentsOf: b[data..<(data + Int(size))])
                        data += Int(size)
                    }
                }
            }
        }
    }

    /// An ISO BMFF box: where it starts and where its content lies.
    struct Box {
        let type: String
        let start: Int
        let content: Range<Int>

        static func children(_ b: [UInt8], in range: Range<Int>) -> [Box] {
            var result: [Box] = []
            var i = range.lowerBound
            while i + 8 <= range.upperBound {
                var size = Int(u32(b, i))
                var header = 8
                if size == 1, i + 16 <= range.upperBound { size = Int(u64(b, i + 8)); header = 16 }
                if size == 0 { size = range.upperBound - i }
                guard size >= header, i + size <= range.upperBound else { break }
                result.append(Box(type: fourCC(b, i + 4), start: i, content: (i + header)..<(i + size)))
                i += size
            }
            return result
        }

        static func path(_ b: [UInt8], _ box: Box, _ types: [String]) -> Box? {
            var current = box
            for type in types {
                guard let next = children(b, in: current.content).first(where: { $0.type == type }) else { return nil }
                current = next
            }
            return current
        }

        static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
            guard i + 4 <= b.count else { return 0 }
            return UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
        }

        static func u64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(u32(b, i)) << 32 | UInt64(u32(b, i + 4)) }

        static func fourCC(_ b: [UInt8], _ i: Int) -> String {
            guard i + 4 <= b.count else { return "" }
            return String(decoding: b[i..<(i + 4)], as: UTF8.self)
        }
    }
}
