import StarEmuCore
import SwiftUI

@main
struct StarEmuApp: App {
    @State private var settings: AppSettings
    @State private var model: AppModel

    init() {
        let settings = AppSettings()
        _settings = State(initialValue: settings)
        _model = State(initialValue: AppModel(settings: settings))
    }

    var body: some Scene {
        Window("StarPrinter Emulator", id: "main") {
            ContentView()
                .environment(model)
                .task { model.start() }
                .frame(minWidth: 960, minHeight: 560)
        }
        // First launch only: room for the editor beside a receipt preview large enough to read.
        .defaultSize(width: 1180, height: 720)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
                .environment(settings)
        }

        MenuBarExtra("StarPrinter Emulator", systemImage: "printer", isInserted: $settings.showMenuBarIcon) {
            MenuBarContent()
                .environment(model)
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            VStack(spacing: 0) {
                PrinterStatusView()
                Divider()
                SidebarListView()
            }
            .navigationSplitViewColumnWidth(min: 270, ideal: 300)
        } detail: {
            if let document = model.selectedDocument {
                // One editor per document: its text view loads the document once and keeps its own undo history.
                DocumentEditorView(document: document)
                    .id(document.id)
            } else if let job = model.selectedJob {
                JobDetailView(job: job)
            } else if model.selection.count > 1 {
                ContentUnavailableView(
                    "\(model.selection.count) \(selectionNoun) selected",
                    systemImage: "doc.on.doc",
                    description: Text("Press Delete to remove them.")
                )
            } else {
                ContentUnavailableView {
                    Label("Nothing selected", systemImage: "printer")
                } description: {
                    Text("Print to this Mac (port \(String(model.settings.printPort))), drop a .bin file here, or write a receipt yourself.")
                } actions: {
                    Button("New Document") { model.newDocument() }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.importFiles(urls)
            return true
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
    }

    private var selectionNoun: String {
        if model.selectedDocuments.isEmpty { return "jobs" }
        return model.selectedJobs.isEmpty ? "documents" : "items"
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Document") { model.newDocument() }
                .keyboardShortcut("n")
            Button("Import Job…") { model.presentImportPanel() }
                .keyboardShortcut("o")
        }
        CommandGroup(replacing: .printItem) {
            Button("Print as Text") { model.printSelection(as: .text) }
                .keyboardShortcut("p")
                .disabled(!model.canPrintSelection(as: .text))
            Button("Print as Image") { model.printSelection(as: .image) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!model.canPrintSelection(as: .image))
            Button("Send to Printer…") { model.showsSendPopover = true }
                .disabled(model.selectedDocument.map(model.canPrint) != true)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save PNG…") { model.selectedJob.map(model.presentSavePanel) }
                .keyboardShortcut("s")
                .disabled(model.selectedJob == nil)
        }
        CommandGroup(after: .pasteboard) {
            Button("Copy Receipt Image") { model.selectedJob.map(model.copyImage) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.selectedJob == nil)
            Divider()
            Button("Delete All Jobs…") { model.confirmClearAll() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(model.jobs.isEmpty)
        }
        CommandMenu("Format") {
            let editor = model.editor
            Group {
                Toggle("Bold", isOn: editor.flag(\.bold))
                    .keyboardShortcut("b")
                Toggle("Underline", isOn: editor.flag(\.underline))
                    .keyboardShortcut("u")
                Toggle("Invert", isOn: editor.flag(\.invert))
                Divider()
                Picker("Font", selection: editor.value(style: \.font)) {
                    Text("Font A").tag(PrinterFont?.some(.a))
                    Text("Font B").tag(PrinterFont?.some(.b))
                }
                ScalePicker(title: "Width", selection: editor.value(style: \.widthScale))
                ScalePicker(title: "Height", selection: editor.value(style: \.heightScale))
            }
            .disabled(!editor.isAttached || !editor.selection.hasTextLine)
            Divider()
            Group {
                Button("Align Left") { editor.setLine { $0.alignment = .left } }
                    .keyboardShortcut("{")
                Button("Center") { editor.setLine { $0.alignment = .center } }
                    .keyboardShortcut("|")
                Button("Align Right") { editor.setLine { $0.alignment = .right } }
                    .keyboardShortcut("}")
                Divider()
                LineKindPicker(selection: editor.value(line: \.kind))
            }
            .disabled(!editor.isAttached)
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        Text(model.isRunning ? "\(model.profile.displayName) emulator running" : "Emulator stopped")
        if let job = model.jobs.first {
            Text("Last job \(job.receivedAt.formatted(date: .omitted, time: .standard))")
            Button("Copy Last Receipt Image") { model.copyImage(of: job) }
        }
        Divider()
        Toggle("Cover open", isOn: $model.faults.coverOpen)
        Toggle("Paper empty", isOn: $model.faults.paperEmpty)
        Toggle("Paper near end", isOn: $model.faults.paperNearEnd)
        Toggle("Offline", isOn: $model.faults.offline)
        Toggle("Unreachable", isOn: $model.unreachable)
        Divider()
        Button("Open Window") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Button(model.isRunning ? "Stop Emulator" : "Start Emulator") { model.isRunning ? model.stop() : model.start() }
        Divider()
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
