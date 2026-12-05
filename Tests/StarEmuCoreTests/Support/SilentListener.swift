import Darwin
import Foundation

/// A TCP peer that reads everything it is sent and then neither answers nor closes: the worst case for a
/// client that waits for the other side to hang up.
final class SilentListener: @unchecked Sendable {
    let port: UInt16
    private let listener: Int32
    private let lock = NSLock()
    private var client: Int32 = -1

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        var addr = sockaddr_in.loopback(port: 0)
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
        guard bound == 0, listen(fd, 1) == 0 else { throw TestSocket.Failure(description: "listen: \(errno)") }

        var length = size
        let named = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard named == 0 else { throw TestSocket.Failure(description: "getsockname: \(errno)") }
        listener = fd
        port = UInt16(bigEndian: addr.sin_port)
    }

    deinit {
        if client >= 0 { close(client) }
        close(listener)
    }

    /// Accepts one connection and returns what arrives before the client's FIN. The connection stays open.
    func receiveAll() async -> Data {
        await Task.detached { [self] in
            let fd = accept(listener, nil, nil)
            lock.withLock { client = fd }
            var received = Data()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let n = recv(fd, &buffer, buffer.count, 0)
                guard n > 0 else { break }
                received.append(contentsOf: buffer.prefix(n))
            }
            return received
        }.value
    }
}
