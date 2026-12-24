import RemoteCore
import SwiftUI

/// Sends a button; the flag is true when it was held.
typealias Press = (RemoteButton, Bool) -> Void

/// The buttons where they are on a DualSense: shoulders on top, Create and
/// Options beside the touchpad, directions left, shapes right, PS in the middle.
struct DualSenseLayout: View {
    let press: Press

    var body: some View {
        VStack(spacing: 18) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(spacing: 6) {
                    shoulder("L2", .l2)
                    shoulder("L1", .l1)
                }
                Spacer(minLength: 0)
                small("Create", "square.and.arrow.up", .create)
                HoldableButton(label: "Touchpad", button: .touchpad, press: press) {
                    Text("Touchpad")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 112, height: 58)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
                small("Options", "line.3.horizontal", .options)
                Spacer(minLength: 0)
                VStack(spacing: 6) {
                    shoulder("R2", .r2)
                    shoulder("R1", .r1)
                }
            }
            HStack(spacing: 0) {
                DirectionPad(size: 154, hasSelect: false, press: press)
                Spacer(minLength: 0)
                playStationButton
                Spacer(minLength: 0)
                shapes
            }
            HStack(spacing: 12) {
                LabeledKey(label: "Back", symbol: "chevron.backward", button: .back, press: press)
                LabeledKey(label: "Home", symbol: "house.fill", button: .home, press: press)
                LabeledKey(
                    label: "Control Center", symbol: "switch.2", button: .controlCenter,
                    press: press)
            }
        }
        .frame(maxWidth: 400)
    }

    /// Same as the real one: press for Control Center, hold for the home screen.
    private var playStationButton: some View {
        HoldableButton(
            label: "PS: press for Control Center, hold for Home",
            tap: { press(.controlCenter, false) }, hold: { press(.home, false) }
        ) {
            Text("PS")
                .font(.system(size: 14, weight: .bold))
                .frame(width: 44, height: 44)
                .background(.quaternary, in: Circle())
        }
    }

    private var shapes: some View {
        ZStack {
            shape("Triangle", "triangle", .green, .triangle).offset(y: -52)
            shape("Square", "square", .pink, .square).offset(x: -52)
            shape("Circle: back", "circle", .red, .back).offset(x: 52)
            shape("Cross: select", "xmark", .blue, .select).offset(y: 52)
        }
        .frame(width: 154, height: 154)
    }

    private func shape(
        _ label: String, _ symbol: String, _ color: Color, _ button: RemoteButton
    ) -> some View {
        HoldableButton(label: label, button: button, press: press) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 50, height: 50)
                .background(.quaternary, in: Circle())
        }
    }

    private func shoulder(_ label: String, _ button: RemoteButton) -> some View {
        HoldableButton(label: label, button: button, press: press) {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 62, height: 30)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private func small(_ label: String, _ symbol: String, _ button: RemoteButton) -> some View {
        HoldableButton(label: label, button: button, press: press) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 40)
                .background(.quaternary, in: Capsule())
        }
    }
}

/// The buttons where they are on a Siri Remote: the ring on top, then two
/// columns with volume on the right. Control Center takes the place of mute,
/// which can't be sent over the network.
struct SiriRemoteLayout: View {
    let press: Press

    var body: some View {
        VStack(spacing: 16) {
            DirectionPad(size: 180, hasSelect: true, press: press)
            HStack(spacing: 14) {
                VStack(spacing: 8) {
                    key("Back", "chevron.backward", .back)
                    key("Play / Pause", "playpause.fill", .playPause)
                    key("Control Center", "switch.2", .controlCenter)
                    key("Back 10 Sec", "gobackward.10", .skipBackward)
                }
                VStack(spacing: 8) {
                    key("Home", "tv", .home)
                    key("Volume Up", "plus", .volumeUp)
                    key("Volume Down", "minus", .volumeDown)
                    key("Skip 10 Sec", "goforward.10", .skipForward)
                }
            }
        }
    }

    private func key(_ label: String, _ symbol: String, _ button: RemoteButton) -> some View {
        LabeledKey(label: label, symbol: symbol, button: button, press: press)
    }
}

/// Four arrows, around a select button if the device has one there.
private struct DirectionPad: View {
    let size: CGFloat
    let hasSelect: Bool
    let press: Press

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            arrow("Up", "chevron.up", .up).offset(y: -offset)
            arrow("Down", "chevron.down", .down).offset(y: offset)
            arrow("Left", "chevron.left", .left).offset(x: -offset)
            arrow("Right", "chevron.right", .right).offset(x: offset)
            if hasSelect {
                HoldableButton(label: "Select", button: .select, press: press) {
                    Circle()
                        .fill(.background)
                        .shadow(radius: 1)
                        .overlay(Text("OK").fontWeight(.semibold).foregroundStyle(.secondary))
                        .frame(width: size * 0.4, height: size * 0.4)
                }
            }
        }
        .frame(width: size, height: size)
    }

    private var offset: CGFloat { size * 0.35 }

    private func arrow(_ label: String, _ symbol: String, _ button: RemoteButton) -> some View {
        HoldableButton(label: label, button: button, press: press) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .frame(width: size * 0.28, height: size * 0.28)
                .contentShape(Rectangle())
        }
    }
}

/// A key with its name written on it.
private struct LabeledKey: View {
    let label: String
    let symbol: String
    let button: RemoteButton
    let press: Press

    var body: some View {
        HoldableButton(label: label, button: button, press: press) {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .frame(height: 18)
                Text(label).font(.caption).lineLimit(1)
            }
            .frame(width: 112, height: 44)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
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
        .buttonStyle(KeyStyle())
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

extension HoldableButton {
    /// Holding holds the same button on the device.
    init(
        label: String, button: RemoteButton, press: @escaping Press,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            label: label, tap: { press(button, false) }, hold: { press(button, true) },
            content: content)
    }
}

/// Shows that a click landed, since the picture is on another screen.
private struct KeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
