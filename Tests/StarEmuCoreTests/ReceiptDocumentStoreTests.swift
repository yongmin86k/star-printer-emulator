import Foundation
import Testing
@testable import StarEmuCore

@Suite struct ReceiptDocumentStoreTests {
    let directory: URL
    let store: ReceiptDocumentStore

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("staremu-tests-\(UUID().uuidString)", isDirectory: true)
        store = try ReceiptDocumentStore(directory: directory)
    }

    private func document(_ title: String, at seconds: TimeInterval) -> ReceiptDocument {
        ReceiptDocument(title: title, createdAt: Date(timeIntervalSince1970: seconds), lines: [
            .init(content: .text([.init(text: title)])),
        ])
    }

    @Test func roundTripKeepsEveryField() throws {
        let style = ReceiptDocument.TextStyle(bold: true, underline: true, invert: true, font: .b, widthScale: 3, heightScale: 6)
        let document = ReceiptDocument(title: "Everything", createdAt: Date(timeIntervalSince1970: 1_000), lines: [
            .init(alignment: .center, content: .text([.init(text: "é ü €", style: style), .init(text: " plain")])),
            .init(content: .text([])),
            .init(alignment: .right, content: .qrCode("https://example.com/r/123", cellSize: 5)),
            .init(alignment: .center, content: .barcode("0001048")),
        ], feedLines: 7, cut: .full)
        try store.save(document)

        #expect(try store.loadAll() == [document])
    }

    @Test func savingAgainReplacesTheDocument() throws {
        var document = document("Draft", at: 1_000)
        try store.save(document)
        document.title = "Final"
        document.lines = []
        try store.save(document)

        #expect(try store.loadAll() == [document])
    }

    @Test func loadAllIsNewestFirst() throws {
        let old = document("old", at: 1_000)
        let new = document("new", at: 2_000)
        let mid = document("mid", at: 1_500)
        try [old, new, mid].forEach(store.save)

        #expect(try store.loadAll().map(\.title) == ["new", "mid", "old"])
    }

    @Test func deleteRemovesTheFile() throws {
        let document = document("gone", at: 1_000)
        try store.save(document)
        try store.delete(document.id)

        #expect(try store.loadAll().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.url(for: document.id).path))
        try store.delete(document.id)   // deleting twice is not an error
    }

    @Test func ignoresStrayFiles() throws {
        try Data("junk".utf8).write(to: directory.appendingPathComponent("notes.txt"))
        try Data("{".utf8).write(to: directory.appendingPathComponent("broken.json"))
        let document = document("kept", at: 1_000)
        try store.save(document)

        #expect(try store.loadAll() == [document])
    }

    @Test func newDocumentsGetTheFirstFreeTitle() {
        #expect(ReceiptDocument.untitledTitle(avoiding: []) == "Untitled")
        #expect(ReceiptDocument.untitledTitle(avoiding: ["Receipt"]) == "Untitled")
        #expect(ReceiptDocument.untitledTitle(avoiding: ["Untitled"]) == "Untitled 2")
        #expect(ReceiptDocument.untitledTitle(avoiding: ["Untitled", "Untitled 2", "Untitled 4"]) == "Untitled 3")
        #expect(ReceiptDocument.untitledTitle(avoiding: ["Untitled 2"]) == "Untitled")
    }
}
