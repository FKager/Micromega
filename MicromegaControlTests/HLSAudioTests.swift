import XCTest
@testable import MicromegaControl

final class HLSAudioTests: XCTestCase {
    private let base = URL(string: "https://cdn.test/vod/master.m3u8")!

    // MARK: Playlists

    private let master = """
    #EXTM3U
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="TV-Ton",LANGUAGE="deu",DEFAULT=YES,AUTOSELECT=YES,URI="audio/de.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="Audio-Deskription",LANGUAGE="deu",DEFAULT=NO,URI="audio/ad.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="Originalton",LANGUAGE="eng",URI="audio/en.m3u8"
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac-backup",NAME="TV-Ton",LANGUAGE="deu",URI="https://backup.test/de.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=3000000,CODECS="avc1.640028,mp4a.40.2",AUDIO="aac"
    video/hd.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=500000,CODECS="avc1.4d401e,mp4a.40.2",AUDIO="aac"
    video/low.m3u8
    """

    func testRenditionsOfTheFirstGroup() throws {
        let r = try HLSAudio.audioRenditions(master: master, url: base)
        XCTAssertEqual(r.map(\.name), ["TV-Ton", "Audio-Deskription", "Originalton"])
        XCTAssertEqual(r[0].url.absoluteString, "https://cdn.test/vod/audio/de.m3u8")
        XCTAssertEqual(r.map(\.isAudioDescription), [false, true, false])
        XCTAssertTrue(HLSAudio.isMasterPlaylist(master))
    }

    func testPicksAudioDescriptionOrGermanSound() throws {
        let r = try HLSAudio.audioRenditions(master: master, url: base)
        XCTAssertEqual(HLSAudio.pick(r, audioDescription: true)?.name, "Audio-Deskription")
        XCTAssertEqual(HLSAudio.pick(r, audioDescription: false)?.name, "TV-Ton")
        XCTAssertEqual(HLSAudio.pick(r.filter { !$0.isAudioDescription }, audioDescription: true)?.name, "TV-Ton")
    }

    func testSmallestVariant() {
        XCTAssertEqual(HLSAudio.smallestVariant(master: master, url: base)?.absoluteString,
                       "https://cdn.test/vod/video/low.m3u8")
    }

    func testMediaPlaylist() throws {
        let text = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-TARGETDURATION:6
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:6.0,
        seg1.m4s
        #EXTINF:6.0,
        seg2.m4s
        #EXTINF:3.5,
        seg3.m4s
        #EXT-X-ENDLIST
        """
        let p = try HLSAudio.mediaPlaylist(text, url: URL(string: "https://cdn.test/vod/audio/de.m3u8")!)
        XCTAssertEqual(p.initSegment?.absoluteString, "https://cdn.test/vod/audio/init.mp4")
        XCTAssertEqual(p.segments.map(\.url.lastPathComponent), ["seg1.m4s", "seg2.m4s", "seg3.m4s"])
        XCTAssertEqual(p.duration, 15.5)
        XCTAssertTrue(p.isComplete)
        XCTAssertEqual(p.segment(at: 0).index, 0)
        XCTAssertEqual(p.segment(at: 7).index, 1)
        XCTAssertEqual(p.segment(at: 7).start, 6)
        XCTAssertEqual(p.segment(at: 99).index, 2)
    }

    func testByteRanges() throws {
        let text = """
        #EXTM3U
        #EXTINF:4,
        #EXT-X-BYTERANGE:1000@200
        all.aac
        #EXTINF:4,
        #EXT-X-BYTERANGE:500
        all.aac
        """
        let p = try HLSAudio.mediaPlaylist(text, url: base)
        XCTAssertEqual(p.segments.map(\.byteRange), [200..<1200, 1200..<1700])
        XCTAssertFalse(p.isComplete)
    }

    func testEncryptedPlaylistIsRefused() {
        let text = "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n#EXTINF:4,\na.ts\n"
        XCTAssertThrowsError(try HLSAudio.mediaPlaylist(text, url: base)) {
            XCTAssertEqual($0 as? HLSAudio.Failure, .encrypted)
        }
    }

    func testAttributesWithCommasInQuotes() {
        let a = HLSAudio.attributes(#"#EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="avc1.4d401e,mp4a.40.2",AUDIO="aac""#)
        XCTAssertEqual(a["CODECS"], "avc1.4d401e,mp4a.40.2")
        XCTAssertEqual(a["AUDIO"], "aac")
    }

    // MARK: ADTS

    /// AAC-LC, 48 kHz, stereo.
    private let config = HLSAudio.AudioConfig(objectType: 2, frequencyIndex: 3, channels: 2)

    func testADTSHeader() {
        XCTAssertEqual(HLSAudio.adtsHeader(config, payloadLength: 10), [0xFF, 0xF1, 0x4C, 0x80, 0x02, 0x3F, 0xFC])
    }

    func testAudioSpecificConfig() throws {
        XCTAssertEqual(try HLSAudio.AudioConfig(audioSpecificConfig: [0x11, 0x90]), config)
        // HE-AAC v1, explicit: type 5, 24 kHz core, stereo, 48 kHz extension, core type 2.
        XCTAssertEqual(try HLSAudio.AudioConfig(audioSpecificConfig: [0x2B, 0x11, 0x88, 0x00]).objectType, 2)
    }

    /// Three ADTS frames with different payloads.
    private var frames: Data {
        var d = Data()
        for (i, length) in [300, 7, 450].enumerated() {
            d.append(contentsOf: HLSAudio.adtsHeader(config, payloadLength: length))
            d.append(Data(repeating: UInt8(i + 1), count: length))
        }
        return d
    }

    func testTransportStream() throws {
        let ts = Self.transportStream(audio: frames)
        XCTAssertEqual(ts.count % 188, 0)
        XCTAssertEqual(try HLSAudio.adts(segment: ts), frames)
    }

    func testPackedAudioWithID3() throws {
        var packed = Data([0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 5]) + Data(repeating: 0, count: 5)
        packed.append(frames)
        XCTAssertEqual(try HLSAudio.adts(segment: packed), frames)
    }

    func testFragmentedMP4() throws {
        let samples = [Data(repeating: 0xA1, count: 300), Data(repeating: 0xB2, count: 7), Data(repeating: 0xC3, count: 450)]
        let initSegment = Self.mp4Init(trackID: 2)
        let segment = Self.mp4Segment(trackID: 2, samples: samples) + Self.mp4Segment(trackID: 2, samples: [samples[0]])
        var expected = Data()
        for s in samples + [samples[0]] {
            expected.append(contentsOf: HLSAudio.adtsHeader(config, payloadLength: s.count))
            expected.append(s)
        }
        XCTAssertEqual(try HLSAudio.adts(segment: segment, initSegment: initSegment), expected)
    }

    func testFragmentedMP4SkipsOtherTracks() throws {
        let segment = Self.mp4Segment(trackID: 1, samples: [Data(repeating: 1, count: 10)])
        XCTAssertEqual(try HLSAudio.adts(segment: segment, initSegment: Self.mp4Init(trackID: 2)), Data())
    }

    func testFragmentedMP4NeedsInit() {
        XCTAssertThrowsError(try HLSAudio.adts(segment: Self.mp4Segment(trackID: 1, samples: [Data([1])])))
    }

    // MARK: - Builders

    /// PAT, PMT (one ADTS stream on PID 0x101), then `audio` as one PES split over packets.
    static func transportStream(audio: Data) -> Data {
        func packet(pid: Int, start: Bool, counter: Int, payload: [UInt8]) -> [UInt8] {
            precondition(payload.count <= 184)
            var p: [UInt8] = [0x47, (start ? 0x40 : 0) | UInt8(pid >> 8), UInt8(pid & 0xFF)]
            let stuffing = 184 - payload.count
            if stuffing == 0 {
                p.append(0x10 | UInt8(counter & 0x0F))
            } else {
                p.append(0x30 | UInt8(counter & 0x0F))
                p.append(UInt8(stuffing - 1))
                if stuffing > 1 { p.append(0x00); p += [UInt8](repeating: 0xFF, count: stuffing - 2) }
            }
            return p + payload
        }
        let crc: [UInt8] = [0, 0, 0, 0]
        let pat: [UInt8] = [0x00, 0x00, 0xB0, 0x0D, 0x00, 0x01, 0xC1, 0x00, 0x00, 0x00, 0x01, 0xF0, 0x00] + crc
        let pmt: [UInt8] = [0x00, 0x02, 0xB0, 0x12, 0x00, 0x01, 0xC1, 0x00, 0x00, 0xE1, 0x01, 0xF0, 0x00,
                            0x0F, 0xE1, 0x01, 0xF0, 0x00] + crc
        var out = packet(pid: 0, start: true, counter: 0, payload: pat)
        out += packet(pid: 0x1000, start: true, counter: 0, payload: pmt)
        let pesHeader: [UInt8] = [0, 0, 1, 0xC0, 0, 0, 0x80, 0x80, 5, 0x21, 0, 1, 0, 1]
        var rest = pesHeader + [UInt8](audio)
        var counter = 0
        var first = true
        while !rest.isEmpty {
            let take = min(184, rest.count)
            out += packet(pid: 0x101, start: first, counter: counter, payload: Array(rest.prefix(take)))
            rest.removeFirst(take)
            first = false
            counter += 1
        }
        return Data(out)
    }

    static func box(_ type: String, _ content: [UInt8]) -> [UInt8] {
        let size = UInt32(content.count + 8)
        return be32(size) + Array(type.utf8) + content
    }

    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    /// A sound-only init segment: AAC-LC 48 kHz stereo on `trackID`.
    static func mp4Init(trackID: UInt32) -> Data {
        let tkhd = box("tkhd", [0, 0, 0, 7] + be32(0) + be32(0) + be32(trackID) + [UInt8](repeating: 0, count: 68))
        let hdlr = box("hdlr", be32(0) + be32(0) + Array("soun".utf8) + [UInt8](repeating: 0, count: 13))
        let decoderSpecific: [UInt8] = [0x05, 0x02, 0x11, 0x90]
        let decoderConfig: [UInt8] = [0x04, UInt8(13 + decoderSpecific.count), 0x40, 0x15, 0, 0, 0]
            + be32(128_000) + be32(128_000) + decoderSpecific
        let es: [UInt8] = [0x03, 0x80, 0x80, UInt8(3 + decoderConfig.count + 3), 0x00, 0x02, 0x00]
            + decoderConfig + [0x06, 0x01, 0x02]
        let esds = box("esds", be32(0) + es)
        let mp4a = box("mp4a", [UInt8](repeating: 0, count: 6) + [0, 1] + [UInt8](repeating: 0, count: 8)
                       + [0, 2, 0, 16, 0, 0, 0, 0] + be32(48_000 << 16) + esds)
        let stsd = box("stsd", be32(0) + be32(1) + mp4a)
        let minf = box("minf", box("stbl", stsd))
        let trak = box("trak", tkhd + box("mdia", hdlr + minf))
        let trex = box("trex", be32(0) + be32(trackID) + be32(1) + be32(1024) + be32(0) + be32(0))
        let moov = box("moov", box("mvhd", [UInt8](repeating: 0, count: 100)) + trak + box("mvex", trex))
        return Data(box("ftyp", Array("iso6".utf8) + be32(0)) + moov)
    }

    /// moof (default-base-is-moof, sizes in trun) + mdat.
    static func mp4Segment(trackID: UInt32, samples: [Data]) -> Data {
        func moof(dataOffset: UInt32) -> [UInt8] {
            let tfhd = box("tfhd", [0, 0x02, 0, 0] + be32(trackID))
            var trun = [0, 0, 0x02, 0x01] + be32(UInt32(samples.count)) + be32(dataOffset)
            for s in samples { trun += be32(UInt32(s.count)) }
            return box("moof", box("mfhd", be32(0) + be32(1)) + box("traf", tfhd + box("trun", trun)))
        }
        let size = UInt32(moof(dataOffset: 0).count)
        let mdat = box("mdat", samples.flatMap { [UInt8]($0) })
        return Data(moof(dataOffset: size + 8) + mdat)
    }
}
