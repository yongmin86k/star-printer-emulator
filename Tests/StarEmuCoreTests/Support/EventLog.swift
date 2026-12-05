import Foundation
@testable import StarEmuCore

/// Collects PrintServer events into per-session byte buffers.
actor EventLog {
    private(set) var opened: [SessionInfo] = []
    private(set) var bytes: [UUID: Data] = [:]
    private(set) var closed: [UUID] = []

    func consume(_ events: AsyncStream<PrintServer.Event>, untilClosed count: Int) async {
        for await event in events {
            switch event {
            case .opened(let info): opened.append(info)
            case .received(let id, let data): bytes[id, default: Data()].append(data)
            case .closed(let id): closed.append(id)
            case .listening, .failed, .stopped: break
            }
            if closed.count >= count { return }
        }
    }
}
