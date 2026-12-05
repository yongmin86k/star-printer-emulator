import Foundation

/// What a paragraph in the editor is.
public enum LineKind: Int, Sendable, CaseIterable {
    case text, qrCode, barcode
}

/// Formatting that belongs to a whole line.
public struct LineFormat: Sendable, Hashable {
    public var alignment: Alignment
    public var kind: LineKind
    public var qrCellSize: Int

    public init(alignment: Alignment = .left, kind: LineKind = .text, qrCellSize: Int = ReceiptDocument.defaultQRCellSize) {
        self.alignment = alignment
        self.kind = kind
        self.qrCellSize = qrCellSize
    }
}

/// The editor's text model, kept free of AppKit so it can be tested: an attributed string in which two
/// custom keys carry the receipt formatting. `styleKey` is per character, `lineKey` per paragraph (every
/// character of a paragraph, its line break included, holds the same value). A missing key means the default.
public enum ReceiptText {
    /// Packed `ReceiptDocument.TextStyle`.
    public static let styleKey = NSAttributedString.Key("dev.staremu.receipt.style")
    /// Packed `LineFormat`.
    public static let lineKey = NSAttributedString.Key("dev.staremu.receipt.line")

    public typealias Attributes = [NSAttributedString.Key: Any]

    public static func attributes(style: ReceiptDocument.TextStyle, line: LineFormat) -> Attributes {
        [styleKey: style.packed, lineKey: line.packed]
    }

    public static func style(in attributes: Attributes) -> ReceiptDocument.TextStyle {
        ReceiptDocument.TextStyle(packed: attributes[styleKey] as? Int ?? 0)
    }

    public static func lineFormat(in attributes: Attributes) -> LineFormat {
        LineFormat(packed: attributes[lineKey] as? Int)
    }

    /// Typed or pasted text as the editor accepts it: every kind of line break becomes `\n`, and what a
    /// printer cannot receive is dropped (see `StarPRNTEncoder.printable`).
    public static func sanitized(_ input: String) -> String {
        input.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .map(StarPRNTEncoder.printable)
            .joined(separator: "\n")
    }

    // MARK: - Conversion

    /// One paragraph per line, each ended by a line break.
    public static func attributedString(from lines: [ReceiptDocument.Line]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for line in lines {
            let format = LineFormat(line)
            var style = ReceiptDocument.TextStyle()
            for run in runs(of: line) {
                style = run.style
                result.append(NSAttributedString(string: run.text, attributes: attributes(style: style, line: format)))
            }
            result.append(NSAttributedString(string: "\n", attributes: attributes(style: style, line: format)))
        }
        return result
    }

    /// The empty paragraph after the last line break is not a line: it has no character to hold a format.
    public static func lines(from text: NSAttributedString) -> [ReceiptDocument.Line] {
        paragraphs(touching: NSRange(location: 0, length: text.length), in: text.string as NSString).map { paragraph in
            let format = lineFormat(at: paragraph.full.location, of: text)
            let content = (text.string as NSString).substring(with: paragraph.content)
            switch format.kind {
            case .text: return ReceiptDocument.Line(alignment: format.alignment, content: .text(runs(in: paragraph.content, of: text)))
            case .qrCode: return ReceiptDocument.Line(alignment: format.alignment, content: .qrCode(content, cellSize: format.qrCellSize))
            case .barcode: return ReceiptDocument.Line(alignment: format.alignment, content: .barcode(content))
            }
        }
    }

    private static func runs(of line: ReceiptDocument.Line) -> [ReceiptDocument.Run] {
        let runs: [ReceiptDocument.Run] = switch line.content {
        case .text(let runs): runs
        case .qrCode(let content, _), .barcode(let content): [ReceiptDocument.Run(text: content)]
        }
        return runs
            .map { ReceiptDocument.Run(text: StarPRNTEncoder.printable($0.text), style: $0.style) }
            .filter { !$0.text.isEmpty }
    }

    /// Same-style stretches of a paragraph's text.
    private static func runs(in range: NSRange, of text: NSAttributedString) -> [ReceiptDocument.Run] {
        var runs: [ReceiptDocument.Run] = []
        text.enumerateAttribute(styleKey, in: range) { value, runRange, _ in
            let run = ReceiptDocument.Run(
                text: (text.string as NSString).substring(with: runRange),
                style: ReceiptDocument.TextStyle(packed: value as? Int ?? 0)
            )
            // A missing key and an explicit default are different attribute values but the same style.
            guard let last = runs.last, last.style == run.style else { return runs.append(run) }
            runs[runs.count - 1].text += run.text
        }
        return runs
    }

    // MARK: - Paragraphs

    struct Paragraph: Equatable {
        /// With the line break.
        var full: NSRange
        /// Without it.
        var content: NSRange
    }

    /// The paragraphs a selection touches: the one holding its start, and every later one that begins
    /// before its end. A caret after the last line break touches none.
    static func paragraphs(touching range: NSRange, in string: NSString) -> [Paragraph] {
        var paragraphs: [Paragraph] = []
        var location = range.location
        repeat {
            var start = 0, end = 0, contentsEnd = 0
            string.getParagraphStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            guard end > start else { break }
            paragraphs.append(Paragraph(
                full: NSRange(location: start, length: end - start),
                content: NSRange(location: start, length: contentsEnd - start)
            ))
            location = end
        } while location < NSMaxRange(range)
        return paragraphs
    }

    /// The whole paragraphs a selection touches, or nil when it touches none.
    public static func paragraphRange(touching range: NSRange, in text: NSAttributedString) -> NSRange? {
        let paragraphs = paragraphs(touching: range, in: text.string as NSString)
        guard let first = paragraphs.first, let last = paragraphs.last else { return nil }
        return NSUnionRange(first.full, last.full)
    }

    private static func lineFormat(at location: Int, of text: NSAttributedString) -> LineFormat {
        LineFormat(packed: text.attribute(lineKey, at: location, effectiveRange: nil) as? Int)
    }

    // MARK: - Queries

    /// The styles of the characters in a range. Line breaks and code lines, which have no character
    /// formatting, only count when the range holds nothing else.
    public static func styles(in range: NSRange, of text: NSAttributedString) -> Set<ReceiptDocument.TextStyle> {
        let visible = paragraphs(touching: range, in: text.string as NSString)
            .filter { lineFormat(at: $0.full.location, of: text).kind == .text }
            .map { NSIntersectionRange($0.content, range) }
            .filter { $0.length > 0 }
        return styles(inEach: visible.isEmpty ? [range] : visible, of: text)
    }

    private static func styles(inEach ranges: [NSRange], of text: NSAttributedString) -> Set<ReceiptDocument.TextStyle> {
        var styles: Set<ReceiptDocument.TextStyle> = []
        for range in ranges {
            text.enumerateAttribute(styleKey, in: range, options: .longestEffectiveRangeNotRequired) { value, _, _ in
                styles.insert(ReceiptDocument.TextStyle(packed: value as? Int ?? 0))
            }
        }
        return styles
    }

    /// The formats of the paragraphs a selection touches.
    public static func lineFormats(in range: NSRange, of text: NSAttributedString) -> Set<LineFormat> {
        Set(paragraphs(touching: range, in: text.string as NSString).map { lineFormat(at: $0.full.location, of: text) })
    }

    // MARK: - Typing

    /// The formatting of text typed over a selection. A caret continues the character before it, or the
    /// line's first character at a line start: the character before that is the line break of the line
    /// above, and its format must not leak down. A selection is replaced, so its first character counts.
    /// After the last line break there is no paragraph yet: see `newLineFormat`.
    public static func typingFormat(for selection: NSRange, in text: NSAttributedString) -> (style: ReceiptDocument.TextStyle, line: LineFormat) {
        let caret = NSRange(location: selection.location, length: 0)
        guard let paragraph = paragraphs(touching: caret, in: text.string as NSString).first else {
            return newLineFormat(after: selection.location, in: text)
        }
        let line = lineFormat(at: paragraph.full.location, of: text)
        guard line.kind == .text else { return (ReceiptDocument.TextStyle(), line) }
        let atLineStart = selection.location == paragraph.full.location
        return (style(at: selection.length > 0 || atLineStart ? selection.location : selection.location - 1, of: text), line)
    }

    /// A new last line keeps the alignment and style of the line above and is always text: Return after a
    /// QR code or barcode starts a text line.
    private static func newLineFormat(after location: Int, in text: NSAttributedString) -> (style: ReceiptDocument.TextStyle, line: LineFormat) {
        let above = NSRange(location: location - 1, length: 0)
        guard location > 0, let paragraph = paragraphs(touching: above, in: text.string as NSString).first else {
            return (ReceiptDocument.TextStyle(), LineFormat())
        }
        let format = lineFormat(at: paragraph.full.location, of: text)
        let style = format.kind == .text ? style(at: location - 1, of: text) : ReceiptDocument.TextStyle()
        return (style, LineFormat(alignment: format.alignment))
    }

    /// The empty QR code and barcode paragraphs on either side of a line break just typed before `location`.
    /// The editor turns them into text lines: Return at the end of a code line starts a text line, Return at
    /// its start pushes the code down intact, and Return inside it leaves two codes.
    public static func emptyCodeLines(around location: Int, in text: NSAttributedString) -> [NSRange] {
        let string = text.string as NSString
        let neighbours = [location - 1, location]
            .filter { $0 >= 0 }
            .compactMap { paragraphs(touching: NSRange(location: $0, length: 0), in: string).first }
            .filter { $0.content.length == 0 && lineFormat(at: $0.full.location, of: text).kind != .text }
            .map(\.full)
        return neighbours.count == 2 && neighbours[0] == neighbours[1] ? [neighbours[0]] : neighbours
    }

    private static func style(at location: Int, of text: NSAttributedString) -> ReceiptDocument.TextStyle {
        ReceiptDocument.TextStyle(packed: text.attribute(styleKey, at: location, effectiveRange: nil) as? Int ?? 0)
    }

    // MARK: - Edits

    /// Changes the style of every character in a range, keeping the fields `change` leaves alone.
    public static func updateStyle(in range: NSRange, of text: NSMutableAttributedString,
                                   _ change: (inout ReceiptDocument.TextStyle) -> Void) {
        var edits: [(range: NSRange, packed: Int)] = []
        text.enumerateAttribute(styleKey, in: range, options: .longestEffectiveRangeNotRequired) { value, runRange, _ in
            var style = ReceiptDocument.TextStyle(packed: value as? Int ?? 0)
            change(&style)
            edits.append((runRange, style.packed))
        }
        for edit in edits {
            text.addAttribute(styleKey, value: edit.packed, range: edit.range)
        }
    }

    /// Turns a flag off when every character in the range has it, on otherwise.
    public static func toggle(_ flag: WritableKeyPath<ReceiptDocument.TextStyle, Bool>, in range: NSRange,
                              of text: NSMutableAttributedString) {
        let allOn = styles(in: range, of: text).allSatisfy { $0[keyPath: flag] }
        updateStyle(in: range, of: text) { $0[keyPath: flag] = !allOn }
    }

    /// Changes the format of every paragraph a selection touches. A line that becomes a QR code or barcode
    /// loses its character formatting: its text is the code's content.
    public static func updateLines(in range: NSRange, of text: NSMutableAttributedString, _ change: (inout LineFormat) -> Void) {
        for paragraph in paragraphs(touching: range, in: text.string as NSString) {
            var format = lineFormat(at: paragraph.full.location, of: text)
            change(&format)
            text.addAttribute(lineKey, value: format.packed, range: paragraph.full)
            if format.kind != .text { text.addAttribute(styleKey, value: 0, range: paragraph.full) }
        }
    }

    /// Repairs what an edit can leave behind. Joining two lines leaves two formats in one paragraph: the
    /// first character's wins. Inserted text may lack keys: it gets the defaults. Code lines stay unformatted.
    public static func normalize(_ text: NSMutableAttributedString) {
        for fix in fixes(for: text) {
            text.addAttribute(fix.key, value: fix.value, range: fix.range)
        }
    }

    /// The stretch of text `normalize` would change, or nil when there is nothing to repair. An editor asks
    /// first so that it can make the repair undoable.
    public static func rangeNeedingNormalization(in text: NSAttributedString) -> NSRange? {
        let ranges = fixes(for: text).map(\.range)
        guard let first = ranges.first else { return nil }
        return ranges.dropFirst().reduce(first, NSUnionRange)
    }

    private struct Fix {
        var key: NSAttributedString.Key
        var value: Int
        var range: NSRange
    }

    private static func fixes(for text: NSAttributedString) -> [Fix] {
        var fixes: [Fix] = []
        for paragraph in paragraphs(touching: NSRange(location: 0, length: text.length), in: text.string as NSString) {
            var uniform = NSRange()
            let value = text.attribute(lineKey, at: paragraph.full.location, longestEffectiveRange: &uniform, in: paragraph.full) as? Int
            let format = LineFormat(packed: value)
            if value == nil || uniform != paragraph.full {
                fixes.append(Fix(key: lineKey, value: format.packed, range: paragraph.full))
            }
            fixes += styleFixes(in: paragraph.full, of: text, forcingDefault: format.kind != .text)
        }
        return fixes
    }

    private static func styleFixes(in range: NSRange, of text: NSAttributedString, forcingDefault: Bool) -> [Fix] {
        var fixes: [Fix] = []
        text.enumerateAttribute(styleKey, in: range, options: .longestEffectiveRangeNotRequired) { value, runRange, _ in
            let packed = value as? Int
            if packed == nil || (forcingDefault && packed != 0) { fixes.append(Fix(key: styleKey, value: 0, range: runRange)) }
        }
        return fixes
    }
}

// MARK: - Packing

extension ReceiptDocument.TextStyle {
    /// Bits 0–3: bold, underline, invert, Font B. Bits 4–6: width − 1. Bits 8–10: height − 1. Default = 0.
    var packed: Int {
        let scales = ReceiptDocument.scales
        let width = min(max(widthScale, scales.lowerBound), scales.upperBound) - 1
        let height = min(max(heightScale, scales.lowerBound), scales.upperBound) - 1
        return (bold ? 1 : 0) | (underline ? 2 : 0) | (invert ? 4 : 0) | (font == .b ? 8 : 0) | width << 4 | height << 8
    }

    init(packed: Int) {
        self.init(
            bold: packed & 1 != 0, underline: packed & 2 != 0, invert: packed & 4 != 0, font: packed & 8 != 0 ? .b : .a,
            widthScale: min((packed >> 4) & 7, 5) + 1, heightScale: min((packed >> 8) & 7, 5) + 1
        )
    }
}

extension LineFormat {
    /// Bits 0–1: alignment. Bits 2–3: kind. Bits 4–7: QR cell size.
    var packed: Int {
        let cells = ReceiptDocument.qrCellSizes
        return Int(alignment.rawValue) | kind.rawValue << 2 | min(max(qrCellSize, cells.lowerBound), cells.upperBound) << 4
    }

    /// nil (no key) = the default format.
    init(packed: Int?) {
        guard let packed else { self.init(); return }
        let cells = ReceiptDocument.qrCellSizes
        self.init(
            alignment: Alignment(rawValue: UInt8(packed & 3)) ?? .left,
            kind: LineKind(rawValue: (packed >> 2) & 3) ?? .text,
            qrCellSize: min(max((packed >> 4) & 15, cells.lowerBound), cells.upperBound)
        )
    }

    init(_ line: ReceiptDocument.Line) {
        switch line.content {
        case .text: self.init(alignment: line.alignment)
        case .qrCode(_, let cellSize): self.init(alignment: line.alignment, kind: .qrCode, qrCellSize: cellSize)
        case .barcode: self.init(alignment: line.alignment, kind: .barcode)
        }
    }
}
