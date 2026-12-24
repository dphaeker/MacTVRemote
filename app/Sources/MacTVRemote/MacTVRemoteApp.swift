import AppKit
import RemoteCore
import SwiftUI

@main
struct MacTVRemoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("MacTVRemote", id: "main") {
            ContentView(model: delegate.model)
                .frame(minWidth: 680, minHeight: 680)
        }
        .defaultSize(width: 720, height: 720)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Search for Devices") {
                    Task { await delegate.model.scan() }
                }
                .keyboardShortcut("r")
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = RemoteModel()
    private var client: HelperClient?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let model = self.model
            let client = try HelperClient(
                command: try Self.helperCommand(),
                onState: { state in Task { @MainActor in model.receive(state) } },
                onStop: { Task { @MainActor in model.helperStopped() } }
            )
            self.client = client
            model.connection = client
            Task { await model.scan() }
        } catch {
            model.errorMessage =
                "MacTVRemote couldn't start its device controller. Rebuild the app with "
                + "scripts/build_app.sh. (\(error.localizedDescription))"
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        client?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// The helper and its own copy of Python are inside the app bundle.
    private static func helperCommand() throws -> HelperCommand {
        let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        let helper = resources.appendingPathComponent("helper")
        let data = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil,
            create: true
        ).appendingPathComponent("MacTVRemote")
        return HelperCommand(
            executable: resources.appendingPathComponent("python/bin/python3"),
            arguments: ["-m", "remote_helper", "--data-dir", data.path],
            environment: [
                "PYTHONPATH": "\(helper.path):\(helper.path)/vendor",
                // Writing caches into the bundle would break its signature.
                "PYTHONDONTWRITEBYTECODE": "1",
            ]
        )
    }
}
