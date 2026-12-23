import RemoteCore
import SwiftUI

struct ContentView: View {
    @Bindable var model: RemoteModel
    @State private var addingByAddress = false
    @State private var address = ""

    var body: some View {
        NavigationSplitView {
            List(model.devices, selection: $model.selection) { device in
                DeviceRow(device: device, power: model.power(of: device))
                    .contextMenu {
                        if device.paired {
                            Button("Forget This Device", role: .destructive) {
                                Task { await model.forget(device) }
                            }
                        }
                    }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) {
                Button("Add by Address…") { addingByAddress = true }
                    .buttonStyle(.link)
                    .padding(10)
            }
            .toolbar {
                ToolbarItem {
                    if model.scanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Search Again", systemImage: "arrow.clockwise") {
                            Task { await model.scan() }
                        }
                        .help("Search for devices again")
                    }
                }
            }
        } detail: {
            detail
        }
        .alert(
            "Something Went Wrong",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }),
            presenting: model.errorMessage
        ) { _ in
            Button("OK") {}
        } message: {
            Text($0)
        }
        .alert("Add by Address", isPresented: $addingByAddress) {
            TextField("192.168.1.20", text: $address)
            Button("Add") {
                let value = address.trimmingCharacters(in: .whitespaces)
                address = ""
                guard !value.isEmpty else { return }
                Task { await model.scan(address: value) }
            }
            Button("Cancel", role: .cancel) { address = "" }
        } message: {
            Text("Enter the IP address shown in the device's network settings.")
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let device = model.selectedDevice {
            if device.paired && !model.isPairing(device) {
                RemoteView(model: model, device: device).id(device.id)
            } else {
                PairingView(model: model, device: device).id(device.id)
            }
        } else if model.scanning || !model.hasScanned {
            ProgressView("Looking for your Apple TV and PS5…")
        } else {
            ContentUnavailableView {
                Label("No Devices Found", systemImage: "wifi.exclamationmark")
            } description: {
                Text(
                    "Turn on your Apple TV or PS5 and connect it to the same network as "
                        + "this Mac. Also check that MacTVRemote is on in System Settings > "
                        + "Privacy & Security > Local Network.")
            } actions: {
                Button("Search Again") { Task { await model.scan() } }
            }
        }
    }
}

private struct DeviceRow: View {
    let device: Device
    let power: PowerState

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name)
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: device.kind == .ps5 ? "gamecontroller.fill" : "appletv.fill")
        }
        .padding(.vertical, 3)
    }

    private var status: String {
        if !device.paired { return "Not paired" }
        switch power {
        case .on: return "On"
        case .off: return "Off"
        case .rest: return "Rest mode"
        case .unknown: return device.online ? device.model : "Not responding"
        }
    }
}
