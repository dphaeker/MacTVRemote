import Foundation
import Observation

/// Everything the windows show, and every action they can take.
@MainActor
@Observable
public final class RemoteModel {
    public enum PairingStep: Equatable, Sendable {
        case idle
        /// The PS5 needs a PlayStation account before it will accept a code.
        case signIn(URL)
        case starting
        case code(digits: Int, service: String?)
        case checking
        /// Paired; a second code would also turn on now-playing details.
        case offerNowPlaying
    }

    public private(set) var devices: [Device] = []
    public private(set) var states: [Device.ID: DeviceState] = [:]
    public private(set) var apps: [Device.ID: [TVApp]] = [:]
    /// What's in the text field that's open on each device.
    public private(set) var typed: [Device.ID: String] = [:]
    public private(set) var scanning = false
    public private(set) var hasScanned = false
    /// Devices with a connection or power change in progress.
    public private(set) var busy: Set<Device.ID> = []
    public private(set) var pairing: PairingStep = .idle
    private var pairingDevice: Device.ID?
    public var pairingError: String?
    public var errorMessage: String?
    public var selection: Device.ID?

    @ObservationIgnored private var sending: Set<Device.ID> = []
    @ObservationIgnored public var connection: (any HelperConnection)?

    public init() {}

    public var selectedDevice: Device? {
        devices.first { $0.id == selection }
    }

    public func power(of device: Device) -> PowerState {
        if let state = states[device.id], state.power != .unknown { return state.power }
        return device.power
    }

    /// True while a device is on any pairing step, including the optional one
    /// that comes after it's already usable.
    public func isPairing(_ device: Device) -> Bool {
        pairing != .idle && pairingDevice == device.id
    }

    public func receive(_ state: DeviceState) {
        apply(state)
    }

    private func apply(_ state: DeviceState) {
        // Only take the device's text when a field opens. After that it echoes
        // what was typed here, sometimes late.
        if !state.keyboard {
            typed[state.id] = nil
        } else if states[state.id]?.keyboard != true {
            typed[state.id] = state.text ?? ""
        }
        states[state.id] = state
    }

    public func helperStopped() {
        states = [:]
        typed = [:]
        busy = []
        errorMessage = HelperError.stopped.message
    }

    // MARK: Finding devices

    public func scan(address: String? = nil) async {
        guard !scanning else { return }
        scanning = true
        defer {
            scanning = false
            hasScanned = true
        }
        do {
            let found: [Device] = try await helper().call(
                "scan", address.map { ["address": $0] } ?? [:])
            if let address {
                // Asking one address says nothing about the other devices.
                let known = Set(devices.map(\.id))
                let answered = found.filter(\.online)
                devices.removeAll { device in answered.contains { $0.id == device.id } }
                devices += answered + found.filter { !$0.online && !known.contains($0.id) }
                devices.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                if let first = answered.first {
                    selection = first.id
                } else {
                    errorMessage = "No Apple TV or PS5 answered at \(address)."
                }
            } else {
                devices = found
            }
            if selectedDevice == nil {
                selection = (devices.first { $0.paired } ?? devices.first)?.id
            }
        } catch {
            show(error)
        }
    }

    // MARK: Pairing

    public func beginPairing(_ device: Device, service: String? = nil) async {
        pairingError = nil
        pairingDevice = device.id
        pairing = .starting
        do {
            if device.kind == .ps5 {
                let account: PSNStatus = try await helper().call("psn_status")
                guard account.signedIn else {
                    pairing = .signIn(account.loginURL)
                    return
                }
            }
            var params: [String: any Sendable] = ["device": device.id]
            if let service { params["service"] = service }
            let prompt: PairingPrompt = try await helper().call("pair_begin", params)
            pairing = .code(digits: prompt.digits, service: service)
        } catch {
            pairing = .idle
            pairingError = error.localizedDescription
        }
    }

    /// Ask an Apple TV that never showed its code to show one another way.
    public func pairAnotherWay(_ device: Device) async {
        await beginPairing(device, service: "airplay_first")
    }

    public func saveAccount(_ value: String, for device: Device) async {
        let step = pairing
        pairingError = nil
        pairing = .checking
        do {
            try await helper().send("psn_save", ["value": value])
            await beginPairing(device)
        } catch {
            pairing = step
            pairingError = error.localizedDescription
        }
    }

    public func finishPairing(_ device: Device, code: String) async {
        pairingError = nil
        pairing = .checking
        do {
            let result: PairingResult = try await helper().call(
                "pair_finish", ["device": device.id, "pin": code])
            if result.next == "airplay" {
                pairing = .offerNowPlaying
            } else {
                await completePairing(device)
            }
        } catch {
            pairing = .idle
            pairingError = error.localizedDescription
        }
    }

    /// Show the remote. Also used to skip the now-playing step.
    public func completePairing(_ device: Device) async {
        pairing = .idle
        pairingError = nil
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index].paired = true
            await connect(devices[index])
        }
    }

    public func cancelPairing(_ device: Device) async {
        guard isPairing(device) else { return }
        // Backing out of the optional second step still leaves a paired device.
        let alreadyPaired: Bool
        switch pairing {
        case .offerNowPlaying, .code(_, service: "airplay"): alreadyPaired = true
        default: alreadyPaired = false
        }
        pairing = .idle
        pairingError = nil
        try? await helper().send("pair_cancel", ["device": device.id])
        if alreadyPaired, let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index].paired = true
        }
    }

    // MARK: Control

    public func connect(_ device: Device) async {
        guard device.paired, states[device.id]?.connected != true else { return }
        await whileBusy(device) {
            let state: DeviceState = try await self.helper().call(
                "connect", ["device": device.id])
            self.apply(state)
        }
        if device.kind == .appleTV, states[device.id]?.connected == true {
            await loadApps(device)
        }
    }

    public func press(_ button: RemoteButton, hold: Bool = false, on device: Device) async {
        await attempt {
            try await self.helper().send(
                "press",
                [
                    "device": device.id, "button": button.rawValue,
                    "action": hold ? "hold" : "tap",
                ])
        }
    }

    public func setPower(_ on: Bool, for device: Device) async {
        await whileBusy(device) {
            try await self.helper().send("power", ["device": device.id, "on": on])
        }
    }

    /// Make the device's open text field say `text`. While one change is on its
    /// way, later ones are combined, so fast typing doesn't fall behind.
    public func type(_ text: String, on device: Device) async {
        guard states[device.id]?.keyboard == true else { return }
        typed[device.id] = text
        guard !sending.contains(device.id) else { return }
        sending.insert(device.id)
        defer { sending.remove(device.id) }
        var sent: String?
        while let latest = typed[device.id], latest != sent {
            do {
                try await helper().send("text", ["device": device.id, "text": latest])
            } catch {
                show(error)
                return
            }
            sent = latest
        }
    }

    /// Apply a key press to the open text field. Returns false if the key
    /// doesn't type anything.
    public func typeKey(_ characters: String, on device: Device) -> Bool {
        guard let text = typed[device.id], let edited = Self.edit(text, with: characters) else {
            return false
        }
        // Set it now, so the next key press builds on this one.
        typed[device.id] = edited
        Task { await type(edited, on: device) }
        return true
    }

    nonisolated static func edit(_ text: String, with characters: String) -> String? {
        if characters == "\u{7F}" || characters == "\u{08}" { return String(text.dropLast()) }
        let types = !characters.isEmpty && characters.unicodeScalars.allSatisfy { scalar in
            // Function and arrow keys arrive as private-use characters.
            !(0xF700...0xF8FF).contains(scalar.value)
                && scalar.properties.generalCategory != .control
        }
        return types ? text + characters : nil
    }

    /// Press Done on the PS5's on-screen keyboard.
    public func finishTyping(on device: Device) async {
        guard device.kind == .ps5 else { return }
        await attempt {
            try await self.helper().send("text_done", ["device": device.id])
        }
    }

    public func launch(_ app: TVApp, on device: Device) async {
        await attempt {
            try await self.helper().send("launch", ["device": device.id, "app": app.id])
        }
    }

    public func forget(_ device: Device) async {
        await attempt {
            try await self.helper().send("forget", ["device": device.id])
            self.states[device.id] = nil
            self.apps[device.id] = nil
            self.typed[device.id] = nil
            if let index = self.devices.firstIndex(where: { $0.id == device.id }) {
                self.devices[index].paired = false
            }
        }
    }

    private func loadApps(_ device: Device) async {
        // The remote works without the app list, so a failure isn't worth an alert.
        apps[device.id] = try? await helper().call("apps", ["device": device.id])
    }

    // MARK: Helpers

    private func helper() throws -> any HelperConnection {
        guard let connection else { throw HelperError.stopped }
        return connection
    }

    private func attempt(_ work: () async throws -> Void) async {
        do { try await work() } catch { show(error) }
    }

    private func whileBusy(_ device: Device, _ work: () async throws -> Void) async {
        busy.insert(device.id)
        defer { busy.remove(device.id) }
        await attempt(work)
    }

    private func show(_ error: Error) {
        errorMessage = error.localizedDescription
    }
}
