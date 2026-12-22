import Foundation
import Network
import os
import RetoucheCore
import SafariServices

/// Asks the browser extension what the page in front holds: through the relays Chrome and Firefox
/// start, or through Safari. See `BrowserLink`, and `BrowserRelay` in retouche-mcp.
actor BrowserBridge {
    static let shared = BrowserBridge()

    /// How long a capture waits for the page. The editor opens without it, past that.
    private static let timeout = Duration.milliseconds(1500)
    private static let logger = Logger(subsystem: "Retouche", category: "browser")

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var buffers: [ObjectIdentifier: Data] = [:]
    private var safariPort: CFMessagePort?
    private var waiting: [String: Waiting] = [:]

    private struct Waiting {
        var expected: Int
        /// The page of an answer, when it is the one captured.
        var page: @Sendable (BrowserLink.Response) -> PageSnapshot?
        var finish: (PageSnapshot?) -> Void
    }

    var isConnected: Bool { !connections.isEmpty }

    func start() {
        listenToSafari()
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

    /// The page of the window captured, as the extension sees it now: at this address, or with this
    /// title in Firefox, which does not give its address. `nil` when no browser has it in front.
    func snapshot(bundleId: String?, url: String?, windowTitle: String?) async -> PageSnapshot? {
        let kind = bundleId.flatMap(BrowserKind.init(bundleId:))
        guard url != nil || kind == .firefox, kind == .safari || !connections.isEmpty else { return nil }
        let id = UUID().uuidString
        guard let request = try? JSONEncoder().encode(BrowserLink.Request(id: id)) else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<PageSnapshot?, Never>) in
            waiting[id] = Waiting(
                expected: kind == .safari ? 1 : connections.count,
                page: { $0.page(of: kind, url: url, windowTitle: windowTitle) },
                finish: { continuation.resume(returning: $0) }
            )
            if kind == .safari {
                askSafari(id)
            } else {
                for connection in connections.values {
                    connection.send(content: BrowserLink.frame(request), completion: .idempotent)
                }
            }
            Task {
                try? await Task.sleep(for: Self.timeout)
                finish(id, with: nil)
            }
        }
    }

    private func finish(_ id: String, with page: PageSnapshot?) {
        waiting.removeValue(forKey: id)?.finish(page)
    }

    private func answered(_ message: Data) {
        guard let response = try? JSONDecoder().decode(BrowserLink.Response.self, from: message),
              var request = waiting[response.id] else { return }
        request.expected -= 1
        waiting[response.id] = request
        let page = request.page(response)
        if page != nil || request.expected <= 0 { finish(response.id, with: page) }
    }

    // MARK: - Safari

    /// Safari hands the question to the extension, which answers through its native part.
    private func askSafari(_ id: String) {
        SFSafariApplication.dispatchMessage(
            withName: "snapshot", toExtensionWithIdentifier: SafariExtension.bundleId,
            userInfo: ["type": "snapshot", "id": id]
        ) { [weak self] error in
            // The extension is off, or Safari does not have it yet.
            guard let self, error != nil else { return }
            Task { await self.finish(id, with: nil) }
        }
    }

    /// The port the extension's native part answers on. It also tells the extension that the app is there.
    private func listenToSafari() {
        guard safariPort == nil else { return }
        var context = CFMessagePortContext()
        let port = CFMessagePortCreateLocal(nil, BrowserLink.portName as CFString, { _, _, data, _ in
            if let data = data as Data? {
                Task { await BrowserBridge.shared.answered(data) }
            }
            return nil
        }, &context, nil)
        guard let port else {
            Self.logger.error("Not listening to Safari: another copy of Retouche may be running")
            return
        }
        CFMessagePortSetDispatchQueue(port, .global(qos: .userInitiated))
        safariPort = port
    }

    // MARK: - Chrome and Firefox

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
        messages.forEach(answered)
        return true
    }

    private func close(_ connection: NWConnection) {
        connection.cancel()
        connections[ObjectIdentifier(connection)] = nil
        buffers[ObjectIdentifier(connection)] = nil
    }
}
