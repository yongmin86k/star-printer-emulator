import StarEmuCore
import SwiftUI

/// A document open for editing: title, format bar, the editor beside a live preview, and the print bar.
struct DocumentEditorView: View {
    @Environment(AppModel.self) private var model
    let document: ReceiptDocument
    @State private var pages: [Page] = []
    @State private var zoom: ReceiptPreviewView.Zoom = .fit

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Title", text: field(\.title))
                    .textFieldStyle(.plain)
                    .font(.title3.weight(.semibold))
                Picker("Zoom", selection: $zoom) {
                    ForEach(ReceiptPreviewView.Zoom.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .frame(width: 90)
                .help("Preview zoom")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            FormatBar(editor: model.editor)
            Divider()
            HStack(spacing: 0) {
                ReceiptTextEditor(document: document, controller: model.editor)
                    .frame(width: EditorTheme.editorWidth)
                Divider()
                preview
            }
            Divider()
            PrintBar(document: document)
            Divider()
            DocumentStatusLine(document: document, pages: pages)
        }
        .navigationTitle(document.displayTitle)
        // The same path a received job takes: bytes, parser, renderer. So the preview is what prints.
        .onChange(of: document, initial: true) {
            pages = Renderer.render(StarPRNTEncoder.encode(document))
        }
    }

    @ViewBuilder private var preview: some View {
        if pages.isBlank {
            ContentUnavailableView {
                Label("Nothing to print yet", systemImage: "text.cursor")
            } description: {
                Text("Type on the left. This side shows the receipt exactly as it prints.")
            }
        } else {
            ReceiptPreviewView(pages: pages, zoom: zoom, exportName: document.displayTitle)
        }
    }

    private func field<Value>(_ keyPath: WritableKeyPath<ReceiptDocument, Value> & Sendable) -> Binding<Value> {
        model.binding(keyPath, of: document)
    }
}

extension AppModel {
    /// Edits one field of a stored document.
    func binding<Value>(_ keyPath: WritableKeyPath<ReceiptDocument, Value> & Sendable, of document: ReceiptDocument) -> Binding<Value> {
        Binding(
            get: { document[keyPath: keyPath] },
            set: { value in self.updateDocument(document.id) { $0[keyPath: keyPath] = value } }
        )
    }
}

// MARK: - Format bar

private struct FormatBar: View {
    let editor: EditorController

    var body: some View {
        // One row where it fits, two in a narrow window: at the window's smallest size it is two. Which one
        // never depends on the selection, or the editor below would jump as the caret moves.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                textStyle
                Divider().frame(height: 16)
                lineFormat
            }
            VStack(alignment: .leading, spacing: 6) {
                textStyle
                lineFormat
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .toggleStyle(.button)
        .disabled(!editor.isAttached)
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    /// What applies to characters. A QR code or barcode line has none of it.
    private var textStyle: some View {
        HStack(spacing: 10) {
            Group {
                HStack(spacing: 2) {
                    Toggle(isOn: editor.flag(\.bold)) { Image(systemName: "bold") }
                        .help("Bold (⌘B)")
                    Toggle(isOn: editor.flag(\.underline)) { Image(systemName: "underline") }
                        .help("Underline (⌘U)")
                    Toggle(isOn: editor.flag(\.invert)) { Image(systemName: "a.square.fill") }
                        .help("Invert: white on black")
                        .accessibilityLabel("Invert")
                }
                HStack(spacing: 2) {
                    Toggle("A", isOn: editor.choice(style: \.font, .a))
                        .help("Font A: 48 characters per line")
                        .accessibilityLabel("Font A")
                    Toggle("B", isOn: editor.choice(style: \.font, .b))
                        .help("Font B: narrower, 64 characters per line")
                        .accessibilityLabel("Font B")
                }
            }
            .disabled(!editor.selection.hasTextLine)
            magnification
        }
    }

    /// Width and height, or the size of a QR code in their place. A QR code has no text to magnify, and a
    /// control that came and went at the end of the bar would push the bar past the window's edge.
    private var magnification: some View {
        let isQRCode = editor.selection.line(\.kind) == .qrCode
        return HStack(spacing: 10) {
            // A dash for several values at once: a word would widen the bar while such a selection lasts.
            ScalePicker(title: "Width", selection: editor.value(style: \.widthScale), mixed: "—")
            ScalePicker(title: "Height", selection: editor.value(style: \.heightScale), mixed: "—")
        }
        .disabled(!editor.selection.hasTextLine)
        .opacity(isQRCode ? 0 : 1)
        .accessibilityHidden(isQRCode)
        .overlay(alignment: .leading) {
            if isQRCode {
                Stepper("Size \(editor.qrCellSize.wrappedValue)", value: editor.qrCellSize, in: ReceiptDocument.qrCellSizes)
                    .fixedSize()
                    .help("Dots per QR code module")
            }
        }
    }

    /// What applies to whole lines.
    private var lineFormat: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                Toggle(isOn: editor.choice(line: \.alignment, .left)) { Image(systemName: "text.alignleft") }
                    .help("Align left (⌘{)")
                Toggle(isOn: editor.choice(line: \.alignment, .center)) { Image(systemName: "text.aligncenter") }
                    .help("Center (⌘|)")
                Toggle(isOn: editor.choice(line: \.alignment, .right)) { Image(systemName: "text.alignright") }
                    .help("Align right (⌘})")
            }
            LineKindPicker(selection: editor.value(line: \.kind))
                .labelsHidden()
                .fixedSize()
                .help("What this line prints: its text, or a QR code or barcode holding its text")
        }
    }
}

/// Width or height magnification, 1× to 6×. Shows `mixed` when the selection has several.
struct ScalePicker: View {
    let title: String
    let selection: Binding<Int?>
    var mixed = "Mixed"

    var body: some View {
        Picker(title, selection: selection) {
            if selection.wrappedValue == nil { Text(mixed).tag(Int?.none) }
            ForEach(Array(ReceiptDocument.scales), id: \.self) { Text("\($0)×").tag(Int?.some($0)) }
        }
        .fixedSize()
    }
}

struct LineKindPicker: View {
    let selection: Binding<LineKind?>

    var body: some View {
        Picker("Line Type", selection: selection) {
            if selection.wrappedValue == nil { Text("Mixed").tag(LineKind?.none) }
            Text("Text").tag(LineKind?.some(.text))
            Text("QR Code").tag(LineKind?.some(.qrCode))
            Text("Barcode").tag(LineKind?.some(.barcode))
        }
    }
}

/// Bindings for the format bar and the Format menu. Reading shows the selection, writing changes it.
extension EditorController {
    typealias Style = ReceiptDocument.TextStyle

    func flag(_ keyPath: WritableKeyPath<Style, Bool> & Sendable) -> Binding<Bool> {
        Binding(get: { self.selection.style(keyPath) == true }, set: { _ in self.toggle(keyPath) })
    }

    /// nil when the selection has several values.
    func value<Value: Hashable & Sendable>(style keyPath: WritableKeyPath<Style, Value> & Sendable) -> Binding<Value?> {
        Binding(get: { self.selection.style(keyPath) }, set: { value in
            guard let value else { return }
            self.setStyle { $0[keyPath: keyPath] = value }
        })
    }

    func value<Value: Hashable & Sendable>(line keyPath: WritableKeyPath<LineFormat, Value> & Sendable) -> Binding<Value?> {
        Binding(get: { self.selection.line(keyPath) }, set: { value in
            guard let value else { return }
            self.setLine { $0[keyPath: keyPath] = value }
        })
    }

    /// One of several buttons: on when the whole selection has `value`, and pressing it applies `value`.
    func choice<Value: Hashable & Sendable>(style keyPath: WritableKeyPath<Style, Value> & Sendable, _ value: Value) -> Binding<Bool> {
        Binding(get: { self.selection.style(keyPath) == value }, set: { _ in self.setStyle { $0[keyPath: keyPath] = value } })
    }

    func choice<Value: Hashable & Sendable>(line keyPath: WritableKeyPath<LineFormat, Value> & Sendable, _ value: Value) -> Binding<Bool> {
        Binding(get: { self.selection.line(keyPath) == value }, set: { _ in self.setLine { $0[keyPath: keyPath] = value } })
    }

    var qrCellSize: Binding<Int> {
        Binding(
            get: { self.selection.line(\.qrCellSize) ?? ReceiptDocument.defaultQRCellSize },
            set: { size in self.setLine { $0.qrCellSize = size } }
        )
    }
}

// MARK: - Print bar

private struct PrintBar: View {
    @Environment(AppModel.self) private var model
    let document: ReceiptDocument

    var body: some View {
        // One row where it fits, two where the sidebar has been dragged wide. Nothing here comes and goes,
        // so the buttons keep their names at the window's smallest size: what a print did is said in the
        // status line below.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                paper
                Spacer(minLength: 8)
                actions
            }
            VStack(spacing: 6) {
                paper.frame(maxWidth: .infinity, alignment: .leading)
                actions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    /// What follows the last line.
    private var paper: some View {
        HStack(spacing: 10) {
            Stepper("Feed \(document.feedLines) line\(document.feedLines == 1 ? "" : "s")",
                    value: model.binding(\.feedLines, of: document), in: ReceiptDocument.feedLineRange)
                .fixedSize()
                .help("Blank lines after the last line, before the cut")
            Picker("Cut", selection: model.binding(\.cut, of: document)) {
                Text("None").tag(ReceiptDocument.Cut.none)
                Text("Partial").tag(ReceiptDocument.Cut.partial)
                Text("Full").tag(ReceiptDocument.Cut.full)
            }
            .fixedSize()
        }
    }

    private var actions: some View {
        @Bindable var model = model
        let printsText = model.profile.commandSet.printsText
        return HStack(spacing: 10) {
            Button("Send to Printer…") { model.showsSendPopover = true }
                .popover(isPresented: $model.showsSendPopover, arrowEdge: .top) {
                    SendToPrinterView(document: document)
                }
                .help("Send this document to a real printer on the network")
            Button("Print as Image") { model.printDocument(document, as: .image) }
                .help("Add a job that sends the receipt as a picture (⇧⌘P)")
            Button("Print as Text") { model.printDocument(document, as: .text) }
                .buttonStyle(.borderedProminent)
                .disabled(!printsText)
                .help(printsText
                    ? "Add a job that sends printer commands, like a POS app does (⌘P)"
                    : "The emulated \(model.profile.displayName) cannot print text. Print as Image, or change the model in Settings.")
        }
        .fixedSize()
        .disabled(!model.canPrint(document))
    }
}

/// Like the line under a job: what the document comes to on paper, and where its last print went.
private struct DocumentStatusLine: View {
    @Environment(AppModel.self) private var model
    let document: ReceiptDocument
    let pages: [Page]

    var body: some View {
        let lines = document.lines.count
        HStack(spacing: 12) {
            Group {
                Text("\(lines) line\(lines == 1 ? "" : "s")")
                if !pages.isBlank {
                    Text(pages.paperSize)
                }
                if !model.profile.commandSet.printsText {
                    Text("\(model.profile.displayName) prints images only")
                }
                Spacer()
                if let printed {
                    Text("Printed · \(Int64(printed.job.byteCount), format: .byteCount(style: .file))")
                }
            }
            .foregroundStyle(.secondary)
            if let printed {
                Button("Show Job") { model.show(printed.job) }
                    .buttonStyle(.link)
                    .help("Open the printed job: preview, commands and hex")
            }
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    /// The last print of this document, while its job is still in the list.
    private var printed: PrintReceipt? {
        guard let receipt = model.lastPrint, receipt.documentID == document.id else { return nil }
        return model.jobs.contains { $0.id == receipt.job.id } ? receipt : nil
    }
}
