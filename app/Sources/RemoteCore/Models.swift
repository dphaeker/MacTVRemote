import Foundation

public enum DeviceKind: String, Codable, Sendable {
    case appleTV = "appletv"
    case ps5
}

public enum PowerState: String, Codable, Sendable {
    case on, off, rest, unknown
}

public struct Device: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let kind: DeviceKind
    public var name: String
    public var model: String
    public var address: String
    public var paired: Bool
    public var power: PowerState
    public var online: Bool
}

public struct NowPlaying: Codable, Hashable, Sendable {
    public var title: String?
    public var artist: String?
    public var app: String?
    public var paused: Bool
    public var position: Double?
    public var duration: Double?
}

public struct DeviceState: Codable, Hashable, Sendable {
    public var id: String
    public var connected: Bool
    public var power: PowerState
    public var playing: NowPlaying?
    /// A text field is selected on the device, so typing will work.
    public var keyboard: Bool
    /// What that field holds.
    public var text: String?
}

public struct TVApp: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String?
}

public struct PSNStatus: Codable, Sendable {
    public var signedIn: Bool
    public var loginURL: URL

    enum CodingKeys: String, CodingKey {
        case signedIn = "signed_in"
        case loginURL = "login_url"
    }
}

public struct PairingPrompt: Codable, Sendable {
    public var digits: Int
}

public struct PairingResult: Codable, Sendable {
    /// A second, optional service to pair, or nil when pairing is complete.
    public var next: String?
}

public enum RemoteButton: String, Sendable {
    case up, down, left, right, select, back, home
    case controlCenter = "control_center"
    case playPause = "play_pause"
    case next, previous
    case skipForward = "skip_forward"
    case skipBackward = "skip_backward"
    case volumeUp = "volume_up"
    case volumeDown = "volume_down"
    case triangle, square, l1, r1, l2, r2, options, create, touchpad
}

/// An error from the helper. The message is written for the user.
public struct HelperError: Error, LocalizedError, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }

    public static let stopped = HelperError(
        code: "stopped",
        message: "The device controller stopped. Quit and reopen MacTVRemote."
    )
}
