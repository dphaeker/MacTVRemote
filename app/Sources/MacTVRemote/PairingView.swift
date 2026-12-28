import RemoteCore
import SwiftUI

struct PairingView: View {
    let model: RemoteModel
    let device: Device
    @State private var code = ""
    @State private var account = ""
    @Environment(\.openURL) private var openURL

    private var step: RemoteModel.PairingStep {
        model.isPairing(device) ? model.pairing : .idle
    }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: device.kind == .ps5 ? "gamecontroller" : "appletv")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.secondary)
            Text(title).font(.title2.weight(.semibold))
            content
            if let error = model.pairingError {
                Text(error).foregroundStyle(.red)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 400)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(device.name)
        .onDisappear { Task { await model.cancelPairing(device) } }
    }

    private var title: String {
        switch step {
        case .signIn: return "Sign In to PlayStation Network"
        case .code: return "Enter the Code"
        case .offerNowPlaying: return "\(device.name) Is Paired"
        default: return "Pair with \(device.name)"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .idle:
            Text(
                device.kind == .ps5
                    ? "On the PS5, turn on Settings > System > Remote Play > Enable Remote Play."
                    : "Your Apple TV will show a code to enter here."
            )
            .foregroundStyle(.secondary)
            Button("Pair") { Task { await model.beginPairing(device) } }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        case .starting, .checking:
            ProgressView()
        case .signIn(let url):
            signIn(url)
        case .code(let digits, let service):
            codeEntry(digits: digits)
            if device.kind == .appleTV { noCodeHelp(service: service) }
        case .offerNowPlaying:
            Text("Enter one more code to also see what's playing.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Skip") { Task { await model.completePairing(device) } }
                Button("Show What's Playing") {
                    Task { await model.beginPairing(device, service: "airplay") }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private func signIn(_ url: URL) -> some View {
        Text(
            "The PS5 needs to know which account is pairing. Sign in with the account "
                + "you use on it. You'll end up on a page that just says “redirect”: copy "
                + "that page's address and paste it here."
        )
        .foregroundStyle(.secondary)
        Button("Open PlayStation Sign-In") { openURL(url) }
        TextField("Page address, or your account ID", text: $account)
            .textFieldStyle(.roundedBorder)
            .onSubmit(saveAccount)
        HStack {
            Button("Back") { Task { await model.cancelPairing(device) } }
            Button("Continue", action: saveAccount)
                .buttonStyle(.borderedProminent)
                .disabled(account.isEmpty)
        }
        Text("You only do this once. MacTVRemote never sees your password.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func codeEntry(digits: Int) -> some View {
        Text(
            device.kind == .ps5
                ? "On the PS5, go to Settings > System > Remote Play > Link Device."
                : "Enter the \(digits)-digit code on your TV."
        )
        .foregroundStyle(.secondary)
        TextField("Code", text: $code)
            .textFieldStyle(.roundedBorder)
            .font(.system(.title, design: .monospaced))
            .frame(width: digits > 4 ? 200 : 120)
            .onChange(of: code) { _, value in
                let cleaned = String(value.filter { "0123456789".contains($0) }.prefix(digits))
                if cleaned != value { code = cleaned }
            }
            .onSubmit { submit(digits) }
            .onAppear { code = "" }
        HStack {
            Button("Back") { Task { await model.cancelPairing(device) } }
            Button("Pair") { submit(digits) }
                .buttonStyle(.borderedProminent)
                .disabled(code.count != digits)
        }
    }

    @ViewBuilder
    private func noCodeHelp(service: String?) -> some View {
        Divider()
        Text("No code on the TV?").font(.headline)
        if service == nil {
            Button("Try Another Way") { Task { await model.pairAnotherWay(device) } }
        } else {
            Button("Ask for a New Code") {
                Task { await model.beginPairing(device, service: service) }
            }
        }
        Text(
            "If that doesn't help, open Settings on the Apple TV. In AirPlay and Apple "
                + "Home, set Allow Access to Anyone on the Same Network and turn off Require "
                + "Password. In General > Restrictions, allow AirPlay Settings and Remote App "
                + "Pairing."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func submit(_ digits: Int) {
        guard code.count == digits else { return }
        Task { await model.finishPairing(device, code: code) }
    }

    private func saveAccount() {
        guard !account.isEmpty else { return }
        Task { await model.saveAccount(account, for: device) }
    }
}
