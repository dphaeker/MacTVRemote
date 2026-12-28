import Foundation
import XCTest

@testable import RemoteCore

/// Answers requests from a table of canned replies and records what was asked.
final class ScriptedHelper: HelperConnection, @unchecked Sendable {
    var replies: [String: Result<String, HelperError>] = [:]
    private(set) var requests: [(method: String, params: [String: any Sendable])] = []

    func request(_ method: String, _ params: [String: any Sendable]) async throws -> Data {
        requests.append((method, params))
        return Data(try (replies[method] ?? .success("null")).get().utf8)
    }

    var methods: [String] { requests.map(\.method) }
}

@MainActor
final class RemoteModelTests: XCTestCase {
    private let helper = ScriptedHelper()
    private let tv = """
        {"id":"appletv:1","kind":"appletv","name":"Living Room","model":"Apple TV 4K",
         "address":"192.0.2.4","paired":%@,"power":"unknown","online":true}
        """
    private let ps5 = """
        {"id":"ps5:1","kind":"ps5","name":"Den","model":"PlayStation 5",
         "address":"192.0.2.5","paired":false,"power":"on","online":true}
        """

    private func scanned(_ devices: String...) async -> RemoteModel {
        let model = RemoteModel()
        model.connection = helper
        helper.replies["scan"] = .success("[\(devices.joined(separator: ","))]")
        await model.scan()
        return model
    }

    private var pairedTV: String { tv.replacingOccurrences(of: "%@", with: "true") }
    private var newTV: String { tv.replacingOccurrences(of: "%@", with: "false") }
    private let connected = """
        {"id":"appletv:1","connected":true,"power":"on","playing":null,"keyboard":false}
        """

    func testScanSelectsThePairedDevice() async {
        let model = await scanned(ps5, pairedTV)
        XCTAssertEqual(model.selection, "appletv:1")
        XCTAssertEqual(model.devices.count, 2)
    }

    func testConnectLoadsApps() async {
        let model = await scanned(pairedTV)
        helper.replies["connect"] = .success(connected)
        helper.replies["apps"] = .success(#"[{"id":"com.a","name":"Alpha"}]"#)
        await model.connect(model.devices[0])
        XCTAssertEqual(model.power(of: model.devices[0]), .on)
        XCTAssertEqual(model.apps["appletv:1"]?.first?.name, "Alpha")
        XCTAssertTrue(model.busy.isEmpty)
    }

    func testPairingAppleTVThenSkippingNowPlaying() async {
        let model = await scanned(newTV)
        let device = model.devices[0]
        helper.replies["pair_begin"] = .success(#"{"digits":4}"#)
        await model.beginPairing(device)
        XCTAssertEqual(model.pairing, .code(digits: 4, service: nil))
        helper.replies["pair_finish"] = .success(#"{"next":"airplay"}"#)
        await model.finishPairing(device, code: "1234")
        XCTAssertEqual(model.pairing, .offerNowPlaying)
        helper.replies["connect"] = .success(connected)
        await model.completePairing(device)
        XCTAssertEqual(model.pairing, .idle)
        XCTAssertTrue(model.devices[0].paired)
        XCTAssertEqual(model.states["appletv:1"]?.connected, true)
    }

    func testWrongCodeReturnsToTheStart() async {
        let model = await scanned(newTV)
        helper.replies["pair_finish"] = .failure(HelperError(code: "wrong_pin", message: "No."))
        await model.finishPairing(model.devices[0], code: "0000")
        XCTAssertEqual(model.pairing, .idle)
        XCTAssertEqual(model.pairingError, "No.")
        XCTAssertFalse(model.devices[0].paired)
    }

    func testCancellingTheOtherWayToPairLeavesTheDeviceUnpaired() async {
        let model = await scanned(tv.replacingOccurrences(of: "%@", with: "false"))
        helper.replies["pair_begin"] = .success(#"{"digits":4}"#)
        await model.pairAnotherWay(model.devices[0])
        XCTAssertEqual(model.pairing, .code(digits: 4, service: "airplay_first"))
        await model.cancelPairing(model.devices[0])
        XCTAssertFalse(model.devices[0].paired)
    }

    func testCancellingTheOptionalStepKeepsTheDevicePaired() async {
        let model = await scanned(newTV)
        helper.replies["pair_begin"] = .success(#"{"digits":4}"#)
        await model.beginPairing(model.devices[0], service: "airplay")
        await model.cancelPairing(model.devices[0])
        XCTAssertTrue(model.devices[0].paired)
    }

    func testPS5AsksForAnAccountFirst() async {
        let model = await scanned(ps5)
        let device = model.devices[0]
        helper.replies["psn_status"] = .success(
            #"{"signed_in":false,"login_url":"https://example.com/login"}"#)
        await model.beginPairing(device)
        XCTAssertEqual(model.pairing, .signIn(URL(string: "https://example.com/login")!))
        XCTAssertFalse(helper.methods.contains("pair_begin"))

        helper.replies["psn_save"] = .failure(HelperError(code: "bad_account", message: "No."))
        await model.saveAccount("nope", for: device)
        XCTAssertEqual(model.pairing, .signIn(URL(string: "https://example.com/login")!))

        helper.replies["psn_save"] = .success("null")
        helper.replies["psn_status"] = .success(
            #"{"signed_in":true,"login_url":"https://example.com/login"}"#)
        helper.replies["pair_begin"] = .success(#"{"digits":8}"#)
        await model.saveAccount("123", for: device)
        XCTAssertEqual(model.pairing, .code(digits: 8, service: nil))
    }

    func testAddingByAddressKeepsOtherDevices() async {
        let model = await scanned(pairedTV)
        helper.replies["scan"] = .success("[\(ps5)]")
        await model.scan(address: "192.0.2.5")
        XCTAssertEqual(model.devices.map(\.name), ["Den", "Living Room"])
        XCTAssertEqual(model.selection, "ps5:1")

        helper.replies["scan"] = .success("[]")
        await model.scan(address: "192.0.2.9")
        XCTAssertEqual(model.devices.count, 2)
        XCTAssertNotNil(model.errorMessage)
    }

    func testAFailedPressIsShown() async {
        let model = await scanned(pairedTV)
        helper.replies["press"] = .failure(HelperError(code: "failed", message: "Lost."))
        await model.press(.volumeUp, hold: true, on: model.devices[0])
        XCTAssertEqual(model.errorMessage, "Lost.")
        XCTAssertEqual(helper.requests.last?.params["button"] as? String, "volume_up")
        XCTAssertEqual(helper.requests.last?.params["action"] as? String, "hold")
    }

    private func typing(_ text: String, keyboard: Bool = true) -> DeviceState {
        DeviceState(
            id: "appletv:1", connected: true, power: .on, playing: nil, keyboard: keyboard,
            text: text)
    }

    func testKeysEditTheOpenTextField() async throws {
        let model = await scanned(pairedTV)
        let device = model.devices[0]
        XCTAssertFalse(model.typeKey("a", on: device), "no text field is open")
        model.receive(typing("se"))
        XCTAssertTrue(model.typeKey("v", on: device))
        XCTAssertTrue(model.typeKey(" ", on: device))
        XCTAssertTrue(model.typeKey("\u{7F}", on: device))
        XCTAssertFalse(model.typeKey("\u{F700}", on: device), "an arrow key")
        XCTAssertFalse(model.typeKey("\r", on: device))
        XCTAssertFalse(model.typeKey("\u{1B}", on: device))
        // A late echo from the device doesn't undo typing.
        model.receive(typing("se"))
        XCTAssertEqual(model.typed[device.id], "sev")
        for _ in 0..<1000 where helper.requests.last?.params["text"] as? String != "sev" {
            await Task.yield()
        }
        XCTAssertEqual(helper.requests.last?.params["text"] as? String, "sev")
        model.receive(typing("", keyboard: false))
        XCTAssertNil(model.typed[device.id])
        XCTAssertFalse(model.typeKey("a", on: device))
    }
}
