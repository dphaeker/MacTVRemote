import RemoteCore
import SwiftUI

struct RemoteView: View {
    let model: RemoteModel
    let device: Device
    @State private var text = ""
    @State private var showingApps = false
    @FocusState private var remoteFocused: Bool

    private var state: DeviceState? { model.states[device.id] }
    private var isBusy: Bool { model.busy.contains(device.id) }
    private var isOn: Bool { model.power(of: device) == .on }

    var body: some View {
        VStack(spacing: 22) {
            header
            if let playing = state?.playing { NowPlayingView(playing: playing) }
            Spacer(minLength: 0)
            DirectionPad(press: press)
            if device.kind == .ps5 { ps5Buttons } else { appleTVButtons }
            Spacer(minLength: 0)
            if state?.keyboard == true { typing }
            Text(shortcuts).font(.caption).foregroundStyle(.secondary)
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

    private var appleTVButtons: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                key("Back", "chevron.backward", .back)
                key("Home", "tv", .home)
                key("Control Center", "switch.2", .controlCenter)
            }
            HStack(spacing: 14) {
                key("Back 10 Seconds", "gobackward.10", .skipBackward)
                key("Play or Pause", "playpause.fill", .playPause)
                key("Forward 10 Seconds", "goforward.10", .skipForward)
            }
            HStack(spacing: 14) {
                key("Volume Down", "speaker.minus.fill", .volumeDown)
                key("Volume Up", "speaker.plus.fill", .volumeUp)
            }
        }
    }

    private var ps5Buttons: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                key("Square", "square", .square)
                key("Triangle", "triangle", .triangle)
                key("Circle (Back)", "circle", .back)
                key("Cross (Select)", "xmark", .select)
            }
            HStack(spacing: 14) {
                key("Create", "square.and.arrow.up", .create)
                key("Home", "house.fill", .home)
                key("Control Center", "switch.2", .controlCenter)
                key("Options", "line.3.horizontal", .options)
            }
            HStack(spacing: 14) {
                textKey("L2", .l2)
                textKey("L1", .l1)
                key("Touchpad", "hand.point.up.left", .touchpad)
                textKey("R1", .r1)
                textKey("R2", .r2)
            }
        }
    }

    private var typing: some View {
        HStack {
            TextField("Type on \(device.name)", text: $text)
                .textFieldStyle(.roundedBorder)
                .onSubmit(sendText)
            Button("Send", action: sendText)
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
        device.kind == .ps5
            ? "Arrow keys move · Return selects · Esc goes back · H goes home"
            : "Arrow keys move · Return selects · Esc goes back · Space plays or pauses · H goes home"
    }

    // MARK: Actions

    private func key(_ label: String, _ symbol: String, _ button: RemoteButton) -> some View {
        keyShape(label, button) { Image(systemName: symbol) }
    }

    private func textKey(_ label: String, _ button: RemoteButton) -> some View {
        keyShape(label, button) { Text(label) }
    }

    private func keyShape<Face: View>(
        _ label: String, _ button: RemoteButton, @ViewBuilder face: @escaping () -> Face
    ) -> some View {
        HoldableButton(
            label: label, tap: { press(button, false) }, hold: { press(button, true) }
        ) {
            face()
                .font(.system(size: 17, weight: .medium))
                .frame(width: 48, height: 40)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 11))
        }
    }

    private func press(_ button: RemoteButton, _ hold: Bool) {
        remoteFocused = true
        Task { await model.press(button, hold: hold, on: device) }
    }

    private func sendText() {
        let value = text
        text = ""
        remoteFocused = true
        Task { await model.type(value, on: device) }
    }

    private func handleKey(_ key: KeyPress) -> KeyPress.Result {
        guard key.modifiers.subtracting([.numericPad, .function]).isEmpty else { return .ignored }
        switch key.key {
        case .upArrow: press(.up, false)
        case .downArrow: press(.down, false)
        case .leftArrow: press(.left, false)
        case .rightArrow: press(.right, false)
        default:
            // Only arrows repeat: holding Return shouldn't open things over and over.
            guard key.phase == .down else { return .handled }
            switch key.key {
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

/// Four arrows around a select button.
private struct DirectionPad: View {
    let press: (RemoteButton, Bool) -> Void

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            arrow("Up", "chevron.up", .up).offset(y: -76)
            arrow("Down", "chevron.down", .down).offset(y: 76)
            arrow("Left", "chevron.left", .left).offset(x: -76)
            arrow("Right", "chevron.right", .right).offset(x: 76)
            HoldableButton(
                label: "Select", tap: { press(.select, false) }, hold: { press(.select, true) }
            ) {
                Circle().fill(.background).shadow(radius: 1).frame(width: 88, height: 88)
            }
        }
        .frame(width: 216, height: 216)
    }

    private func arrow(_ label: String, _ symbol: String, _ button: RemoteButton) -> some View {
        HoldableButton(
            label: label, tap: { press(button, false) }, hold: { press(button, true) }
        ) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: 60, height: 60)
                .contentShape(Rectangle())
        }
    }
}

/// A button that does something else when held for half a second.
private struct HoldableButton<Content: View>: View {
    let label: String
    let tap: () -> Void
    let hold: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var held = false

    var body: some View {
        Button {
            // The click that ends a hold isn't a tap as well.
            if !held { tap() }
            held = false
        } label: {
            content()
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                held = true
                hold()
            }
        )
        // Letting go outside the button never reaches the action above.
        .onHover { inside in if !inside { held = false } }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAction(named: "Hold", hold)
    }
}
