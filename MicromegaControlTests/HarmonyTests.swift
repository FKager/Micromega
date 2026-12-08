import XCTest
@testable import MicromegaControl

final class HarmonyTests: XCTestCase {

    /// Shape of one device in the hub's "engine?config" answer.
    private let deviceJSON = """
    {"id":"60012345","label":"Micromega Verstärker","manufacturer":"Micromega","model":"M-One","type":"Amplifier",
     "controlGroup":[
      {"name":"Power","function":[{"name":"PowerToggle","label":"Power Toggle",
        "action":"{\\"command\\":\\"PowerToggle\\",\\"type\\":\\"IRCommand\\",\\"deviceId\\":\\"60012345\\"}"}]},
      {"name":"Volume","function":[
        {"name":"Mute","label":"Mute","action":"{\\"command\\":\\"Mute\\",\\"type\\":\\"IRCommand\\",\\"deviceId\\":\\"60012345\\"}"},
        {"name":"VolumeDown","label":"Volume Down","action":"{\\"command\\":\\"VolumeDown\\",\\"type\\":\\"IRCommand\\",\\"deviceId\\":\\"60012345\\"}"},
        {"name":"VolumeUp","label":"Volume Up","action":"{\\"command\\":\\"VolumeUp\\",\\"type\\":\\"IRCommand\\",\\"deviceId\\":\\"60012345\\"}"}]}
     ]}
    """

    func testParsesDeviceWithCommands() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(deviceJSON.utf8)) as? [String: Any])
        let device = try XCTUnwrap(HarmonyHub.device(from: object))
        XCTAssertEqual(device.id, "60012345")
        XCTAssertTrue(device.looksLikeMicromega)
        XCTAssertEqual(device.groups.map(\.name), ["Power", "Volume"])
        XCTAssertEqual(device.volumeUp?.label, "Volume Up")
        XCTAssertEqual(device.mute?.name, "Mute")
        XCTAssertEqual(device.powerToggle?.name, "PowerToggle")
        // The action is passed back to the hub unchanged when sending.
        let action = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(device.volumeDown!.action.utf8)) as? [String: String])
        XCTAssertEqual(action["command"], "VolumeDown")
        XCTAssertEqual(action["deviceId"], "60012345")
    }

    func testNumericDeviceIDAndOtherDevices() throws {
        let device = try XCTUnwrap(HarmonyHub.device(from: ["id": 42, "label": "Fernseher", "manufacturer": "Samsung"]))
        XCTAssertEqual(device.id, "42")
        XCTAssertFalse(device.looksLikeMicromega)
        XCTAssertNil(device.volumeUp)
    }
}
