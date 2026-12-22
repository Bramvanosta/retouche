import Foundation
import RetoucheCore

/// Passes messages between the browser extension and the app.
///
/// The browser starts it (native messaging), speaks to it over standard input and output, and stops
/// it by closing them. The app listens on a socket in the data folder; while it is not running,
/// the relay waits for it.
public enum BrowserRelay {
    /// Chrome gives the extension's address as the first argument, Firefox its ID as the second.
    public static func isRequested(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.hasPrefix("chrome-extension://") || $0 == BrowserLink.firefoxExtensionID }
    }

    #if canImport(Darwin)
    /// Runs until the browser closes standard input.
    public static func run(dataDirectory: URL) -> Never {
        signal(SIGPIPE, SIG_IGN)
        let link = Link()
        Thread.detachNewThread {
            var buffer = Data()
            while let data = read(STDIN_FILENO), let messages = messages(&buffer, adding: data) {
                for message in messages { link.send(BrowserLink.frame(message)) }
            }
            exit(0)
        }
        let path = dataDirectory.appendingPathComponent(BrowserLink.socketName).path
        while true {
            if let descriptor = connect(to: path) {
                link.set(descriptor)
                var buffer = Data()
                while let data = read(descriptor), let messages = messages(&buffer, adding: data) {
                    for message in messages { write(BrowserLink.frame(message), to: STDOUT_FILENO) }
                }
                link.set(nil)
                close(descriptor)
            }
            sleep(2)
        }
    }

    /// The app's end, which comes and goes: what the extension says meanwhile is of no use later.
    private final class Link: @unchecked Sendable {
        private let lock = NSLock()
        private var descriptor: Int32?

        func set(_ descriptor: Int32?) {
            lock.withLock { self.descriptor = descriptor }
        }

        func send(_ data: Data) {
            lock.withLock {
                if let descriptor { write(data, to: descriptor) }
            }
        }
    }

    private static func messages(_ buffer: inout Data, adding data: Data) -> [Data]? {
        buffer.append(data)
        return BrowserLink.messages(in: &buffer)
    }

    /// `nil` at the end, or on an error.
    private static func read(_ descriptor: Int32) -> Data? {
        var bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            if count > 0 { return Data(bytes[0..<count]) }
            if count < 0, errno == EINTR { continue }
            return nil
        }
    }

    private static func write(_ data: Data, to descriptor: Int32) {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                offset += count
            }
        }
    }

    private static func connect(to path: String) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }
    #endif
}
