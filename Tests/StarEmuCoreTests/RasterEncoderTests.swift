import Foundation
import Testing
@testable import StarEmuCore

@Suite struct RasterEncoderTests {
    static func tsp(_ name: String) -> Data { Fixture.data("sdk-tsp100iiiw/\(name).bin") }

    /// Deterministic noise, `height` rows of full-width paper.
    static func noise(height: Int, seed: UInt64 = 7) -> PaperBitmap {
        var rng = SplitMix64(seed: seed)
        var bitmap = PaperBitmap(width: 576, height: height)
        for y in 0..<height {
            bitmap.blitPackedRow((0..<72).map { _ in UInt8.random(in: 0...255, using: &rng) }, x: 0, y: y)
        }
        return bitmap
    }

    // MARK: SDK captures

    @Test func reproducesTheStarPRNTImageCapture() throws {
        let capture = Fixture.sdk("image")
        let bitmap = try #require(Renderer.render(capture).first?.bitmap)
        let encoded = RasterEncoder.encode(bitmap, commandSet: .starPRNT, cut: .none)
        #expect(encoded.count == capture.count)
        #expect(encoded == capture)
    }

    @Test func reproducesTheStarGraphicImageCapture() throws {
        let capture = Self.tsp("image")
        let bitmap = try #require(Renderer.render(capture).first?.bitmap)
        let encoded = RasterEncoder.encode(bitmap, commandSet: .starGraphic, cut: .none)
        #expect(encoded.count == capture.count)
        #expect(encoded == capture)
    }

    /// StarGraphic documents that print nothing are exactly header + cut + exit.
    @Test(arguments: [("t-plain", ReceiptDocument.Cut.none), ("t-cut-partial", .partial), ("t-cut-full", .full)])
    func starGraphicCutMatchesTheCapture(name: String, cut: ReceiptDocument.Cut) {
        let encoded = RasterEncoder.encode(PaperBitmap(width: 576), commandSet: .starGraphic, cut: cut)
        #expect(encoded.hexString == Self.tsp(name).hexString)
    }

    @Test func starGraphicEndsLikeTheCapturedReceipt() {
        let encoded = RasterEncoder.encode(Self.noise(height: 5), commandSet: .starGraphic, cut: .partial)
        #expect(encoded.suffix(14) == Self.tsp("receipt").suffix(14))
    }

    /// UNVERIFIED combination: no capture has a cut after `ESC GS S` bands. The cut and the suffix are
    /// the ones a text document ends with.
    @Test(arguments: [("t-cut-partial", ReceiptDocument.Cut.partial), ("t-cut-full", .full)])
    func starPRNTCutIsTheTextDocumentCut(name: String, cut: ReceiptDocument.Cut) {
        let encoded = RasterEncoder.encode(Self.noise(height: 8), commandSet: .starPRNT, cut: cut)
        #expect(encoded.suffix(6) == Fixture.sdk(name).suffix(6))
    }

    @Test func starPRNTEmptyBitmapIsPrefixAndSuffix() {
        let encoded = RasterEncoder.encode(PaperBitmap(width: 576), commandSet: .starPRNT, cut: .none)
        #expect(encoded == Data(StarPRNTEncoder.prefix + StarPRNTEncoder.suffix))
    }

    // MARK: Round trips

    @Test(arguments: [1, 7, 8, 9, 13, 96, 301])
    func starGraphicRoundTripsAnyHeight(height: Int) throws {
        let bitmap = Self.noise(height: height)
        let pages = Renderer.render(RasterEncoder.encode(bitmap, commandSet: .starGraphic, cut: .none))
        #expect(pages.map(\.bitmap) == [bitmap])
        #expect(pages.flatMap(\.warnings).isEmpty)
    }

    /// UNVERIFIED on hardware: the last band is padded with blank rows to the 8 rows every captured band has.
    @Test(arguments: [1, 7, 8, 9, 13, 96, 301])
    func starPRNTRoundTripsWithBlankPadding(height: Int) throws {
        let bitmap = Self.noise(height: height)
        let pages = Renderer.render(RasterEncoder.encode(bitmap, commandSet: .starPRNT, cut: .none))
        let printed = try #require(pages.first?.bitmap)
        var padded = bitmap
        padded.extend(toHeight: (height + 7) / 8 * 8)
        #expect(pages.count == 1)
        #expect(printed == padded)
        #expect(pages.flatMap(\.warnings).isEmpty)
    }

    @Test(arguments: [CommandSet.starPRNT, .starGraphic])
    func everyBandIsACapturedShape(commandSet: CommandSet) {
        let commands = StarPRNTParser.parse(RasterEncoder.encode(Self.noise(height: 20), commandSet: commandSet, cut: .partial))
        let bands = commands.compactMap { if case .raster(let band) = $0 { band } else { nil } }
        let rows = commands.compactMap { if case .rasterLine(let row) = $0 { row } else { nil } }
        switch commandSet {
        case .starPRNT:
            #expect(bands.map(\.height) == [8, 8, 8])
            #expect(bands.allSatisfy { $0.widthBytes == 72 })
            #expect(rows.isEmpty)
        case .starGraphic:
            #expect(rows.count == 20)
            #expect(rows.allSatisfy { $0.count == 72 })
            #expect(bands.isEmpty)
        }
        #expect(!commands.contains { if case .unknown = $0 { true } else if case .malformed = $0 { true } else { false } })
    }

    @Test(arguments: [CommandSet.starPRNT, .starGraphic])
    func cutEndsThePage(commandSet: CommandSet) {
        let bitmap = Self.noise(height: 16)
        let partial = Renderer.render(RasterEncoder.encode(bitmap, commandSet: commandSet, cut: .partial))
        let full = Renderer.render(RasterEncoder.encode(bitmap, commandSet: commandSet, cut: .full))
        #expect(partial.map(\.cut) == [.partialAfterFeed])
        #expect(full.map(\.cut) == [.fullAfterFeed])
    }

    // MARK: Documents

    static let document = ReceiptDocument(title: "raster", lines: [
        .init(alignment: .center, content: .text([.init(text: "HELLO", style: .init(bold: true, widthScale: 2, heightScale: 2))])),
        .init(content: .text([.init(text: "plain line")])),
        .init(alignment: .center, content: .qrCode("https://example.com/r/123", cellSize: 4)),
    ], feedLines: 2, cut: .partial)

    @Test func profilesKnowTheirCommandSet() {
        #expect(DeviceProfile.mcPrint3.commandSet == .starPRNT)
        #expect(DeviceProfile.tsp100IIIW.commandSet == .starGraphic)
        #expect(CommandSet.starPRNT.printsText)
        #expect(!CommandSet.starGraphic.printsText)
    }

    @Test func textFormatIsTheTextEncoding() {
        #expect(Self.document.encoded(as: .text, for: .starPRNT) == StarPRNTEncoder.encode(Self.document))
    }

    @Test func bitmapIsTheTextPrintoutWithoutItsCut() throws {
        var uncut = Self.document
        uncut.cut = .none
        let printed = try #require(Renderer.render(StarPRNTEncoder.encode(uncut)).first?.bitmap)
        #expect(Self.document.bitmap() == printed)
        #expect(printed.height == 56 + 32 + 100 + 64)   // 2× line · line · 25 modules × 4 dots · 2 fed lines
    }

    @Test func emptyDocumentHasAnEmptyBitmap() {
        let bitmap = ReceiptDocument(feedLines: 0).bitmap()
        #expect(bitmap.width == 576)
        #expect(bitmap.height == 0)
    }

    @Test(arguments: [CommandSet.starPRNT, .starGraphic])
    func imageFormatPrintsWhatTextFormatPrints(commandSet: CommandSet) throws {
        let text = try #require(Renderer.render(Self.document.encoded(as: .text, for: .starPRNT)).first)
        let pages = Renderer.render(Self.document.encoded(as: .image, for: commandSet))
        let image = try #require(pages.first)
        let uncut = Self.document.bitmap()
        #expect(pages.count == 1)
        #expect(image.cut == text.cut)
        #expect(image.bitmap.inkCount == text.bitmap.inkCount)
        #expect(Array(image.bitmap.ink.prefix(uncut.ink.count)) == uncut.ink)
        #expect(image.bitmap.height - text.bitmap.height < RasterEncoder.bandHeight)   // only band padding differs
    }

    /// StarGraphic printers are raster only, so there is no text encoding to give them.
    @Test func starGraphicTextFallsBackToAnImage() {
        let commands = StarPRNTParser.parse(Self.document.encoded(as: .text, for: .starGraphic))
        #expect(commands.first == .rasterMode(true))
        #expect(!commands.contains { if case .text = $0 { true } else { false } })
        #expect(Self.document.encoded(as: .text, for: .starGraphic) == Self.document.encoded(as: .image, for: .starGraphic))
    }
}
