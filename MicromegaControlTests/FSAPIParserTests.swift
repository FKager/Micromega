import XCTest
@testable import MicromegaControl

final class FSAPIParserTests: XCTestCase {
    private func parse(_ xml: String) throws -> FSAPIResponse {
        try FSXMLParser().parse(data: Data(xml.utf8))
    }

    func testSessionResponse() throws {
        let r = try parse("<fsapiResponse><status>FS_OK</status><sessionId>1234567</sessionId></fsapiResponse>")
        XCTAssertEqual(r.status, "FS_OK")
        XCTAssertEqual(r.sessionId, "1234567")
    }

    func testIntegerValue() throws {
        let r = try parse("<fsapiResponse><status>FS_OK</status><value><u8>17</u8></value></fsapiResponse>")
        XCTAssertEqual(r.value?.int, 17)
    }

    func testStringValueWithEntities() throws {
        let r = try parse("<fsapiResponse><status>FS_OK</status><value><c8_array>Rock &amp; Roll</c8_array></value></fsapiResponse>")
        XCTAssertEqual(r.value?.string, "Rock & Roll")
    }

    func testValidModesList() throws {
        let xml = """
        <fsapiResponse><status>FS_OK</status>
        <item key="0"><field name="id"><c8_array>IR</c8_array></field><field name="selectable"><u8>1</u8></field><field name="label"><c8_array>Internet radio</c8_array></field></item>
        <item key="1"><field name="id"><c8_array>MP</c8_array></field><field name="selectable"><u8>0</u8></field><field name="label"><c8_array>Hidden</c8_array></field></item>
        <listend/></fsapiResponse>
        """
        let r = try parse(xml)
        XCTAssertEqual(r.listItems.count, 2)
        XCTAssertEqual(r.listItems[0].id, 0)
        XCTAssertEqual(r.listItems[0].label, "Internet radio")
        XCTAssertTrue(r.listItems[0].isSelectable)
        XCTAssertFalse(r.listItems[1].isSelectable)
        XCTAssertNil(r.value)
    }

    func testErrorStatus() throws {
        let r = try parse("<fsapiResponse><status>FS_NODE_DOES_NOT_EXIST</status></fsapiResponse>")
        XCTAssertEqual(r.status, "FS_NODE_DOES_NOT_EXIST")
    }
}

@MainActor
final class ManualEntryTests: XCTestCase {
    private func device(_ ip: String, port: String = "80") -> Device? {
        let vm = DiscoveryViewModel()
        vm.manualIP = ip
        vm.manualPort = port
        return vm.buildManualDevice()
    }

    func testPlainIP() {
        let d = device("192.168.1.42")
        XCTAssertEqual(d?.host, "192.168.1.42")
        XCTAssertEqual(d?.port, 80)
    }

    func testHostWithPortAndScheme() {
        let d = device(" http://192.168.1.42:2244/ ")
        XCTAssertEqual(d?.host, "192.168.1.42")
        XCTAssertEqual(d?.port, 2244)
    }

    func testInvalid() {
        XCTAssertNil(device(""))
        XCTAssertNil(device("192.168.1.42", port: "99999"))
    }
}
