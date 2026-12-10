import XCTest
@testable import MicromegaControl

final class ArchiveTests: XCTestCase {

    /// Shortened real answer of audioapi.orf.at/oe1/api/json/current/broadcasts/20261203.
    private let day = """
    [{"href":"https://audioapi.orf.at/oe1/api/json/4.0/broadcast/851904/20261203","station":"oe1",
      "title":"Große Operngeste","subtitle":"<p>Marjana Lipovsek &amp; mehr</p>",
      "scheduledStartISO":"2026-12-03T14:05:00+01:00","scheduledEndISO":"2026-12-03T15:30:00+01:00",
      "isOnDemand":true},
     {"href":"https://audioapi.orf.at/oe1/api/json/4.0/broadcast/851905/20261203","station":"oe1",
      "title":"Nachrichten","subtitle":null,
      "scheduledStartISO":"2026-12-03T15:30:00+01:00","scheduledEndISO":"2026-12-03T15:33:00+01:00",
      "isOnDemand":false}]
    """

    func testParsesDayList() throws {
        let list = try ORFArchive.parseDay(Data(day.utf8))
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0].title, "Große Operngeste")
        XCTAssertEqual(list[0].plainSubtitle, "Marjana Lipovsek & mehr")
        XCTAssertEqual(list[0].end.timeIntervalSince(list[0].start), 85 * 60)
        XCTAssertFalse(list[1].isOnDemand)
    }

    /// The list of the current week is wrapped per day.
    func testParsesWrappedDays() throws {
        let wrapped = #"[{"day":20261203,"dateISO":"2026-12-03T00:00:00+01:00","broadcasts":"# + day + "}]"
        XCTAssertEqual(try ORFArchive.parseDay(Data(wrapped.utf8)).count, 2)
    }

    func testDetailBecomesPlayItemWithHttpsRecording() throws {
        let broadcast = try ORFArchive.parseDay(Data(day.utf8))[0]
        let detail = """
        {"streams":[{"loopStreamId":"2026-12-03_1405_tl_51_7DaysThu24_3018573.mp3",
                     "start":1796303101000,"end":1796308216000}],
         "images":[{"versions":[{"path":"https://oe1.orf.at/i/header_retina/a.jpg","width":1750},
                                {"path":"https://oe1.orf.at/i/header/a.jpg","width":875},
                                {"path":"https://oe1.orf.at/i/square/a.jpg","width":100}]}]}
        """
        let items = try ORFArchive.parseDetail(Data(detail.utf8), broadcast: broadcast, station: .oe1)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].url.absoluteString,
                       "https://loopstream01.apa.at/?channel=oe1&id=2026-12-03_1405_tl_51_7DaysThu24_3018573.mp3")
        XCTAssertEqual(items[0].duration, 5115)
        XCTAssertEqual(items[0].artworkURL?.absoluteString, "https://oe1.orf.at/i/header/a.jpg")
        XCTAssertFalse(items[0].isRadio)
        XCTAssertTrue(StreamRelay.needsRelay(items[0].url))
    }

    func testSeveralPartsAreNumbered() throws {
        let broadcast = try ORFArchive.parseDay(Data(day.utf8))[0]
        let detail = #"{"streams":[{"loopStreamId":"a.mp3","start":0,"end":1000},{"loopStreamId":"b.mp3","start":1000,"end":2000}]}"#
        let items = try ORFArchive.parseDetail(Data(detail.utf8), broadcast: broadcast, station: .steiermark)
        XCTAssertEqual(items.map(\.title), ["Große Operngeste (1/2)", "Große Operngeste (2/2)"])
        XCTAssertEqual(items[1].url.absoluteString, "https://loopstreamoe2st.apa.at/?channel=oe2st&id=b.mp3")
    }

    func testDayKeyUsesViennaTime() {
        // 23:30 UTC on 2 December is already 3 December in Vienna.
        let date = Date(timeIntervalSince1970: 1796254200)
        XCTAssertEqual(ORFArchive.dayKey(date), "20261203")
    }

    func testThirtyDaysNewestFirst() {
        let days = ORFArchive.availableDays()
        XCTAssertEqual(days.count, 30)
        XCTAssertGreaterThan(days[0], days[1])
    }
}
