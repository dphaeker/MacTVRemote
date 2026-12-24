import RemoteCore
import SwiftUI

struct RemoteView: View {
    let model: RemoteModel
    let device: Device
    @State private var showingApps = false
    @FocusState private var remoteFocused: Bool

    private var state: DeviceState? { model.states[device.id] }
    private var isBusy: Bool { model.busy.contains(device.id) }
    private var isOn: Bool { model.power(of: device) == .on }

    var body: some View {
        VStack(spacing: 14) {
            header
            if let playing = state?.playing { NowPlayingView(playing: playing) }
            Spacer(minLength: 0)
            if device.kind == .ps5 {
                DualSenseLayout(press: press)
            } else {
                SiriRemoteLayout(press: press)
            }
            Spacer(minLength: 0)
            if state?.keyboard == true { typing }
            Text(shortcuts).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(device.name)
        .focusable()
        .focusEffectDisabled()
        .focused($remoteFocused)
        .onKeyPress(phases: [.down, .repeat], action: handleKey)
        .task {
            remoteFocused = true
            await model.connect(device)
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(state?.connected == true ? Color.green : Color.secondary)
                .frame(width: 8, height: 8)
            Text(status).foregroundStyle(.secondary)
            if isBusy { ProgressView().controlSize(.small) }
            Spacer()
            if device.kind == .appleTV {
                Button("Apps", systemImage: "square.grid.2x2") { showingApps = true }
                    .disabled((model.apps[device.id] ?? []).isEmpty)
                    .popover(isPresented: $showingApps) { appList }
            }
            Button(powerLabel, systemImage: "power") {
                Task { await model.setPower(!isOn, for: device) }
            }
            .disabled(isBusy)
        }
    }

    private var status: String {
        if isBusy { return isOn ? "Working…" : "Connecting…" }
        if state?.connected == true { return "Connected" }
        switch model.power(of: device) {
        case .rest: return "In rest mode"
        case .off: return "Off"
        default: return "Not connected"
        }
    }

    private var powerLabel: String {
        if isOn { return device.kind == .ps5 ? "Rest Mode" : "Sleep" }
        return "Turn On"
    }

    private var typing: some View {
        HStack {
            Image(systemName: "keyboard").foregroundStyle(.secondary)
            TextField(
                "Start typing",
                text: Binding(
                    get: { model.typed[device.id] ?? "" },
                    set: { value in Task { await model.type(value, on: device) } })
            )
            .textFieldStyle(.roundedBorder)
            .onSubmit(finishTyping)
            if device.kind == .ps5 { Button("Done", action: finishTyping) }
        }
        .frame(maxWidth: 380)
    }

    private var appList: some View {
        List(model.apps[device.id] ?? []) { app in
            Button(app.name ?? app.id) {
                showingApps = false
                Task { await model.launch(app, on: device) }
            }
            .buttonStyle(.plain)
        }
        .frame(width: 240, height: 320)
    }

    private var shortcuts: String {
        if state?.keyboard == true {
            return device.kind == .ps5
                ? "Type and it appears on your TV · Return is Done · Esc goes back"
                : "Type and it appears on your TV · Arrow keys still move · Esc goes back"
        }
        return device.kind == .ps5
            ? "Arrow keys move · Return selects · Esc goes back · H goes home"
            : "Arrow keys move · Return selects · Esc goes back · Space plays or pauses · H goes home"
    }

    // MARK: Actions

    private func press(_ button: RemoteButton, _ hold: Bool) {
        remoteFocused = true
        Task { await model.press(button, hold: hold, on: device) }
    }

    private func finishTyping() {
        remoteFocused = true
        Task { await model.finishTyping(on: device) }
    }

    private func handleKey(_ key: KeyPress) -> KeyPress.Result {
        guard key.modifiers.isDisjoint(with: [.command, .control, .option]) else {
            return .ignored
        }
        switch key.key {
        case .upArrow: press(.up, false)
        case .downArrow: press(.down, false)
        case .leftArrow: press(.left, false)
        case .rightArrow: press(.right, false)
        default:
            // While a text field is open on the device, letters go there.
            if model.typeKey(key.characters, on: device) { return .handled }
            // Only arrows repeat: holding Return shouldn't open things over and over.
            guard key.phase == .down else { return .handled }
            switch key.key {
            case .return where state?.keyboard == true && device.kind == .ps5: finishTyping()
            case .return: press(.select, false)
            case .escape: press(.back, false)
            case .space where device.kind == .appleTV: press(.playPause, false)
            case "h": press(.home, false)
            default: return .ignored
            }
        }
        return .handled
    }
}

private struct NowPlayingView: View {
    let playing: NowPlaying

    private var details: String {
        [playing.artist, playing.title == nil ? nil : playing.app]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: playing.paused ? "pause.fill" : "play.fill")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(playing.title ?? playing.app ?? "Playing").fontWeight(.medium)
                if !details.isEmpty {
                    Text(details).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .frame(maxWidth: 380)
    }
}
