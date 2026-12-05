import Foundation

/// A document written in the app: lines of formatted text, QR codes and barcodes, plus how the job ends.
/// `StarPRNTEncoder` and `RasterEncoder` turn it into the bytes a printer (or this emulator) receives.
public struct ReceiptDocument: Identifiable, Codable, Sendable, Equatable {
    public enum Cut: String, Codable, Sendable, CaseIterable {
        case none, partial, full

        /// The cut StarXpand sends for `actionCut`: always the "after feed" variant.
        public var cutType: CutType? {
            switch self {
            case .none: nil
            case .partial: .partialAfterFeed
            case .full: .fullAfterFeed
            }
        }
    }

    /// Character formatting. Scales are 1…6; values outside that range are clamped when encoding.
    public struct TextStyle: Codable, Sendable, Hashable {
        public var bold: Bool
        public var underline: Bool
        public var invert: Bool
        public var font: PrinterFont
        public var widthScale: Int
        public var heightScale: Int

        public init(bold: Bool = false, underline: Bool = false, invert: Bool = false, font: PrinterFont = .a,
                    widthScale: Int = 1, heightScale: Int = 1) {
            self.bold = bold
            self.underline = underline
            self.invert = invert
            self.font = font
            self.widthScale = widthScale
            self.heightScale = heightScale
        }
    }

    /// Text in one style. No line breaks: control characters are dropped when encoding.
    public struct Run: Codable, Sendable, Equatable {
        public var text: String
        public var style: TextStyle

        public init(text: String, style: TextStyle = TextStyle()) {
            self.text = text
            self.style = style
        }
    }

    public enum Content: Codable, Sendable, Equatable {
        /// No runs = a blank line.
        case text([Run])
        /// Model 2, error correction M. `cellSize` is dots per module, 1…8.
        case qrCode(String, cellSize: Int)
        /// Code128 with the digits printed below it.
        case barcode(String)
    }

    public struct Line: Codable, Sendable, Equatable {
        public var alignment: Alignment
        public var content: Content

        public init(alignment: Alignment = .left, content: Content) {
            self.alignment = alignment
            self.content = content
        }
    }

    public static let defaultQRCellSize = 6
    public static let qrCellSizes = 1...8
    public static let scales = 1...6
    public static let feedLineRange = 0...20

    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var lines: [Line]
    /// Lines fed after the last line, before the cut.
    public var feedLines: Int
    public var cut: Cut

    public init(id: UUID = UUID(), title: String = "Untitled", createdAt: Date = Date(), lines: [Line] = [],
                feedLines: Int = 2, cut: Cut = .partial) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.lines = lines
        self.feedLines = feedLines
        self.cut = cut
    }
}

extension ReceiptDocument {
    /// "Untitled", or "Untitled 2", "Untitled 3"… when earlier ones are still around.
    public static func untitledTitle(avoiding taken: some Sequence<String>) -> String {
        let taken = Set(taken)
        guard taken.contains("Untitled") else { return "Untitled" }
        return (2...).lazy.map { "Untitled \($0)" }.first { !taken.contains($0) } ?? "Untitled"
    }
}

/// How a document is sent to a printer.
public enum PrintFormat: String, Sendable, Codable, CaseIterable {
    /// Printer commands: the printer draws the text with its own fonts.
    case text
    /// A picture of the receipt as the emulator draws it.
    case image
}

extension ReceiptDocument {
    /// What printing as text puts on paper, as one strip without the cut.
    public func bitmap() -> PaperBitmap {
        var uncut = self
        uncut.cut = .none
        let pages = Renderer.render(StarPRNTEncoder.encode(uncut))
        return pages.first?.bitmap ?? PaperBitmap(width: RenderOptions().dotsPerLine)
    }

    /// The bytes to send. StarGraphic printers are raster only, so `.text` becomes an image for them.
    public func encoded(as format: PrintFormat, for commandSet: CommandSet) -> Data {
        guard format == .text, commandSet.printsText else {
            return RasterEncoder.encode(bitmap(), commandSet: commandSet, cut: cut)
        }
        return StarPRNTEncoder.encode(self)
    }
}
