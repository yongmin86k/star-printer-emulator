import Foundation

/// Turns a `ReceiptDocument` into the StarPRNT bytes StarXpand sends for the same content: one text action per
/// run, style commands only where the style changes. Byte layouts: docs/starprnt-command-map.md.
///
/// Every sequence here is SDK-verified (it appears in `Tests/StarEmuCoreTests/Fixtures/sdk/`), and the
/// captured documents are reproduced byte for byte. Combinations no capture shows are marked UNVERIFIED.
public enum StarPRNTEncoder {
    /// The parser gives up on an `ESC b` whose `RS` is further away than this.
    public static let maxBarcodeLength = 255
    /// Byte capacity of the largest QR code (version 40) at error correction M.
    public static let maxQRBytes = 2331

    public static func encode(_ document: ReceiptDocument) -> Data {
        var stream = Stream()
        document.lines.forEach { stream.append($0) }
        stream.finish(feedLines: document.feedLines, cut: document.cut)
        return Data(stream.bytes)
    }

    /// `ESC R 0` (USA charset) · `ESC D …` (tab stops every 8 columns) · `ESC GS ) U` (Unicode setting).
    static let prefix: [UInt8] = [0x1B, 0x52, 0x00]
        + [0x1B, 0x44] + stride(from: UInt8(8), through: 128, by: 8) + [0x00]
        + [0x1B, 0x1D, 0x29, 0x55, 0x02, 0x00, 0x40, 0x00]
    /// `ESC D NUL`: clear the tab stops.
    static let suffix: [UInt8] = [0x1B, 0x44, 0x00]
    /// Starts every text action: `ESC GS t 0x80` (UTF-8) · `ESC SP 0` · `ESC s 0 0` · `ESC t 0 0`.
    static let textPreamble: [UInt8] = [0x1B, 0x1D, 0x74, 0x80, 0x1B, 0x20, 0x00, 0x1B, 0x73, 0x00, 0x00, 0x1B, 0x74, 0x00, 0x00]
    /// `ESC b`: Code128 · HRI below · 3-dot modules · 10 mm high. The one captured combination.
    static let barcodeHeader: [UInt8] = [0x1B, 0x62, 0x06, 0x02, 0x02, 0x50]

    /// Text as the printer may receive it: a control byte inside a text action would be read as a command.
    static func printable(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where scalar == "\t" || !dropped.contains(scalar.properties.generalCategory) {
            scalars.append(scalar == "\t" ? " " : scalar)   // HT is not SDK-verified (command map #20)
        }
        return String(scalars)
    }

    private static let dropped: Set<Unicode.GeneralCategory> = [.control, .lineSeparator, .paragraphSeparator]
}

// MARK: - Style state

/// What a line or run needs the printer to be set to.
private struct Target {
    var alignment: Alignment = .left
    var style = ReceiptDocument.TextStyle()
}

/// One printer setting the encoder tracks. A value is the command's parameter bytes; all zero = power-on default.
private struct Attribute {
    let value: @Sendable (Target) -> [UInt8]
    let command: @Sendable ([UInt8]) -> [UInt8]
    /// StarXpand resets magnification after `ESC D NUL`, everything else before it.
    var resetsAfterSuffix = false

    /// In the order StarXpand's style calls appear in the captured documents.
    static let all: [Attribute] = [
        Attribute(value: { [$0.alignment.rawValue] }, command: { [0x1B, 0x1D, 0x61] + $0 }),                    // ESC GS a n
        Attribute(value: { [$0.style.font.rawValue] }, command: { [0x1B, 0x1E, 0x46] + $0 }),                    // ESC RS F n
        Attribute(value: { [scale($0.style.heightScale), scale($0.style.widthScale)] },                          // ESC i h-1 w-1
                  command: { [0x1B, 0x69] + $0 }, resetsAfterSuffix: true),
        Attribute(value: { [flag($0.style.bold)] }, command: { [0x1B, $0 == [1] ? 0x45 : 0x46] }),               // ESC E / ESC F
        Attribute(value: { [flag($0.style.underline)] }, command: { [0x1B, 0x2D] + $0 }),                        // ESC - n
        Attribute(value: { [flag($0.style.invert)] }, command: { [0x1B, $0 == [1] ? 0x34 : 0x35] }),             // ESC 4 / ESC 5
    ]

    static let defaults = values(for: Target())

    static func values(for target: Target) -> [[UInt8]] {
        all.map { $0.value(target) }
    }

    private static func scale(_ n: Int) -> UInt8 {
        UInt8(min(max(n, ReceiptDocument.scales.lowerBound), ReceiptDocument.scales.upperBound) - 1)
    }

    private static func flag(_ on: Bool) -> UInt8 {
        on ? 1 : 0
    }
}

// MARK: - Stream

private struct Stream {
    var bytes = StarPRNTEncoder.prefix
    /// Current value of each `Attribute.all` entry.
    private var state = Attribute.defaults

    mutating func append(_ line: ReceiptDocument.Line) {
        switch line.content {
        case .text(let runs): appendText(runs, alignment: line.alignment)
        case .qrCode(let content, let cellSize): appendQR(content, cellSize: cellSize, alignment: line.alignment)
        case .barcode(let content): appendBarcode(content, alignment: line.alignment)
        }
    }

    /// `[ESC a n] [ESC d n]`, then back to the defaults the next document expects.
    mutating func finish(feedLines: Int, cut: ReceiptDocument.Cut) {
        if feedLines > 0 { bytes += [0x1B, 0x61, UInt8(min(feedLines, 255))] }
        if let type = cut.cutType { bytes += [0x1B, 0x64, type.rawValue] }

        let kept = Attribute.all.indices.map { Attribute.all[$0].resetsAfterSuffix ? state[$0] : Attribute.defaults[$0] }
        transition(to: kept)
        bytes += StarPRNTEncoder.suffix
        transition(to: Attribute.defaults)
    }

    /// Changed attributes only: back-to-default first (last set, first reset), then the new values in order.
    private mutating func transition(to wanted: [[UInt8]]) {
        let changed = wanted.indices.filter { wanted[$0] != state[$0] }
        let resets = changed.filter { wanted[$0] == Attribute.defaults[$0] }.reversed()
        let sets = changed.filter { wanted[$0] != Attribute.defaults[$0] }
        for index in resets + sets {
            bytes += Attribute.all[index].command(wanted[index])
        }
        state = wanted
    }

    private mutating func transition(to alignment: Alignment, _ style: ReceiptDocument.TextStyle = .init()) {
        transition(to: Attribute.values(for: Target(alignment: alignment, style: style)))
    }

    /// One text action per run; the line feed ends the last one.
    private mutating func appendText(_ runs: [ReceiptDocument.Run], alignment: Alignment) {
        let printable = runs
            .map { (style: $0.style, text: StarPRNTEncoder.printable($0.text)) }
            .filter { !$0.text.isEmpty }
        for run in printable {
            transition(to: alignment, run.style)
            bytes += StarPRNTEncoder.textPreamble + Array(run.text.utf8)
        }
        // UNVERIFIED: a blank line as a text action that is only a line feed (no capture has one).
        if printable.isEmpty { bytes += StarPRNTEncoder.textPreamble }
        bytes.append(0x0A)
    }

    /// `ESC GS y S 0/1/2` (model 2, level M, cell size) · `ESC GS y D 1 0 nL nH d…` · `ESC GS y P`.
    private mutating func appendQR(_ content: String, cellSize: Int, alignment: Alignment) {
        let data = Array(content.utf8)
        guard !data.isEmpty, data.count <= StarPRNTEncoder.maxQRBytes else { return }
        let cells = ReceiptDocument.qrCellSizes
        transition(to: alignment)
        bytes += [0x1B, 0x1D, 0x79, 0x53, 0x30, 0x02]
        bytes += [0x1B, 0x1D, 0x79, 0x53, 0x31, 0x01]
        bytes += [0x1B, 0x1D, 0x79, 0x53, 0x32, UInt8(min(max(cellSize, cells.lowerBound), cells.upperBound))]
        bytes += [0x1B, 0x1D, 0x79, 0x44, 0x31, 0x00, UInt8(data.count & 0xFF), UInt8(data.count >> 8)] + data
        bytes += [0x1B, 0x1D, 0x79, 0x50]
    }

    /// `ESC b 6 2 2 0x50 d… RS`. Whether the firmware treats any Code128 character specially is UNVERIFIED
    /// (only digits were captured), so the data is sent as typed, reduced to printable ASCII.
    private mutating func appendBarcode(_ content: String, alignment: Alignment) {
        let data = content.unicodeScalars
            .filter { (0x20...0x7E).contains($0.value) }
            .prefix(StarPRNTEncoder.maxBarcodeLength)
            .map { UInt8($0.value) }
        guard !data.isEmpty else { return }
        transition(to: alignment)
        bytes += StarPRNTEncoder.barcodeHeader + data + [0x1E]
    }
}
