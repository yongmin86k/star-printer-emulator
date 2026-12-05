import Foundation

/// Stores each document as `<id>.json` in one directory.
public struct ReceiptDocumentStore: Sendable {
    public let directory: URL

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("StarEmu/documents", isDirectory: true)
    }

    public init(directory: URL = ReceiptDocumentStore.defaultDirectory) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func url(for id: ReceiptDocument.ID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }

    /// Creates or replaces the document's file.
    public func save(_ document: ReceiptDocument) throws {
        try JSONEncoder().encode(document).write(to: url(for: document.id), options: .atomic)
    }

    /// All stored documents, newest first. Files that are not readable documents are skipped.
    public func loadAll() throws -> [ReceiptDocument] {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let decoder = JSONDecoder()
        let documents = files
            .filter { $0.pathExtension == "json" }
            .compactMap { url in (try? Data(contentsOf: url)).flatMap { try? decoder.decode(ReceiptDocument.self, from: $0) } }
        return documents.sorted { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) }
    }

    public func delete(_ id: ReceiptDocument.ID) throws {
        let url = url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
