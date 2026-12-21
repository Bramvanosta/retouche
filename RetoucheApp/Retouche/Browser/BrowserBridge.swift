import Foundation
import Network
import os
import RetoucheCore

/// Asks the browser extension what the page in front holds, through the relays the browsers start.
/// See `BrowserLink`, and `BrowserRelay` in retouche-mcp.
actor BrowserBridge {
    static let shared = BrowserBridge()

    /// How long a capture waits for the page. The editor opens without it, past that.
    private static let timeout = Duration.milliseconds(1500)
    private static let logger = Logger(subsystem: "Retouche", category: "browser")

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var buffers: [ObjectIdentifier: Data] = [:]
    private var waiting: [String: (expected: Int, answers: [PageSnapshot], finish: ([PageSnapshot]) -> Void)] = [:]

    var isConnected: Bool { !connections.isEmpty }

    func start() {
        guard listener == nil else { return }
        let directory = RetoucheStore.defaultDirectory()
        let path = directory.appendingPathComponent(BrowserLink.socketName).path
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Left by the last launch: a socket does not go away with its app.
            unlink(path)
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .unix(path: path)
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                Task { await self?.accept(connection) }
            }
            listener.stateUpdateHandler = { state in
                switch state {
                // The user's own programs only.
                case .ready: chmod(path, 0o600)
                case let .failed(error): Self.logger.error("Not listening: \(error, privacy: .public)")
                default: break
                }
            }
            listener.start(queue: .global(qos: .userInitiated))
            self.listener = listener
        } catch {
            Self.logger.error("Not listening: \(error, privacy: .public)")
        }
    }

    /// The page at this address, as the extension sees it now. `nil` when no browser has it in front.
    func snapshot(of url: String?) async -> PageSnapshot? {
        guard let url, !connections.isEmpty else { return nil }
        let id = UUID().uuidString
        guard let request = try? JSONEncoder().encode(BrowserLink.Request(id: id)) else { return nil }
        let answers = await withCheckedContinuation { (continuation: CheckedContinuation<[PageSnapshot], Never>) in
            waiting[id] = (connections.count, [], { continuation.resume(returning: $0) })
            for connection in connections.values {
                connection.send(content: BrowserLink.frame(request), completion: .idempotent)
            }
            Task {
                try? await Task.sleep(for: Self.timeout)
                finish(id)
            }
        }
        return answers.first { $0.matches(url: url) }
    }

    private func finish(_ id: String) {
        guard let request = waiting.removeValue(forKey: id) else { return }
        request.finish(request.answers)
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        buffers[id] = Data()
        connection.start(queue: .global(qos: .userInitiated))
        receive(connection)
    }

    private nonisolated func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            Task {
                guard await self.received(data ?? Data(), from: connection), !isComplete, error == nil else {
                    await self.close(connection)
                    return
                }
                self.receive(connection)
            }
        }
    }

    private func received(_ data: Data, from connection: NWConnection) -> Bool {
        let key = ObjectIdentifier(connection)
        guard var buffer = buffers[key] else { return false }
        buffer.append(data)
        guard let messages = BrowserLink.messages(in: &buffer) else { return false }
        buffers[key] = buffer
        for message in messages {
            guard let response = try? JSONDecoder().decode(BrowserLink.Response.self, from: message) else { continue }
            guard var request = waiting[response.id] else { continue }
            request.expected -= 1
            if let snapshot = response.snapshot { request.answers.append(snapshot) }
            waiting[response.id] = request
            if request.expected <= 0 { finish(response.id) }
        }
        return true
    }

    private func close(_ connection: NWConnection) {
        connection.cancel()
        connections[ObjectIdentifier(connection)] = nil
        buffers[ObjectIdentifier(connection)] = nil
    }
}
