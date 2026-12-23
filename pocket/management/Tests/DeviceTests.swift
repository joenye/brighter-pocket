import XCTest
@testable import Tolkara_Management

final class DeviceTests: XCTestCase {
    func testParse() throws {
        let json = """
        {"result":{"devices":[
          {"hardwareProperties":{"udid":"SIM","platform":"iOS","reality":"simulated","deviceType":"iPad"},
           "deviceProperties":{"name":"Simulator"},"connectionProperties":{"pairingState":"paired","transportType":"sameMachine","tunnelState":"connected"}},
          {"hardwareProperties":{"udid":"PHONE","platform":"iOS","reality":"physical","deviceType":"iPhone","marketingName":"iPhone 16 Pro Max"},
           "deviceProperties":{"name":"Phone","osVersionNumber":"27.0","developerModeStatus":"disabled"},
           "connectionProperties":{"pairingState":"unpaired","transportType":"wired","tunnelState":"disconnected"}},
          {"hardwareProperties":{"udid":"IPAD","platform":"iOS","reality":"physical","deviceType":"iPad","marketingName":"iPad Pro 11-inch (M5)"},
           "deviceProperties":{"name":"iPad","osVersionNumber":"27.0.1","developerModeStatus":"enabled"},
           "connectionProperties":{"pairingState":"paired","transportType":"localNetwork","tunnelState":"disconnected"}},
          {"hardwareProperties":{"udid":"OLD","platform":"iOS","reality":"physical","deviceType":"iPad"},
           "deviceProperties":{"name":"Old iPad","developerModeStatus":"enabled"},
           "connectionProperties":{"pairingState":"paired","tunnelState":"unavailable"}},
          {"hardwareProperties":{"udid":"WATCH","platform":"watchOS","reality":"physical","deviceType":"appleWatch"}}
        ]}}
        """
        let devices = Devices.parse(Data(json.utf8))
        XCTAssertEqual(devices.map(\.id), ["IPAD", "PHONE", "OLD"])
        XCTAssertEqual(devices[0].osMajor, 27)
        XCTAssertEqual(devices[0].developerMode, true)
        XCTAssertTrue(devices[0].available && devices[0].paired && !devices[0].wired)
        XCTAssertFalse(devices[2].available)
        XCTAssertEqual(devices[1].developerMode, false)
        XCTAssertTrue(devices[1].wired && !devices[1].paired)
    }

    func testPocketOnTheDevice() {
        let apps = Data("""
        {"result":{"apps":[{"name":"Pocket","bundleIdentifier":"local.tolkara.abcde12345","builtByDeveloper":true},
                           {"name":"Tolkara","bundleIdentifier":"local.tolkara.mine","builtByDeveloper":true},
                           {"name":"Pocket","bundleIdentifier":"com.example.pocket","builtByDeveloper":false},
                           {"name":"Other","bundleIdentifier":"com.example.other","builtByDeveloper":true}]}}
        """.utf8)
        XCTAssertEqual(Devices.pockets(fromApps: apps, bundleID: "local.tolkara.abcde12345"), ["local.tolkara.abcde12345", "local.tolkara.mine"])
        XCTAssertEqual(Devices.pockets(fromApps: Data(#"{"result":{"apps":[]}}"#.utf8), bundleID: "x"), [])
        // Only an answer says Pocket is not there.
        XCTAssertNil(Devices.pockets(fromApps: Data(#"{"error":{"code":1}}"#.utf8), bundleID: "x"))
        XCTAssertNil(Devices.pockets(fromApps: Data(), bundleID: "x"))
    }
}
