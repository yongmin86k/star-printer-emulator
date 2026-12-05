import Foundation
import Testing
@testable import StarEmuCore

/// The encoder must emit what StarXpand emits for the same builder calls: each document below mirrors a
/// scenario in tools/sdk-probe/Sources/Scenarios.swift and is compared with that scenario's captured bytes.
@Suite struct StarPRNTEncoderTests {
    typealias Style = ReceiptDocument.TextStyle
    typealias Line = ReceiptDocument.Line

    static let prefix = hex("1b 52 00  1b 44 08 10 18 20 28 30 38 40 48 50 58 60 68 70 78 80 00  1b 1d 29 55 02 00 40 00")
    static let preamble = hex("1b 1d 74 80  1b 20 00  1b 73 00 00  1b 74 00 00")
    static let suffix = hex("1b 44 00")

    /// No end feed and no cut, like the single-feature scenarios.
    static func document(_ lines: [Line], feed: Int = 0, cut: ReceiptDocument.Cut = .none) -> ReceiptDocument {
        ReceiptDocument(title: "test", lines: lines, feedLines: feed, cut: cut)
    }

    static func text(_ string: String, _ style: Style = Style(), _ alignment: Alignment = .left) -> Line {
        Line(alignment: alignment, content: .text([.init(text: string, style: style)]))
    }

    static let url = "https://example.com/r/123"

    static let scenarios: [String: ReceiptDocument] = [
        "t-plain": document([text("A")]),
        "t-bold": document([text("A", Style(bold: true))]),
        "t-center": document([text("A", Style(), .center)]),
        "t-right": document([text("A", Style(), .right)]),
        "t-mag2x3": document([text("A", Style(widthScale: 2, heightScale: 3))]),
        "t-invert": document([text("A", Style(invert: true))]),
        "t-underline": document([text("A", Style(underline: true))]),
        "t-fontb": document([text("A", Style(font: .b))]),
        "t-utf8": document([text("é ü ñ € ¥")]),
        "t-feedline": document([text("A")], feed: 3),
        "t-cut-partial": document([text("A")], cut: .partial),
        "t-cut-full": document([text("A")], cut: .full),
        "qr": document([Line(content: .qrCode(url, cellSize: 6))]),
        "barcode": document([Line(content: .barcode("123456"))]),
        "receipt": document([
            text("SAMPLE STORE", Style(bold: true, widthScale: 2, heightScale: 2), .center),
            text("123 Main St", Style(), .center),
            text(String(repeating: "-", count: 48)),
            text("Item A                                     $9.99"),
            text("Item B x2                                 $20.00"),
            text("TOTAL                                     $29.99", Style(bold: true)),
            Line(alignment: .center, content: .qrCode(url, cellSize: 4)),
        ], feed: 2, cut: .partial),
    ]

    @Test(arguments: scenarios.keys.sorted())
    func matchesSDKFixture(name: String) throws {
        let document = try #require(Self.scenarios[name])
        let encoded = StarPRNTEncoder.encode(document)
        #expect(encoded.hexString == Fixture.sdk(name).hexString)
    }

    private func body(_ lines: [Line], feed: Int = 0, cut: ReceiptDocument.Cut = .none) -> String {
        StarPRNTEncoder.encode(Self.document(lines, feed: feed, cut: cut)).hexString
    }

    private func expected(_ parts: Data...) -> String {
        parts.reduce(Data(), +).hexString
    }

    // MARK: Transitions

    @Test func emptyDocumentIsPrefixAndSuffix() {
        #expect(body([]) == expected(Self.prefix, Self.suffix))
    }

    @Test func eachRunIsItsOwnTextAction() {
        let line = Line(content: .text([.init(text: "A", style: Style(bold: true)), .init(text: "B")]))
        #expect(body([line]) == expected(
            Self.prefix,
            hex("1b 45"), Self.preamble, hex("41"),
            hex("1b 46"), Self.preamble, hex("42 0a"),
            Self.suffix
        ))
    }

    @Test func resetsComeBeforeSetsInReverseOrder() {
        let lines = [
            Self.text("A", Style(bold: true, underline: true)),
            Self.text("B", Style(invert: true), .right),
        ]
        #expect(body(lines) == expected(
            Self.prefix,
            hex("1b 45  1b 2d 01"), Self.preamble, hex("41 0a"),
            hex("1b 2d 00  1b 46"), hex("1b 1d 61 02  1b 34"), Self.preamble, hex("42 0a"),
            hex("1b 35  1b 1d 61 00"), Self.suffix
        ))
    }

    @Test func changeBetweenTwoNonDefaultValuesIsOneCommand() {
        let lines = [
            Self.text("A", Style(widthScale: 2, heightScale: 2), .center),
            Self.text("B", Style(widthScale: 3, heightScale: 1), .right),
        ]
        #expect(body(lines) == expected(
            Self.prefix,
            hex("1b 1d 61 01  1b 69 01 01"), Self.preamble, hex("41 0a"),
            hex("1b 1d 61 02  1b 69 00 02"), Self.preamble, hex("42 0a"),
            hex("1b 1d 61 00"), Self.suffix, hex("1b 69 00 00")
        ))
    }

    @Test func unchangedStyleEmitsNoCommands() {
        let bold = Style(bold: true)
        #expect(body([Self.text("A", bold), Self.text("B", bold)]) == expected(
            Self.prefix,
            hex("1b 45"), Self.preamble, hex("41 0a"), Self.preamble, hex("42 0a"),
            hex("1b 46"), Self.suffix
        ))
    }

    @Test func feedAndCutComeBeforeTheEndResets() {
        let style = Style(bold: true, underline: true, invert: true, font: .b, widthScale: 2, heightScale: 2)
        #expect(body([Self.text("A", style, .center)], feed: 4, cut: .full) == expected(
            Self.prefix,
            hex("1b 1d 61 01  1b 1e 46 01  1b 69 01 01  1b 45  1b 2d 01  1b 34"), Self.preamble, hex("41 0a"),
            hex("1b 61 04  1b 64 02"),
            hex("1b 35  1b 2d 00  1b 46  1b 1e 46 00  1b 1d 61 00"), Self.suffix, hex("1b 69 00 00")
        ))
    }

    @Test func codeLinesUseTheDefaultTextStyle() {
        let lines = [
            Self.text("A", Style(bold: true, widthScale: 2, heightScale: 2)),
            Line(alignment: .center, content: .barcode("42")),
        ]
        #expect(body(lines) == expected(
            Self.prefix,
            hex("1b 69 01 01  1b 45"), Self.preamble, hex("41 0a"),
            hex("1b 46  1b 69 00 00  1b 1d 61 01"), hex("1b 62 06 02 02 50 34 32 1e"),
            hex("1b 1d 61 00"), Self.suffix
        ))
    }

    /// UNVERIFIED combination: no fixture has a text action that is only a line feed.
    @Test func blankLineIsATextActionWithOnlyALineFeed() {
        let lines = [Self.text("A", Style(bold: true)), Line(content: .text([])), Self.text("B", Style(bold: true))]
        #expect(body(lines) == expected(
            Self.prefix,
            hex("1b 45"), Self.preamble, hex("41 0a"),
            Self.preamble, hex("0a"),
            Self.preamble, hex("42 0a"),
            hex("1b 46"), Self.suffix
        ))
    }

    @Test func emptyRunsAreSkipped() {
        let line = Line(content: .text([.init(text: "", style: Style(bold: true)), .init(text: "A")]))
        #expect(body([line]) == body([Self.text("A")]))
    }

    // MARK: Parameters

    @Test func scalesAreClampedToOneThroughSix() {
        let lines = [Self.text("A", Style(widthScale: 9, heightScale: 0))]
        #expect(body(lines) == expected(
            Self.prefix, hex("1b 69 00 05"), Self.preamble, hex("41 0a"), Self.suffix, hex("1b 69 00 00")
        ))
    }

    @Test func feedIsClampedToOneByte() {
        #expect(body([], feed: 999) == expected(Self.prefix, hex("1b 61 ff"), Self.suffix))
        #expect(body([], feed: -3) == expected(Self.prefix, Self.suffix))
    }

    @Test func qrLengthIsSixteenBitLittleEndian() {
        let content = String(repeating: "x", count: 300)
        let encoded = body([Line(content: .qrCode(content, cellSize: 3))])
        #expect(encoded.contains("1b 1d 79 53 32 03 1b 1d 79 44 31 00 2c 01 78 78"))
    }

    @Test func qrCellSizeIsClampedToOneThroughEight() {
        #expect(body([Line(content: .qrCode("x", cellSize: 40))]).contains("1b 1d 79 53 32 08"))
        #expect(body([Line(content: .qrCode("x", cellSize: 0))]).contains("1b 1d 79 53 32 01"))
    }

    // MARK: Sanitising

    @Test func controlCharactersNeverReachTheStream() {
        let dirty = "A\u{1B}d\u{00}\tB\u{7F}\r\n\u{2028}C\u{85}"
        #expect(body([Self.text(dirty)]) == body([Self.text("Ad BC")]))
    }

    @Test func barcodeKeepsOnlyPrintableASCII() {
        let dirty = Line(content: .barcode("12\u{1E}é3\n4"))
        #expect(body([dirty]) == body([Line(content: .barcode("1234"))]))
    }

    @Test func barcodeLongerThanTheParserLimitIsTruncated() {
        let long = Line(content: .barcode(String(repeating: "7", count: 400)))
        let commands = StarPRNTParser.parse(StarPRNTEncoder.encode(Self.document([long])))
        let barcodes = commands.compactMap { if case .barcode(let spec) = $0 { spec } else { nil } }
        #expect(barcodes.map(\.data.count) == [StarPRNTEncoder.maxBarcodeLength])
        #expect(!commands.contains { if case .malformed = $0 { true } else { false } })
    }

    @Test func qrLargerThanAnyQRCodeEmitsNothing() {
        let fits = String(repeating: "x", count: StarPRNTEncoder.maxQRBytes)
        #expect(body([Line(content: .qrCode(fits, cellSize: 1))]).contains("1b 1d 79 50"))
        #expect(body([Line(content: .qrCode(fits + "x", cellSize: 1))]) == body([]))
    }

    @Test func emptyCodeLinesEmitNothing() {
        let lines = [
            Line(alignment: .center, content: .qrCode("", cellSize: 6)),
            Line(alignment: .right, content: .barcode("\u{1B}")),
        ]
        #expect(body(lines) == body([]))
    }

    // MARK: Round trip through the parser and renderer

    static let everything = document([
        text("HEADER", Style(bold: true, widthScale: 2, heightScale: 2), .center),
        Line(alignment: .center, content: .text([
            .init(text: "under", style: Style(underline: true)),
            .init(text: " inverted ", style: Style(invert: true)),
            .init(text: "font b", style: Style(font: .b)),
        ])),
        Line(content: .text([])),
        text("tall", Style(widthScale: 1, heightScale: 6), .right),
        text("wide é ü €", Style(widthScale: 6, heightScale: 1)),
        Line(alignment: .center, content: .qrCode(url, cellSize: 5)),
        Line(alignment: .right, content: .barcode("0001048")),
    ], feed: 3, cut: .partial)

    @Test func everyFeatureParsesWithoutUnknownOrMalformedCommands() {
        let commands = StarPRNTParser.parse(StarPRNTEncoder.encode(Self.everything))
        let bad = commands.filter {
            switch $0 {
            case .unknown, .malformed: true
            default: false
            }
        }
        #expect(bad.isEmpty)
        #expect(commands.contains(.qrPrint))
        #expect(commands.contains(.cut(.partialAfterFeed)))
        #expect(commands.contains(.magnify(width: 6, height: 1)))
        #expect(commands.contains(.feedLines(3)))
    }

    @Test func everyFeatureRendersWithoutWarnings() throws {
        let pages = Renderer.render(StarPRNTEncoder.encode(Self.everything))
        let page = try #require(pages.first)
        #expect(pages.count == 1)
        #expect(page.cut == .partialAfterFeed)
        #expect(page.warnings.isEmpty)
        #expect(page.bitmap.inkCount > 0)
    }

    @Test func leavesThePrinterInItsDefaultState() {
        // A second document printed after this one must look like it would on its own.
        let plain = StarPRNTEncoder.encode(Self.document([Self.text("A")]))
        let alone = Renderer.render(plain)
        let after = Renderer.render(StarPRNTEncoder.encode(Self.everything) + plain)
        #expect(after.last?.bitmap == alone.last?.bitmap)
    }
}
