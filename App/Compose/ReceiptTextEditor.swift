import AppKit
import StarEmuCore
import SwiftUI

/// The editor of one document: a text view that shows receipt formatting approximately. The preview next
/// to it is exact. Give each document its own instance (`.id(document.id)`): `document` is only read once.
struct ReceiptTextEditor: NSViewRepresentable {
    let document: ReceiptDocument
    let controller: EditorController

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: EditorTheme.editorWidth, height: 300))
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textView = ReceiptTextView.make(frame: NSRect(origin: .zero, size: scrollView.contentSize))
        scrollView.documentView = textView
        controller.attach(textView, to: document)
        return scrollView
    }

    /// Nothing to push: after loading, the text view holds the text and reports every change.
    func updateNSView(_ scrollView: NSScrollView, context: Context) {}

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: ()) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        (textView.delegate as? EditorController)?.detach(textView)
    }
}

/// A plain-text view for receipt lines. Everything that would change what the user typed is off, and only
/// plain text gets in: formatting comes from the format bar, not from the pasteboard.
final class ReceiptTextView: NSTextView {
    /// Set for a new document: take the keyboard once the view is on screen.
    var focusesWhenShown = false

    static func make(frame: NSRect) -> ReceiptTextView {
        // TextKit 1: `.expansion`, which draws wide characters and Font B, is ignored by TextKit 2.
        let view = ReceiptTextView(usingTextLayoutManager: false)
        view.frame = frame
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.minSize = NSSize(width: 0, height: frame.height)
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.textContainerInset = NSSize(width: EditorTheme.inset, height: EditorTheme.inset)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.size = NSSize(width: EditorTheme.paperWidth, height: .greatestFiniteMagnitude)
        view.textContainer?.lineFragmentPadding = 0

        view.isRichText = true   // keeps attributes; rich content itself is kept out below
        view.importsGraphics = false
        view.allowsUndo = true
        view.usesFontPanel = false
        view.usesRuler = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.inlinePredictionType = .no
        if #available(macOS 15.0, *) {
            view.writingToolsBehavior = .none
            view.mathExpressionCompletionType = .no
        }
        return view
    }

    private var controller: EditorController? {
        delegate as? EditorController
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focusesWhenShown, window != nil else { return }
        focusesWhenShown = false
        // After SwiftUI has finished putting the view on screen.
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    // MARK: Plain text only

    /// The two names plain text has on a pasteboard. NSTextView still works with the old one.
    private static let plainText: Set<NSPasteboard.PasteboardType> = [.string, NSPasteboard.PasteboardType("NSStringPboardType")]

    // Of what a text view reads, writes and takes as a drop, only its plain text entries are kept, and the
    // paste, copy and cut commands stay AppKit's own. Naming `.string` here instead broke all three: Paste
    // and Match Style asks for the old name and found nothing to read, and Copy and Cut cannot write under
    // the new one, so they emptied the clipboard.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.readablePasteboardTypes.filter(Self.plainText.contains)
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        super.writablePasteboardTypes.filter(Self.plainText.contains)
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes.filter(Self.plainText.contains)
    }

    // MARK: Dropped files

    /// A dragged file also carries its path as text, which would be typed here. It is handed on instead: a
    /// job file dropped on the editor is imported like one dropped anywhere else in the window.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.files(in: sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.files(in: sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = Self.files(in: sender)
        guard !files.isEmpty else { return super.performDragOperation(sender) }
        controller?.onFileDrop?(files)
        return true
    }

    private static func files(in info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    // MARK: Line breaks

    override func insertNewline(_ sender: Any?) {
        super.insertNewline(sender)
        controller?.returnWasTyped()
    }

    /// ⌃Return and ⌥Return would insert a line or paragraph separator: a receipt only has lines.
    override func insertLineBreak(_ sender: Any?) {
        insertNewline(sender)
    }

    override func insertParagraphSeparator(_ sender: Any?) {
        insertNewline(sender)
    }

    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) {
        insertNewline(sender)
    }
}

/// How receipt formatting looks in the editor: monospaced, 48 Font A columns wide like the paper. Height
/// magnification is the font size, width magnification and Font B stretch or squeeze the glyphs.
@MainActor
enum EditorTheme {
    static let inset: CGFloat = 10
    private static let fontSize: CGFloat = 12
    private static let regular = NSFont(name: "Menlo-Regular", size: fontSize) ?? .monospacedSystemFont(ofSize: fontSize, weight: .regular)
    private static let bold = NSFont(name: "Menlo-Bold", size: fontSize) ?? .monospacedSystemFont(ofSize: fontSize, weight: .bold)
    private static let profile = DeviceProfile.mcPrint3

    /// The width of a full line of Font A at 1×.
    static let paperWidth: CGFloat = {
        let cell = ("0" as NSString).size(withAttributes: [.font: regular]).width
        return (cell * CGFloat(profile.dotsPerLine / profile.fontACell.w)).rounded(.up)
    }()

    /// Paper, margins and a scroller.
    static let editorWidth = paperWidth + 2 * inset + NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)

    private static let displayKeys: [NSAttributedString.Key] = [
        .font, .expansion, .underlineStyle, .foregroundColor, .backgroundColor, .paragraphStyle,
    ]

    private static let paragraphStyles: [StarEmuCore.Alignment: NSParagraphStyle] = {
        let alignments: [(StarEmuCore.Alignment, NSTextAlignment)] = [(.left, .left), (.center, .center), (.right, .right)]
        return Dictionary(uniqueKeysWithValues: alignments.map { alignment, textAlignment in
            let style = NSMutableParagraphStyle()
            style.alignment = textAlignment
            style.lineBreakMode = .byCharWrapping   // a printer wraps at the column, not at a word
            return (alignment, style as NSParagraphStyle)
        })
    }()

    private static let tints: [LineKind: NSColor] = [.text: .textColor, .qrCode: .systemBlue, .barcode: .systemPurple]

    /// Receipt formatting plus how it looks: what typed text gets.
    static func attributes(_ style: ReceiptDocument.TextStyle, _ line: LineFormat) -> [NSAttributedString.Key: Any] {
        ReceiptText.attributes(style: style, line: line).merging(display(style, line, lineBreak: false)) { $1 }
    }

    /// A code line is shown unformatted and tinted. So is a line break: an empty line prints at 1×.
    private static func display(_ style: ReceiptDocument.TextStyle, _ line: LineFormat, lineBreak: Bool) -> [NSAttributedString.Key: Any] {
        let shown = lineBreak || line.kind != .text ? ReceiptDocument.TextStyle() : style
        let height = CGFloat(min(max(shown.heightScale, 1), ReceiptDocument.scales.upperBound))
        let width = CGFloat(min(max(shown.widthScale, 1), ReceiptDocument.scales.upperBound))
        let cell = shown.font == .b ? profile.fontBCell : profile.fontACell
        let stretch = width * CGFloat(cell.w) / CGFloat(profile.fontACell.w) / height

        var attributes: [NSAttributedString.Key: Any] = [
            .font: (shown.bold ? bold : regular).withSize(fontSize * height),
            .foregroundColor: shown.invert ? NSColor.textBackgroundColor : tints[line.kind] ?? .textColor,
            .paragraphStyle: paragraphStyles[line.alignment] ?? NSParagraphStyle.default,
        ]
        if stretch != 1 { attributes[.expansion] = NSNumber(value: log(Double(stretch))) }
        if shown.underline { attributes[.underlineStyle] = NSNumber(value: NSUnderlineStyle.single.rawValue) }
        if shown.invert { attributes[.backgroundColor] = NSColor.textColor }
        return attributes
    }

    /// Brings what is visible in line with the receipt formatting. Only stretches that differ are touched,
    /// so calling it after every key press is cheap.
    static func restyle(_ text: NSMutableAttributedString) {
        let string = text.string as NSString
        var stale: [Restyling] = []
        var location = 0
        while location < string.length {
            var start = 0, end = 0, contentsEnd = 0
            string.getParagraphStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            stale += restylings(in: NSRange(location: start, length: contentsEnd - start), of: text, lineBreak: false)
            stale += restylings(in: NSRange(location: contentsEnd, length: end - contentsEnd), of: text, lineBreak: true)
            location = end
        }
        guard !stale.isEmpty else { return }

        text.beginEditing()
        for restyling in stale {
            for key in displayKeys { text.removeAttribute(key, range: restyling.range) }
            text.addAttributes(restyling.attributes, range: restyling.range)
        }
        text.endEditing()
    }

    private typealias Restyling = (range: NSRange, attributes: [NSAttributedString.Key: Any])

    /// The stretches of a range that do not look like their receipt formatting.
    private static func restylings(in range: NSRange, of text: NSAttributedString, lineBreak: Bool) -> [Restyling] {
        var stale: [Restyling] = []
        guard range.length > 0 else { return stale }
        text.enumerateAttributes(in: range) { current, runRange, _ in
            let wanted = display(ReceiptText.style(in: current), ReceiptText.lineFormat(in: current), lineBreak: lineBreak)
            let matches = displayKeys.allSatisfy { (current[$0] as? NSObject) == (wanted[$0] as? NSObject) }
            if !matches { stale.append((runRange, wanted)) }
        }
        return stale
    }
}
