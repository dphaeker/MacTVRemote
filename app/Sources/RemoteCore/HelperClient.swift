import Foundation

/// What the app needs from the helper; tests can substitute their own.
public protocol HelperConnection: AnyObject, Sendable {
    /// Send a request and return the raw JSON of its result.
    func request(_ method: String, _ params: [String: any Sendable]) async throws -> Data
}

extension HelperConnection {
    public func call<Result: Decodable>(
        _ method: String, _ params: [String: any Sendable] = [:], as type: Result.Type = Result.self
    ) async throws -> Result {
        try JSONDecoder().decode(Result.self, from: try await request(method, params))
    }

    public func send(_ method: String, _ params: [String: any Sendable] = [:]) async throws {
        _ = try await request(method, params)
    }
}

/// How to start the helper process.
public struct HelperCommand: Sendable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]

    public init(executable: URL, arguments: [String], environment: [String: String]) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }
}

/// Runs the helper and exchanges one JSON message per line with it.
public final class HelperClient: HelperConnection, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "MacTVRemote.helper.write")
    private let onState: @Sendable (DeviceState) -> Void
    private let onStop: @Sendable () -> Void

    // Guarded by `lock`.
    private let lock = NSLock()
    private var buffer = Data()
    private var waiting: [Int: CheckedContinuation<Data, Error>] = [:]
    private var nextID = 1
    private var stopped = false

    public init(
        command: HelperCommand,
        onState: @escaping @Sendable (DeviceState) -> Void,
        onStop: @escaping @Sendable () -> Void
    ) throws {
        self.onState = onState
        self.onStop = onStop
        process.executableURL = command.executable
        process.arguments = command.arguments
        process.environment = ProcessInfo.processInfo.environment
            .merging(command.environment) { _, new in new }
        process.standardInput = input
        process.standardOutput = output
        // Writing to a helper that has died must fail, not kill the app.
        signal(SIGPIPE, SIG_IGN)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                self?.finish()
            } else {
                self?.receive(data)
            }
        }
        try process.run()
    }

    deinit {
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
    }

    /// Closing its input tells the helper to disconnect cleanly and exit.
    public func stop() {
        writer.async { [input] in try? input.fileHandleForWriting.close() }
    }

    public func request(_ method: String, _ params: [String: any Sendable]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if stopped {
                lock.unlock()
                continuation.resume(throwing: HelperError.stopped)
                return
            }
            let id = nextID
            nextID += 1
            waiting[id] = continuation
            // Queue the write while locked, so requests leave in ID order.
            writer.async { [self] in
                do {
                    var line = try JSONSerialization.data(
                        withJSONObject: ["id": id, "method": method, "params": params]
                    )
                    line.append(0x0A)
                    try input.fileHandleForWriting.write(contentsOf: line)
                } catch {
                    take(id)?.resume(throwing: HelperError.stopped)
                }
            }
            lock.unlock()
        }
    }

    private func take(_ id: Int) -> CheckedContinuation<Data, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return waiting.removeValue(forKey: id)
    }

    private func receive(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(Data(buffer[buffer.startIndex..<newline]))
            buffer = Data(buffer[buffer.index(after: newline)...])
        }
        lock.unlock()
        lines.forEach(handle)
    }

    private func handle(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        else { return }
        if let id = message["id"] as? Int {
            let continuation = take(id)
            if let error = message["error"] as? [String: String] {
                continuation?.resume(
                    throwing: HelperError(
                        code: error["code"] ?? "failed",
                        message: error["message"] ?? "That didn't work."
                    )
                )
            } else {
                let result = message["result"] ?? NSNull()
                let data = try? JSONSerialization.data(
                    withJSONObject: result, options: [.fragmentsAllowed]
                )
                continuation?.resume(returning: data ?? Data("null".utf8))
            }
        } else if message["event"] as? String == "state",
            let body = message["data"],
            let data = try? JSONSerialization.data(withJSONObject: body),
            let state = try? JSONDecoder().decode(DeviceState.self, from: data)
        {
            onState(state)
        }
    }

    private func finish() {
        lock.lock()
        let abandoned = waiting.values
        waiting = [:]
        stopped = true
        lock.unlock()
        abandoned.forEach { $0.resume(throwing: HelperError.stopped) }
        onStop()
    }
}
