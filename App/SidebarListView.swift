import StarEmuCore
import SwiftUI

/// Documents written in the app, then the jobs received. One list, so one selection covers both.
struct SidebarListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        // The two headings are rows without a tag, so they cannot be selected. They are not section headers:
        // those float at the top of the list, and after a move with the arrow keys from the jobs back up to
        // the documents the list kept "Jobs" floating over "Documents" until the next scroll.
        List(selection: $model.selection) {
            Heading(title: "Documents") {
                Button { model.newDocument() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("New Document (⌘N)")
                    .accessibilityLabel("New Document")
            }
            ForEach(model.documents) { document in
                DocumentRow(document: document)
                    .sidebarRow()
                    .tag(document.id)
            }
            if model.documents.isEmpty {
                Text("Write a receipt and print it: press ⌘N.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .sidebarRow()
            }
            Heading(title: "Jobs") {
                Button("Clear All") { model.confirmClearAll() }
                    .disabled(model.jobs.isEmpty)
                    .help("Delete all jobs (⇧⌘⌫)")
            }
            .padding(.top, 10)
            ForEach(model.jobs) { job in
                JobRow(job: job)
                    .sidebarRow()
                    .tag(job.id)
            }
        }
        // Inset style draws separators between rows, outside the selection highlight (the sidebar style
        // has neither separators nor content-sized rows). Hide its background to keep the sidebar material.
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: UUID.self) { ids in
            let jobs = model.jobs.filter { ids.contains($0.id) }
            let documents = model.documents.filter { ids.contains($0.id) }
            if ids.isEmpty {
                Button("New Document") { model.newDocument() }
            }
            if let job = jobs.first, ids.count == 1 {
                Button("Save PNG…") { model.presentSavePanel(for: job) }
                Button("Copy Receipt Image") { model.copyImage(of: job) }
                Button("Show Raw File in Finder") { model.revealInFinder(job) }
                Divider()
            }
            if let document = documents.first, ids.count == 1 {
                Button("Duplicate") { model.duplicate(document) }
                Divider()
            }
            if !ids.isEmpty {
                Button(Self.deleteTitle(jobs: jobs.count, documents: documents.count), role: .destructive) {
                    model.confirmDelete(jobs, documents: documents)
                }
            }
        }
        .contentMargins(.bottom, 12, for: .scrollContent)
        .onDeleteCommand {
            model.confirmDeleteSelection()
        }
    }

    private static func deleteTitle(jobs: Int, documents: Int) -> String {
        if jobs + documents == 1 { return "Delete…" }
        if documents == 0 { return "Delete \(jobs) Jobs…" }
        return jobs == 0 ? "Delete \(documents) Documents…" : "Delete \(jobs + documents) Items…"
    }
}

private struct Heading<Accessory: View>: View {
    let title: String
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer()
            accessory
        }
        .accessibilityAddTraits(.isHeader)
        .listRowSeparator(.visible)
        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
    }
}

private extension View {
    func sidebarRow() -> some View {
        padding(.vertical, 4)
            .listRowSeparator(.visible)
            .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
    }
}

private struct DocumentRow: View {
    @Environment(AppModel.self) private var model
    let document: ReceiptDocument

    var body: some View {
        let selected = model.selection.contains(document.id)
        let lines = document.lines.count
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Image(systemName: "doc.text")
                    .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .frame(width: 18)
                    .help("Document")
                Text(document.displayTitle)
                    .lineLimit(1)
                Spacer()
            }
            Text("\(lines) line\(lines == 1 ? "" : "s") · \(document.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

private struct JobRow: View {
    @Environment(AppModel.self) private var model
    let job: Job

    var body: some View {
        let pages = model.pages(for: job)
        let selected = model.selection.contains(job.id)
        let drawerOnly = pages.isDrawerOnly
        let caption = drawerOnly ? "Cash drawer kick · " : pages.isBlank ? "Nothing printed · " : ""
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Image(systemName: drawerOnly ? "tray" : "printer")
                    .foregroundStyle(selected ? AnyShapeStyle(.primary) : drawerOnly ? AnyShapeStyle(.blue) : AnyShapeStyle(.secondary))
                    .frame(width: 18)
                    .help(drawerOnly ? "Cash drawer kick" : "Print job")
                Text(job.title)
                    .monospacedDigit()
                Spacer()
                Text(Int64(job.byteCount), format: .byteCount(style: .file))
                    .foregroundStyle(.secondary)
            }
            Text(caption + job.remote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

extension Job {
    /// "2026-10-26 12:38:29 PM", local time.
    var title: String { Self.titleFormatter.string(from: receivedAt) }

    private static let titleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd hh:mm:ss a"
        return formatter
    }()
}
