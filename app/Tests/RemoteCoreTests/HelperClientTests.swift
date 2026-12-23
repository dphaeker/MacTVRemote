import Foundation
import XCTest

@testable import RemoteCore

final class HelperClientTests: XCTestCase {
    private func start(
        _ script: String,
        onState: @escaping @Sendable (DeviceState) -> Void = { _ in },
        onStop: @escaping @Sendable () -> Void = {}
    ) throws -> HelperClient {
        try HelperClient(
            command: HelperCommand(
                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                environment: [:]),
            onState: onState, onStop: onStop)
    }

    func testRepliesOutOfOrderReachTheRightCaller() async throws {
        let client = try start(
            #"""
            read a; read b
            echo '{"id":2,"result":[2]}'; echo '{"id":1,"result":[1]}'; cat >/dev/null
            """#)
        async let first: [Int] = client.call("one")
        async let second: [Int] = client.call("two")
        let sum = try await first + second
        XCTAssertEqual(sum.sorted(), [1, 2])
        client.stop()
    }

    func testErrorsAndEvents() async throws {
        let event = expectation(description: "state event")
        let client = try start(
            #"""
            read a
            echo 'not json'
            echo '{"event":"state","data":{"id":"x","connected":true,"power":"on","playing":null,"keyboard":true}}'
            echo '{"id":1,"error":{"code":"asleep","message":"Wake it."}}'; cat >/dev/null
            """#,
            onState: { state in
                XCTAssertTrue(state.keyboard)
                event.fulfill()
            })
        do {
            try await client.send("press")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? HelperError, HelperError(code: "asleep", message: "Wake it."))
        }
        await fulfillment(of: [event], timeout: 5)
        client.stop()
    }

    func testAHelperThatDiesFailsWaitingAndLaterRequests() async throws {
        let stopped = expectation(description: "stopped")
        let client = try start("read a; exit 1", onStop: { stopped.fulfill() })
        do {
            try await client.send("scan")
            XCTFail("expected an error")
        } catch { XCTAssertEqual(error as? HelperError, .stopped) }
        await fulfillment(of: [stopped], timeout: 5)
        do {
            try await client.send("scan")
            XCTFail("expected an error")
        } catch { XCTAssertEqual(error as? HelperError, .stopped) }
    }

    /// Runs the actual Python helper when HELPER_PYTHON names an interpreter
    /// that has its requirements installed.
    func testRealHelper() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let python = environment["HELPER_PYTHON"] else {
            throw XCTSkip("HELPER_PYTHON is not set")
        }
        let helper = URL(fileURLWithPath: #filePath)
            .appendingPathComponent("../../../../helper").standardized.path
        let data = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: data) }
        let stopped = expectation(description: "stopped")
        let client = try HelperClient(
            command: HelperCommand(
                executable: URL(fileURLWithPath: python),
                arguments: ["-m", "remote_helper", "--data-dir", data.path],
                environment: ["PYTHONPATH": "\(helper):\(helper)/vendor"]),
            onState: { _ in }, onStop: { stopped.fulfill() })
        let before: PSNStatus = try await client.call("psn_status")
        XCTAssertFalse(before.signedIn)
        try await client.send("psn_save", ["value": "1234567890123456789"])
        let after: PSNStatus = try await client.call("psn_status")
        XCTAssertTrue(after.signedIn)
        do {
            try await client.send("press", ["device": "ps5:1", "button": "up"])
            XCTFail("expected an error")
        } catch { XCTAssertEqual((error as? HelperError)?.code, "not_paired") }
        client.stop()
        await fulfillment(of: [stopped], timeout: 10)
    }
}
