import AppKit
import Observation
import StarEmuCore

/// What the format bar and the Format menu show: the formatting of the selection, or of what is typed next.
struct EditorSelection: Equatable {
    var styles: Set<ReceiptDocument.TextStyle> = [ReceiptDocument.TextStyle()]
    var lines: Set<LineFormat> = [LineFormat()]

    /// The value every selected character has, or nil when they differ.
    func style<Value: Hashable>(_ keyPath: KeyPath<ReceiptDocument.TextStyle, Value>) -> Value? {
        Self.common(styles.map { $0[keyPath: keyPath] })
    }

    /// The value every selected line has, or nil when they differ.
    func line<Value: Hashable>(_ keyPath: KeyPath<LineFormat, Value>) -> Value? {
        Self.common(lines.map { $0[keyPath: keyPath] })
    }

    /// Character formatting needs a text line: on a QR code or barcode line the text is the code's content.
    var hasTextLine: Bool {
        lines.contains { $0.kind == .text }
    }

    private static func common<Value: Hashable>(_ values: [Value]) -> Value? {
        Set(values).count == 1 ? values.first : nil
    }
}

/// Drives the text view of the open document. The text view holds the text; two custom attributes
/// (`ReceiptText`) hold the receipt formatting, and everything visible is derived from them (`EditorTheme`).
/// It is the text view's delegate: every change is repaired, restyled and reported as document lines.
@MainActor
@Observable
final class EditorController: NSObject, NSTextViewDelegate {
    private(set) var selection = EditorSelection()
    private(set) var isAttached = false

    /// Called with the document's lines after every change to the text.
    @ObservationIgnored var onChange: ((ReceiptDocument.ID, [ReceiptDocument.Line]) -> Void)?
    /// Called with the files dropped on the editor: they are not text for the receipt.
    @ObservationIgnored var onFileDrop: (([URL]) -> Void)?
    /// The document whose editor takes the keyboard as soon as it appears (a new document).
    @ObservationIgnored var focusWhenAttached: ReceiptDocument.ID?

    @ObservationIgnored private weak var textView: NSTextView?
    @ObservationIgnored private var documentID: ReceiptDocument.ID?
    /// One history per opened document: the window's own undo manager would mix documents.
    @ObservationIgnored private var undoManager = UndoManager()
    @ObservationIgnored private var isRepairing = false

    // MARK: - Attaching

    /// Loads the document into the text view. From here on the text view is the source of truth.
    func attach(_ textView: ReceiptTextView, to document: ReceiptDocument) {
        self.textView?.delegate = nil
        self.textView = textView
        documentID = document.id
        undoManager = UndoManager()

        let text = NSMutableAttributedString(attributedString: ReceiptText.attributedString(from: document.lines))
        EditorTheme.restyle(text)
        textView.textStorage?.setAttributedString(text)
        textView.setSelectedRange(NSRange(location: text.length, length: 0))
        // Last: loading moves the selection, and a delegate would be told about it half way through.
        textView.delegate = self
        isAttached = true
        resetTypingAttributes()

        textView.focusesWhenShown = focusWhenAttached == document.id
        focusWhenAttached = nil
    }

    func detach(_ textView: NSTextView) {
        guard self.textView === textView else { return }
        textView.delegate = nil
        self.textView = nil
        documentID = nil
        undoManager = UndoManager()
        isAttached = false
        selection = EditorSelection()
    }

    // MARK: - Format commands

    /// Bold, underline, invert: off when the whole selection has it, on otherwise.
    func toggle(_ flag: WritableKeyPath<ReceiptDocument.TextStyle, Bool>) {
        let turnOn = selection.style(flag) != true
        setStyle { $0[keyPath: flag] = turnOn }
    }

    /// Changes the selected characters, or with a caret what is typed next.
    func setStyle(_ change: (inout ReceiptDocument.TextStyle) -> Void) {
        guard let (textView, storage) = editable(), selection.hasTextLine else { return }
        let ranges = textView.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        guard !ranges.isEmpty else {
            let line = ReceiptText.lineFormat(in: textView.typingAttributes)
            var style = ReceiptText.style(in: textView.typingAttributes)
            change(&style)
            return setTypingFormat(style, line, in: textView)
        }
        edit(ranges, in: textView) {
            for range in ranges { ReceiptText.updateStyle(in: range, of: storage, change) }
        }
    }

    /// Changes every line the selection touches. After the last line break there is no line yet: the
    /// change then applies to the line typed next.
    func setLine(_ change: (inout LineFormat) -> Void) {
        guard let (textView, storage) = editable() else { return }
        let ranges = textView.selectedRanges.map(\.rangeValue)
        let paragraphs = ranges.compactMap { ReceiptText.paragraphRange(touching: $0, in: storage) }
        guard let first = paragraphs.first else {
            var line = ReceiptText.lineFormat(in: textView.typingAttributes)
            change(&line)
            let style = line.kind == .text ? ReceiptText.style(in: textView.typingAttributes) : ReceiptDocument.TextStyle()
            return setTypingFormat(style, line, in: textView)
        }
        edit([paragraphs.dropFirst().reduce(first, NSUnionRange)], in: textView) {
            for range in ranges { ReceiptText.updateLines(in: range, of: storage, change) }
        }
    }

    /// Return was typed. An empty QR code or barcode line next to the new line break becomes a text line,
    /// so a code is followed by text, not by a second, empty code.
    func returnWasTyped() {
        guard let (textView, storage) = editable() else { return }
        let stale = ReceiptText.emptyCodeLines(around: textView.selectedRange().location, in: storage)
        guard !stale.isEmpty else { return }
        edit(stale, in: textView) {
            for range in stale { ReceiptText.updateLines(in: range, of: storage) { $0.kind = .text } }
        }
    }

    /// Nothing is formatted while an input method is composing: its marked text is not final.
    private func editable() -> (NSTextView, NSTextStorage)? {
        guard let textView, let storage = textView.textStorage, !textView.hasMarkedText() else { return nil }
        return (textView, storage)
    }

    /// One undoable attribute change. `didChangeText` runs the same repair, restyle and report as typing.
    private func edit(_ ranges: [NSRange], in textView: NSTextView, _ body: () -> Void) {
        guard let storage = textView.textStorage,
              textView.shouldChangeText(inRanges: ranges.map(NSValue.init(range:)), replacementStrings: nil) else { return }
        storage.beginEditing()
        body()
        storage.endEditing()
        textView.didChangeText()
        resetTypingAttributes()
    }

    // MARK: - Typing attributes and the mirrored selection

    /// AppKit takes typing attributes from the character before the caret. At a line start that is the line
    /// break of the line above, which would drag that line's format down, so they are always set here.
    private func resetTypingAttributes() {
        guard let textView, let storage = textView.textStorage else { return }
        guard !textView.hasMarkedText() else { return mirrorSelection() }
        let typing = ReceiptText.typingFormat(for: textView.selectedRange(), in: storage)
        setTypingFormat(typing.style, typing.line, in: textView)
    }

    private func setTypingFormat(_ style: ReceiptDocument.TextStyle, _ line: LineFormat, in textView: NSTextView) {
        textView.typingAttributes = EditorTheme.attributes(style, line)
        mirrorSelection()
    }

    private func mirrorSelection() {
        guard let textView, let storage = textView.textStorage else { return }
        let ranges = textView.selectedRanges.map(\.rangeValue).filter { $0.length > 0 }
        var mirrored = EditorSelection(
            styles: ranges.reduce(into: []) { $0.formUnion(ReceiptText.styles(in: $1, of: storage)) },
            lines: ranges.reduce(into: []) { $0.formUnion(ReceiptText.lineFormats(in: $1, of: storage)) }
        )
        if ranges.isEmpty {
            mirrored = EditorSelection(
                styles: [ReceiptText.style(in: textView.typingAttributes)],
                lines: [ReceiptText.lineFormat(in: textView.typingAttributes)]
            )
        }
        // Setting an equal value would still redraw the format bar and rebuild the menus on every key press.
        if mirrored != selection { selection = mirrored }
    }

    // MARK: - NSTextViewDelegate

    func undoManager(for view: NSTextView) -> UndoManager? {
        undoManager
    }

    /// Typed, pasted and dropped text all pass here. What a printer cannot receive is replaced before it
    /// reaches the text: other line breaks become `\n`, tabs become spaces, control characters go.
    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        guard let replacementString else { return true }
        let clean = ReceiptText.sanitized(replacementString)
        guard clean != replacementString else { return true }
        if !clean.isEmpty { textView.insertText(clean, replacementRange: range) }
        return false
    }

    func textDidChange(_ notification: Notification) {
        guard !isRepairing, let textView, let storage = textView.textStorage else { return }
        // Marked text carries the input method's own temporary attributes: it is restyled once committed.
        if !textView.hasMarkedText() {
            repair(storage, in: textView)
            EditorTheme.restyle(storage)
        }
        if let documentID { onChange?(documentID, ReceiptText.lines(from: storage)) }
        mirrorSelection()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        resetTypingAttributes()
    }

    /// The standard menu also offers smart quotes, spelling correction, fonts and vertical layout, which
    /// would change what is printed or fight the receipt formatting.
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        let kept = [#selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:))]
        for item in menu.items where !kept.contains(where: { $0 == item.action }) {
            menu.removeItem(item)
        }
        return menu
    }

    /// Joining two lines leaves two line formats in one paragraph (`ReceiptText.normalize`). The repair is
    /// its own undoable change in the same undo group as the edit that caused it. Never while undoing:
    /// undo restores text that was whole, one step at a time, and a repair in between would corrupt it.
    private func repair(_ storage: NSTextStorage, in textView: NSTextView) {
        guard !undoManager.isUndoing, !undoManager.isRedoing,
              let range = ReceiptText.rangeNeedingNormalization(in: storage),
              textView.shouldChangeText(in: range, replacementString: nil) else { return }
        isRepairing = true
        defer { isRepairing = false }
        storage.beginEditing()
        ReceiptText.normalize(storage)
        storage.endEditing()
        textView.didChangeText()
    }
}
