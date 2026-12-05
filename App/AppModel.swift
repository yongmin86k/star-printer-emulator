import AppKit
import Foundation
import Observation
import StarEmuCore
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppModel {
    enum ServerState: Equatable {
        case stopped
        case starting
        case running(printPort: UInt16, statusPort: UInt16?, discoveryPort: UInt16?)
        case failed(String)
    }

    let settings: AppSettings
    var state: ServerState = .stopped
    var jobs: [Job] = []
    var documents: [ReceiptDocument] = []
    /// Ids of the selected sidebar rows: jobs and documents share one list.
    var selection: Set<UUID> = []
    var addresses: [IPv4Interface] = Interfaces.ipv4()
    var faults = FaultState() {
        didSet { Task { [emulator, faults] in await emulator?.setFaults(faults) } }
    }
    /// Simulates an unplugged printer: listeners are stopped until turned off again.
    var unreachable = false {
        didSet { unreachable ? stop() : start() }
    }
    var lastDiscovery: (peer: String, at: Date)?
    var lastStatusPoll: Date?
    var lastError: String?
    /// The latest Print from the editor, shown in its print bar.
    var lastPrint: PrintReceipt?
    var showsSendPopover = false
    var profile: DeviceProfile { settings.profile }
    /// Drives the text view of the open document, for the format bar and the Format menu.
    let editor = EditorController()
    private(set) var identity: DeviceIdentity

    private let store: JobStore?
    private let documentStore: ReceiptDocumentStore?
    private var emulator: PrinterEmulator?
    private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var renderCache: [Job.ID: [Page]] = [:]

    init(settings: AppSettings) {
        self.settings = settings
        identity = settings.identity
        let store: JobStore?
        do {
            store = try JobStore()
        } catch {
            store = nil
            state = .failed("Job storage unavailable: \(error.localizedDescription)")
        }
        self.store = store
        documentStore = try? ReceiptDocumentStore()
        jobs = (try? store?.loadAll()) ?? []
        documents = (try? documentStore?.loadAll()) ?? []
        selection = Set(jobs.prefix(1).map(\.id))
        editor.onChange = { [weak self] id, lines in self?.updateDocument(id) { $0.lines = lines } }
        editor.onFileDrop = { [weak self] urls in self?.importFiles(urls) }
    }

    var isRunning: Bool {
        switch state {
        case .starting, .running: true
        case .stopped, .failed: false
        }
    }

    /// The job shown in the detail pane: only when exactly one is selected.
    var selectedJob: Job? {
        selection.count == 1 ? jobs.first { selection.contains($0.id) } : nil
    }

    /// Selected jobs in list order (newest first).
    var selectedJobs: [Job] {
        jobs.filter { selection.contains($0.id) }
    }

    /// The document open in the editor: only when it is the one selected row.
    var selectedDocument: ReceiptDocument? {
        selection.count == 1 ? documents.first { selection.contains($0.id) } : nil
    }

    var selectedDocuments: [ReceiptDocument] {
        documents.filter { selection.contains($0.id) }
    }

    // MARK: - Emulator lifecycle

    func start() {
        guard !isRunning, !unreachable, let store else { return }
        state = .starting
        addresses = Interfaces.ipv4()
        identity = settings.identity

        let config = EmulatorConfig(
            profile: profile, identity: identity, printPort: settings.printPort,
            discoveryPort: settings.discoveryEnabled ? nil : .some(nil),
            idleTimeout: .milliseconds(Int(settings.idleTimeout * 1000)), faults: faults
        )
        let emulator = PrinterEmulator(config: config, store: store)
        self.emulator = emulator

        tasks.append(Task {
            for await event in emulator.events { handle(event) }
        })
        tasks.append(Task {
            for await job in emulator.jobs { received(job) }
        })
        tasks.append(Task {
            do {
                try await emulator.start()
            } catch {
                state = .failed("\(error)")
            }
        })
    }

    func stop() {
        let emulator = self.emulator
        Task { await emulator?.stop() }
        self.emulator = nil
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        state = .stopped
    }

    /// Applies changed settings (port, discovery, MAC, idle timeout).
    func restart() {
        stop()
        start()
    }

    private func handle(_ event: EmulatorEvent) {
        switch event {
        case .started(let printPort, let statusPort, let discoveryPort):
            state = .running(printPort: printPort, statusPort: statusPort, discoveryPort: discoveryPort)
        case .discovery(let peer, true):
            lastDiscovery = (peer, Date())
        case .statusPoll:
            lastStatusPoll = Date()
        case .failed(let reason):
            state = .failed(reason)
        default:
            break
        }
    }

    private func received(_ job: Job) {
        jobs.insert(job, at: 0)
        // Not while a document is open: replacing the editor would throw away its undo history.
        if settings.autoSelectNewJobs, selectedDocument == nil { selection = [job.id] }
        autoSave(job)
        purgeOldJobs()
    }

    // MARK: - Jobs

    func data(for job: Job) -> Data {
        (try? store?.data(for: job)) ?? Data()
    }

    func commands(for job: Job) -> [Command] {
        StarPRNTParser.parse(data(for: job))
    }

    /// Rendered pages, cached per job (rendering is pure, jobs never change).
    func pages(for job: Job) -> [Page] {
        if let cached = renderCache[job.id] { return cached }
        let pages = Renderer.render(data(for: job))
        renderCache[job.id] = pages
        return pages
    }

    func delete(_ targets: [Job]) {
        let ids = Set(targets.map(\.id))
        targets.forEach { try? store?.delete($0) }
        jobs.removeAll { ids.contains($0.id) }
        ids.forEach { renderCache[$0] = nil }
        selection.subtract(ids)
        if selection.isEmpty { selection = Set(jobs.prefix(1).map(\.id)) }
    }

    func clearAll() {
        try? store?.deleteAll()
        selection.subtract(jobs.map(\.id))
        jobs.removeAll()
        renderCache.removeAll()
    }

    /// Asks first, then deletes every job (menu ⇧⌘⌫ and the Jobs header button).
    func confirmClearAll() {
        confirmDelete(jobs)
    }

    /// Asks first, then deletes the jobs and documents (Delete key, context menu, Clear All).
    func confirmDelete(_ targets: [Job], documents doomed: [ReceiptDocument] = []) {
        guard !targets.isEmpty || !doomed.isEmpty else { return }
        let all = doomed.isEmpty && targets.count == jobs.count && targets.count > 1
        let alert = NSAlert()
        alert.messageText = all ? "Delete all \(targets.count) jobs?" : Self.deleteQuestion(jobs: targets.count, documents: doomed)
        alert.informativeText = Self.deleteConsequence(jobs: targets.count, documents: doomed.count)
        alert.addButton(withTitle: all ? "Delete All" : "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        all ? clearAll() : delete(targets)
        delete(doomed)
    }

    /// Delete key in the sidebar: whatever is selected.
    func confirmDeleteSelection() {
        confirmDelete(selectedJobs, documents: selectedDocuments)
    }

    private static func deleteQuestion(jobs: Int, documents: [ReceiptDocument]) -> String {
        if let only = documents.first, documents.count == 1, jobs == 0 { return "Delete “\(only.displayTitle)”?" }
        if documents.isEmpty { return jobs == 1 ? "Delete this job?" : "Delete \(jobs) jobs?" }
        if jobs == 0 { return "Delete \(documents.count) documents?" }
        return "Delete \(jobs + documents.count) items?"
    }

    private static func deleteConsequence(jobs: Int, documents: Int) -> String {
        let files = "Raw job files are removed from disk. Saved PNGs are not affected."
        if documents == 0 { return files }
        // Only without jobs in the selection: with them, the jobs printed from a document may be going too.
        if jobs == 0 { return "A deleted document can't be restored. Jobs already printed from it stay in the list." }
        return "A deleted document can't be restored. \(files)"
    }

    func revealInFinder(_ job: Job) {
        guard let url = store?.rawURL(for: job) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func purgeOldJobs() {
        guard settings.keepLastJobs > 0, jobs.count > settings.keepLastJobs else { return }
        try? store?.purge(keepingLast: settings.keepLastJobs)
        let dropped = jobs.dropFirst(settings.keepLastJobs)
        dropped.forEach { renderCache[$0.id] = nil; selection.remove($0.id) }
        jobs.removeLast(dropped.count)
    }

    // MARK: - Documents

    func newDocument() {
        add(ReceiptDocument(title: ReceiptDocument.untitledTitle(avoiding: documents.map(\.title))))
    }

    func duplicate(_ document: ReceiptDocument) {
        add(ReceiptDocument(title: "\(document.displayTitle) copy", lines: document.lines, feedLines: document.feedLines, cut: document.cut))
    }

    private func add(_ document: ReceiptDocument) {
        documents.insert(document, at: 0)
        persist(document)
        editor.focusWhenAttached = document.id
        selection = [document.id]
    }

    /// Changes one document and saves it. The editor, the title field and the print bar each change their
    /// own part of the stored document, so none of them can overwrite another with a stale copy.
    func updateDocument(_ id: ReceiptDocument.ID, _ change: (inout ReceiptDocument) -> Void) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        var document = documents[index]
        change(&document)
        guard document != documents[index] else { return }
        documents[index] = document
        persist(document)
    }

    private func persist(_ document: ReceiptDocument) {
        guard let documentStore else { return lastError = "Document storage is unavailable: changes are not saved." }
        write { try documentStore.save(document) }
    }

    private func delete(_ doomed: [ReceiptDocument]) {
        let ids = Set(doomed.map(\.id))
        ids.forEach { try? documentStore?.delete($0) }
        documents.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
    }

    // MARK: - Printing a document

    /// Adds the document to Jobs as this emulator would have received it. Direct, like Import Job: it works
    /// with the emulator stopped and ignores the simulated faults, which describe what clients see.
    func printDocument(_ document: ReceiptDocument, as format: PrintFormat) {
        guard let store, canPrint(document) else { return }
        let bytes = document.encoded(as: format, for: profile.commandSet)
        do {
            let job = try store.save(bytes, meta: JobMeta(receivedAt: Date(), remote: "document: \(document.displayTitle)", localPort: 0))
            received(job)
            lastPrint = PrintReceipt(documentID: document.id, job: job, format: format)
        } catch {
            lastError = "Print failed: \(error.localizedDescription)"
        }
    }

    /// Sends the document to a real printer and returns the number of bytes sent.
    func send(_ document: ReceiptDocument, as format: PrintFormat) async throws -> Int {
        let bytes = document.encoded(as: format, for: settings.sendProfile.commandSet)
        try await PrintClient.send(bytes, host: settings.sendAddress, port: settings.sendPort)
        return bytes.count
    }

    func canPrint(_ document: ReceiptDocument) -> Bool {
        !document.lines.isEmpty
    }

    /// File ▸ Print as Text / Print as Image. A raster-only model has no text to print as.
    func canPrintSelection(as format: PrintFormat) -> Bool {
        guard let document = selectedDocument, canPrint(document) else { return false }
        return format == .image || profile.commandSet.printsText
    }

    func printSelection(as format: PrintFormat) {
        guard let document = selectedDocument, canPrintSelection(as: format) else { return }
        printDocument(document, as: format)
    }

    func show(_ job: Job) {
        selection = [job.id]
    }

    // MARK: - Import / export

    func importFiles(_ urls: [URL]) {
        guard let store else { return }
        for url in urls {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let job = try store.importJob(Data(contentsOf: url), named: url.lastPathComponent)
                jobs.insert(job, at: 0)
                selection = [job.id]
            } catch {
                lastError = "Import failed: \(error.localizedDescription)"
            }
        }
    }

    func presentImportPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose raw print job files (.bin) to render."
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }

    func pngFiles(for job: Job) -> [(name: String, data: Data)] {
        (try? JobExport.pngs(for: pages(for: job), baseName: JobExport.baseName(for: job), mode: settings.exportMode)) ?? []
    }

    func presentSavePanel(for job: Job) {
        let files = pngFiles(for: job)
        guard let first = files.first else { return lastError = "This job has nothing printed to save." }
        if files.count == 1 {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = first.name
            guard panel.runModal() == .OK, let url = panel.url else { return }
            write { try first.data.write(to: url, options: .atomic) }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Save \(files.count) PNGs Here"
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            write { try JobExport.write(files, to: folder) }
        }
    }

    func copyImage(of job: Job) {
        let pages = pages(for: job).filter { $0.bitmap.height > 0 }
        guard !pages.isEmpty, let png = try? PNGExporter.png(PNGExporter.stacked(pages)) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
    }

    func chooseAutoSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use for Auto-Save"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.setAutoSaveFolder(url)
        settings.autoSaveEnabled = true
    }

    private func autoSave(_ job: Job) {
        guard settings.autoSaveEnabled, let folder = settings.autoSaveFolder else { return }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        write { try JobExport.write(pngFiles(for: job), to: folder) }
    }

    private func write(_ body: () throws -> Void) {
        do { try body() } catch { lastError = "Save failed: \(error.localizedDescription)" }
    }
}

/// What the last Print from the editor produced.
struct PrintReceipt: Equatable {
    let documentID: ReceiptDocument.ID
    let job: Job
    let format: PrintFormat
}

extension ReceiptDocument {
    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }
}
