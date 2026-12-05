import Foundation
import Network

/// Sends one job to a printer's raw print port (TCP 9100) and hangs up: what `nc host 9100 < job.bin` does.
/// The bytes go out as they are, without the session framing StarIO10 wraps around a document
/// (docs/protocol-notes.md §4), and no status is read back.
///
/// UNVERIFIED on hardware: this emulator accepts an unframed document; a real printer has not been tried.
public enum PrintClient {
    public enum SendError: Error, Equatable, CustomStringConvertible {
        case invalidAddress
        case connection(String)
        case timedOut

        public var description: String {
            switch self {
            case .invalidAddress: "Enter the printer's IP address or host name and a port from 1 to 65535."
            case .connection(let reason): "Could not send to the printer: \(reason)."
            case .timedOut: "The printer did not accept the job in time."
            }
        }
    }

    public struct Timeouts: Sendable, Equatable {
        /// Whole seconds, as TCP takes it.
        public var connect: Int
        /// After the job is out: how long to keep reading replies from a printer that does not hang up.
        public var quiet: Duration
        /// Bound on the whole send.
        public var total: Duration

        public init(connect: Int = 5, quiet: Duration = .seconds(2), total: Duration = .seconds(30)) {
            self.connect = connect
            self.quiet = quiet
            self.total = total
        }
    }

    public static func send(_ data: Data, host: String, port: UInt16 = 9100, timeouts: Timeouts = Timeouts()) async throws {
        let name = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let endpointPort = NWEndpoint.Port(rawValue: port), port != 0 else { throw SendError.invalidAddress }

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = timeouts.connect
        let connection = NWConnection(host: NWEndpoint.Host(name), port: endpointPort, using: NWParameters(tls: nil, tcp: tcp))
        try await Transfer(connection: connection, data: data, timeouts: timeouts).run()
    }
}

/// One connection's life. All state is confined to `queue`, hence `@unchecked Sendable`.
private final class Transfer: @unchecked Sendable {
    private let connection: NWConnection
    private let data: Data
    private let timeouts: PrintClient.Timeouts
    private let queue = DispatchQueue(label: "dev.staremu.printclient")
    private var resume: ResumeOnce<Void>?
    private var sent = false
    private var peerClosed = false
    private var quietTimer: DispatchWorkItem?

    init(connection: NWConnection, data: Data, timeouts: PrintClient.Timeouts) {
        self.connection = connection
        self.data = data
        self.timeouts = timeouts
    }

    func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async { self.start(ResumeOnce(continuation)) }
            }
        } onCancel: {
            queue.async { self.finish(.failure(CancellationError())) }
        }
    }

    // MARK: On queue

    private func start(_ resume: ResumeOnce<Void>) {
        self.resume = resume
        connection.stateUpdateHandler = { [weak self] state in self?.handle(state) }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeouts.total.seconds) { [weak self] in
            self?.finish(.failure(PrintClient.SendError.timedOut))
        }
    }

    /// A connection that cannot be made parks in `.waiting` (refused, no route, unknown host) and would
    /// retry for ever: for a print job that is a failure.
    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            sendJob()
            receiveReplies()
        case .waiting(let error), .failed(let error):
            finish(.failure(PrintClient.SendError.connection(Self.describe(error))))
        case .cancelled:
            finish(.failure(PrintClient.SendError.connection("the connection was closed")))
        default:
            break
        }
    }

    /// The whole job, then FIN: the printer sees the end of the job without waiting for an idle timeout.
    private func sendJob() {
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if let error { return self.finish(.failure(PrintClient.SendError.connection(Self.describe(error)))) }
            self.sent = true
            if self.peerClosed { return self.finish(.success(())) }
            self.restartQuietTimer()
        })
    }

    /// Reads and drops whatever the printer says (status frames). Closing a socket that still holds unread
    /// bytes resets the connection, and a reset can make the printer drop the end of the job.
    private func receiveReplies() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] _, _, isComplete, error in
            guard let self, self.resume != nil else { return }
            guard !isComplete, error == nil else { return self.peerDidClose() }
            if self.sent { self.restartQuietTimer() }
            self.receiveReplies()
        }
    }

    private func peerDidClose() {
        peerClosed = true
        if sent { finish(.success(())) }
    }

    private func restartQuietTimer() {
        quietTimer?.cancel()
        let timer = DispatchWorkItem { [weak self] in self?.finish(.success(())) }
        quietTimer = timer
        queue.asyncAfter(deadline: .now() + timeouts.quiet.seconds, execute: timer)
    }

    /// Idempotent: the first result wins.
    private func finish(_ result: Result<Void, Error>) {
        guard let resume else { return }
        self.resume = nil
        quietTimer?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        resume(result)
    }

    private static func describe(_ error: NWError) -> String {
        switch error {
        case .posix(let code): String(cString: strerror(code.rawValue))
        case .dns: "the host name was not found"
        default: error.localizedDescription
        }
    }
}

private extension Duration {
    var seconds: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
