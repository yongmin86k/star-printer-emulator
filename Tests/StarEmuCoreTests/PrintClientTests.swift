import Foundation
import Testing
@testable import StarEmuCore

/// Sending a job to a printer's raw port, against real loopback listeners (ephemeral ports).
@Suite(.timeLimit(.minutes(1)))
struct PrintClientTests {
    static let payload = Data((0..<300_000).map { UInt8($0 % 251) })
    static let quick = PrintClient.Timeouts(quiet: .milliseconds(300))

    @Test func deliversEveryByteThenCloses() async throws {
        let server = PrintServer()
        let port = try await server.start(port: 0)
        defer { server.stop() }

        let log = EventLog()
        async let consumed: Void = log.consume(server.events, untilClosed: 1)
        try await PrintClient.send(Self.payload, host: "127.0.0.1", port: port)
        await consumed

        let session = try #require(await log.opened.first)
        #expect(await log.bytes[session.id] == Self.payload)
        #expect(await log.closed == [session.id])
    }

    @Test func composedDocumentBecomesOneJobInTheEmulator() async throws {
        let store = try JobStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("client-\(UUID())"))
        let config = EmulatorConfig(identity: DeviceIdentity(mac: [2, 0, 0, 0, 0, 1]), printPort: 0, statusPort: .some(nil),
                                    discoveryPort: .some(nil), idleTimeout: .milliseconds(200))
        let emulator = PrinterEmulator(config: config, store: store)
        guard case .started(let port, _, _) = try await emulator.start() else { throw TestSocket.Failure(description: "no port") }
        var jobs = emulator.jobs.makeAsyncIterator()

        let document = ReceiptDocument(title: "Loopback", lines: [
            .init(alignment: .center, content: .text([.init(text: "HELLO", style: .init(bold: true, widthScale: 2, heightScale: 2))])),
            .init(alignment: .center, content: .qrCode("https://example.com/r/123", cellSize: 4)),
        ])
        let bytes = document.encoded(as: .text, for: .starPRNT)
        try await PrintClient.send(bytes, host: "127.0.0.1", port: port)

        let job = try #require(await jobs.next())
        let stored = try store.data(for: job)
        #expect(stored == bytes)
        #expect(job.remote.hasPrefix("127.0.0.1:"))
        #expect(Renderer.render(stored).first?.cut == .partialAfterFeed)
        #expect((Renderer.render(stored).first?.bitmap.inkCount ?? 0) > 0)
        #expect(try store.loadAll().count == 1)
        await emulator.stop()
    }

    /// A printer may push status frames at any time. Unread, they would make our close a reset.
    @Test func repliesFromThePrinterDoNotCutTheJobShort() async throws {
        let server = PrintServer()
        let port = try await server.start(port: 0)
        defer { server.stop() }

        let status = hex("23 86 00 00 00 00 00 00 00 00 00")
        let received = Task {
            var bytes = Data()
            for await event in server.events {
                switch event {
                case .opened(let info): server.send(Data(repeating: 0x23, count: 100_000), to: info.id)
                case .received(let id, let data):
                    bytes.append(data)
                    server.send(status, to: id)
                case .closed: return bytes
                case .listening, .failed, .stopped: break
                }
            }
            return bytes
        }
        try await PrintClient.send(Self.payload, host: "127.0.0.1", port: port)
        #expect(await received.value == Self.payload)
    }

    @Test func returnsWhenThePrinterStaysConnectedAndSilent() async throws {
        let printer = try SilentListener()
        async let received = printer.receiveAll()
        let clock = ContinuousClock()
        let start = clock.now
        try await PrintClient.send(Self.payload, host: "127.0.0.1", port: printer.port, timeouts: Self.quick)

        #expect(await received == Self.payload)
        #expect(clock.now - start < .seconds(5))
    }

    @Test func nothingListeningThrowsWithoutWaitingForATimeout() async throws {
        let server = PrintServer()
        let port = try await server.start(port: 0)
        server.stop()
        for await _ in server.events {}   // the port is free again once the stream ends

        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: PrintClient.SendError.self) {
            try await PrintClient.send(Data([0x41, 0x0A]), host: "127.0.0.1", port: port)
        }
        #expect(clock.now - start < .seconds(4))
    }

    @Test func badAddressesAreRejectedBeforeConnecting() async {
        await #expect(throws: PrintClient.SendError.invalidAddress) {
            try await PrintClient.send(Data([0x41]), host: "  ", port: 9100)
        }
        await #expect(throws: PrintClient.SendError.invalidAddress) {
            try await PrintClient.send(Data([0x41]), host: "127.0.0.1", port: 0)
        }
    }

    @Test func errorsReadAsSentences() {
        #expect(PrintClient.SendError.connection("Connection refused").description == "Could not send to the printer: Connection refused.")
        #expect(PrintClient.SendError.timedOut.description == "The printer did not accept the job in time.")
        #expect(PrintClient.SendError.invalidAddress.description == "Enter the printer's IP address or host name and a port from 1 to 65535.")
    }
}
