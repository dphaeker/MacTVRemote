// swift-tools-version: 5.9
import PackageDescription

// RemoteCore has no UI code and also builds on Linux, so it can be tested there.
// The app itself needs macOS.
var targets: [Target] = [
    .target(name: "RemoteCore"),
    .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"]),
]
#if os(macOS)
targets.append(.executableTarget(name: "MacTVRemote", dependencies: ["RemoteCore"]))
#endif

let package = Package(
    name: "MacTVRemote",
    platforms: [.macOS(.v14)],
    targets: targets
)
