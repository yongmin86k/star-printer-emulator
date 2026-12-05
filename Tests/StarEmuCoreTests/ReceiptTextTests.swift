import Foundation
import Testing
@testable import StarEmuCore

/// The editor's text model: an attributed string whose custom keys carry the receipt formatting.
@Suite struct ReceiptTextTests {
    typealias Style = ReceiptDocument.TextStyle
    typealias Line = ReceiptDocument.Line

    static let bold = Style(bold: true)

    static func text(_ string: String, _ style: Style = Style(), _ alignment: Alignment = .left) -> Line {
        Line(alignment: alignment, content: .text([.init(text: string, style: style)]))
    }

    static func editable(_ lines: [Line]) -> NSMutableAttributedString {
        NSMutableAttributedString(attributedString: ReceiptText.attributedString(from: lines))
    }

    /// Plain typed text: no custom keys at all.
    static func typed(_ string: String) -> NSMutableAttributedString {
        NSMutableAttributedString(string: string)
    }

    static func range(of substring: String, in text: NSAttributedString) -> NSRange {
        (text.string as NSString).range(of: substring)
    }

    static let sample: [Line] = [
        text("SAMPLE STORE", Style(bold: true, widthScale: 2, heightScale: 2), .center),
        Line(alignment: .center, content: .text([
            .init(text: "under", style: Style(underline: true)),
            .init(text: " inverted ", style: Style(invert: true)),
            .init(text: "font b", style: Style(font: .b, widthScale: 6, heightScale: 6)),
        ])),
        Line(content: .text([])),
        text("TOTAL  $29.99 é€", bold, .right),
        Line(alignment: .center, content: .qrCode("https://example.com/r/123", cellSize: 4)),
        Line(alignment: .right, content: .barcode("0001048")),
        Line(alignment: .center, content: .qrCode("", cellSize: 8)),
        Line(content: .text([])),
    ]

    // MARK: Conversion

    @Test func linesSurviveTheRoundTrip() {
        #expect(ReceiptText.lines(from: ReceiptText.attributedString(from: Self.sample)) == Self.sample)
    }

    @Test func everyLineEndsWithALineBreak() {
        #expect(ReceiptText.attributedString(from: [Self.text("A"), Self.text("B")]).string == "A\nB\n")
        #expect(ReceiptText.attributedString(from: []).string == "")
    }

    @Test func emptyParagraphAfterTheLastLineBreakIsNotALine() {
        #expect(ReceiptText.lines(from: Self.typed("")) == [])
        #expect(ReceiptText.lines(from: Self.typed("A")) == [Self.text("A")])
        #expect(ReceiptText.lines(from: Self.typed("A\n")) == [Self.text("A")])
        #expect(ReceiptText.lines(from: Self.typed("A\n\n")) == [Self.text("A"), Line(content: .text([]))])
        #expect(ReceiptText.lines(from: Self.typed("\n")) == [Line(content: .text([]))])
    }

    @Test func textWithoutKeysIsPlainLeftAlignedText() {
        #expect(ReceiptText.lines(from: Self.typed("one\ntwo")) == [Self.text("one"), Self.text("two")])
    }

    @Test func adjacentRunsWithTheSameStyleAreOneRun() {
        let text = Self.typed("AB")
        text.addAttribute(ReceiptText.styleKey, value: Style().packed, range: NSRange(location: 0, length: 1))
        // "B" has no key, which also means the default style.
        #expect(ReceiptText.lines(from: text) == [Self.text("AB")])
    }

    @Test func loadedTextIsWhatThePrinterCanReceive() {
        let lines = [Self.text("a\tb\u{1B}c"), Line(content: .barcode("12\n34"))]
        #expect(ReceiptText.attributedString(from: lines).string == "a bc\n1234\n")
    }

    @Test func stylesArePackedLosslessly() {
        for style in [Style(), Self.bold, Style(underline: true), Style(invert: true), Style(font: .b),
                      Style(widthScale: 6, heightScale: 1), Style(widthScale: 1, heightScale: 6),
                      Style(bold: true, underline: true, invert: true, font: .b, widthScale: 3, heightScale: 4)] {
            #expect(Style(packed: style.packed) == style)
        }
        #expect(Style().packed == 0)
        #expect(Style(packed: Style(widthScale: 99, heightScale: -2).packed) == Style(widthScale: 6, heightScale: 1))
    }

    @Test func lineFormatsArePackedLosslessly() {
        for alignment in Alignment.allCases {
            for kind in LineKind.allCases {
                for cell in ReceiptDocument.qrCellSizes {
                    let format = LineFormat(alignment: alignment, kind: kind, qrCellSize: cell)
                    #expect(LineFormat(packed: format.packed) == format)
                }
            }
        }
        #expect(LineFormat(packed: nil) == LineFormat())
    }

    // MARK: Character formatting

    @Test func updateStyleChangesOnlyTheRange() {
        let text = Self.editable([Self.text("hello world")])
        ReceiptText.updateStyle(in: Self.range(of: "world", in: text), of: text) { $0.widthScale = 2 }
        #expect(ReceiptText.lines(from: text) == [Line(content: .text([
            .init(text: "hello "),
            .init(text: "world", style: Style(widthScale: 2)),
        ]))])
    }

    @Test func updateStyleKeepsTheOtherFields() {
        let text = Self.editable([Line(content: .text([.init(text: "A", style: Self.bold), .init(text: "B")]))])
        ReceiptText.updateStyle(in: NSRange(location: 0, length: 2), of: text) { $0.underline = true }
        #expect(ReceiptText.lines(from: text) == [Line(content: .text([
            .init(text: "A", style: Style(bold: true, underline: true)),
            .init(text: "B", style: Style(underline: true)),
        ]))])
    }

    @Test func toggleTurnsOnWhenTheSelectionIsMixed() {
        let text = Self.editable([Line(content: .text([.init(text: "A", style: Self.bold), .init(text: "B")]))])
        let all = NSRange(location: 0, length: 2)
        ReceiptText.toggle(\.bold, in: all, of: text)
        #expect(ReceiptText.lines(from: text) == [Self.text("AB", Self.bold)])
        ReceiptText.toggle(\.bold, in: all, of: text)
        #expect(ReceiptText.lines(from: text) == [Self.text("AB")])
    }

    @Test func toggleLooksAtCharactersNotLineBreaks() {
        // The line break after a bold line is itself plain here: the line still counts as all bold.
        let text = Self.typed("AB\n")
        text.addAttribute(ReceiptText.styleKey, value: Self.bold.packed, range: NSRange(location: 0, length: 2))
        ReceiptText.toggle(\.bold, in: NSRange(location: 0, length: 3), of: text)
        #expect(ReceiptText.lines(from: text) == [Self.text("AB")])
    }

    @Test func stylesReportsWhatASelectionContains() {
        let text = Self.editable(Self.sample)
        #expect(ReceiptText.styles(in: Self.range(of: "SAMPLE", in: text), of: text) == [Style(bold: true, widthScale: 2, heightScale: 2)])
        #expect(ReceiptText.styles(in: Self.range(of: "under inverted", in: text), of: text) == [Style(underline: true), Style(invert: true)])
        #expect(ReceiptText.styles(in: NSRange(location: 3, length: 0), of: text).isEmpty)
    }

    @Test func stylesOfAMixedSelectionComeFromItsTextLines() {
        // A code line has no character formatting. Counted as "plain", it would make bold look half applied.
        let text = Self.editable([Self.text("AB", Self.bold), Line(content: .qrCode("code", cellSize: 4))])
        let all = NSRange(location: 0, length: text.length)
        #expect(ReceiptText.styles(in: all, of: text) == [Self.bold])
        #expect(ReceiptText.styles(in: Self.range(of: "code", in: text), of: text) == [Style()])
        ReceiptText.toggle(\.bold, in: all, of: text)
        #expect(ReceiptText.lines(from: text).first == Self.text("AB"))
    }

    // MARK: Line formatting

    @Test func updateLinesAppliesToEveryTouchedParagraph() {
        let text = Self.editable([Self.text("one"), Self.text("two"), Self.text("three")])
        let selection = NSRange(location: 2, length: 3)   // "e\ntw"
        ReceiptText.updateLines(in: selection, of: text) { $0.alignment = .center }
        #expect(ReceiptText.lines(from: text).map(\.alignment) == [.center, .center, .left])
    }

    @Test func selectionEndingAtALineStartDoesNotTouchThatLine() {
        let text = Self.editable([Self.text("one"), Self.text("two")])
        ReceiptText.updateLines(in: NSRange(location: 0, length: 4), of: text) { $0.alignment = .right }   // "one\n"
        #expect(ReceiptText.lines(from: text).map(\.alignment) == [.right, .left])
    }

    @Test func caretChangesItsOwnParagraph() {
        let text = Self.editable([Self.text("one"), Self.text("two")])
        ReceiptText.updateLines(in: NSRange(location: 5, length: 0), of: text) { $0.alignment = .right }
        #expect(ReceiptText.lines(from: text).map(\.alignment) == [.left, .right])
        #expect(ReceiptText.lineFormats(in: NSRange(location: 5, length: 0), of: text) == [LineFormat(alignment: .right)])
    }

    @Test func caretAfterTheLastLineBreakTouchesNoParagraph() {
        let text = Self.editable([Self.text("one")])
        let end = NSRange(location: text.length, length: 0)
        #expect(ReceiptText.paragraphRange(touching: end, in: text) == nil)
        #expect(ReceiptText.lineFormats(in: end, of: text).isEmpty)
        ReceiptText.updateLines(in: end, of: text) { $0.alignment = .right }
        #expect(ReceiptText.lines(from: text) == [Self.text("one")])
    }

    @Test func paragraphRangeCoversWholeParagraphs() {
        let text = Self.editable([Self.text("one"), Self.text("two"), Self.text("three")])
        #expect(ReceiptText.paragraphRange(touching: NSRange(location: 5, length: 0), in: text) == NSRange(location: 4, length: 4))
        #expect(ReceiptText.paragraphRange(touching: NSRange(location: 2, length: 3), in: text) == NSRange(location: 0, length: 8))
    }

    @Test func turningATextLineIntoACodeLineDropsItsCharacterFormatting() {
        let text = Self.editable([Self.text("12345", Style(bold: true, widthScale: 3), .center)])
        ReceiptText.updateLines(in: NSRange(location: 0, length: 0), of: text) { $0.kind = .barcode }
        #expect(ReceiptText.lines(from: text) == [Line(alignment: .center, content: .barcode("12345"))])
        ReceiptText.updateLines(in: NSRange(location: 0, length: 0), of: text) { $0.kind = .text }
        #expect(ReceiptText.lines(from: text) == [Self.text("12345", Style(), .center)])
    }

    @Test func qrCellSizeIsPerLine() {
        let text = Self.editable([Line(content: .qrCode("a", cellSize: 3)), Line(content: .qrCode("b", cellSize: 3))])
        ReceiptText.updateLines(in: NSRange(location: 2, length: 0), of: text) { $0.qrCellSize = 8 }
        #expect(ReceiptText.lines(from: text) == [Line(content: .qrCode("a", cellSize: 3)), Line(content: .qrCode("b", cellSize: 8))])
    }

    // MARK: Normalising after an edit

    @Test func joinedParagraphTakesTheFormatOfItsFirstCharacter() {
        let text = Self.editable([Self.text("AB", Style(), .center), Self.text("CD", Style(), .right)])
        text.deleteCharacters(in: NSRange(location: 2, length: 1))   // the line break between them
        ReceiptText.normalize(text)
        #expect(ReceiptText.lines(from: text) == [Self.text("ABCD", Style(), .center)])
        #expect(ReceiptText.lineFormats(in: NSRange(location: 0, length: text.length), of: text) == [LineFormat(alignment: .center)])
    }

    @Test func textJoinedOntoACodeLineBecomesPartOfTheCode() {
        let text = Self.editable([Line(content: .barcode("12")), Self.text("34", Self.bold)])
        text.deleteCharacters(in: NSRange(location: 2, length: 1))
        ReceiptText.normalize(text)
        #expect(ReceiptText.lines(from: text) == [Line(content: .barcode("1234"))])
        #expect(ReceiptText.styles(in: NSRange(location: 0, length: 4), of: text) == [Style()])
    }

    @Test func normalizeFillsInMissingKeys() {
        let text = Self.typed("one\ntwo\n")
        ReceiptText.normalize(text)
        var range = NSRange()
        #expect(text.attribute(ReceiptText.styleKey, at: 0, longestEffectiveRange: &range, in: NSRange(location: 0, length: 8)) as? Int == 0)
        #expect(range == NSRange(location: 0, length: 8))
        #expect(text.attribute(ReceiptText.lineKey, at: 0, longestEffectiveRange: &range, in: NSRange(location: 0, length: 8)) as? Int == LineFormat().packed)
        #expect(range == NSRange(location: 0, length: 8))
    }

    @Test func normalizeLeavesNormalisedTextAlone() {
        let text = Self.editable(Self.sample)
        let before = NSAttributedString(attributedString: text)
        #expect(ReceiptText.rangeNeedingNormalization(in: text) == nil)
        ReceiptText.normalize(text)
        #expect(text.isEqual(to: before))
    }

    @Test func rangeNeedingNormalizationCoversEveryRepair() {
        let text = Self.editable([Self.text("AB", Style(), .center), Self.text("CD", Style(), .right), Self.text("EF")])
        text.deleteCharacters(in: NSRange(location: 2, length: 1))   // "ABCD\nEF\n": the first paragraph now has two formats
        #expect(ReceiptText.rangeNeedingNormalization(in: text) == NSRange(location: 0, length: 5))
        ReceiptText.normalize(text)
        #expect(ReceiptText.rangeNeedingNormalization(in: text) == nil)
    }

    // MARK: Typing

    static func caret(_ location: Int) -> NSRange {
        NSRange(location: location, length: 0)
    }

    @Test func typingContinuesTheCharacterBeforeTheCaret() {
        let text = Self.editable([Line(content: .text([.init(text: "AB", style: Self.bold), .init(text: "CD")]))])
        #expect(ReceiptText.typingFormat(for: Self.caret(2), in: text).style == Self.bold)
        #expect(ReceiptText.typingFormat(for: Self.caret(3), in: text).style == Style())
    }

    @Test func typingAtALineStartTakesThatLinesFormat() {
        // The character before the caret is the line break of the line above: its format must not leak down.
        let text = Self.editable([Self.text("AB", Self.bold, .center), Self.text("CD", Style(underline: true), .right)])
        let typing = ReceiptText.typingFormat(for: Self.caret(3), in: text)
        #expect(typing.style == Style(underline: true))
        #expect(typing.line == LineFormat(alignment: .right))
    }

    @Test func typingOverASelectionContinuesItsFirstCharacter() {
        let text = Self.editable([Line(alignment: .center, content: .text([.init(text: "AB"), .init(text: "CD", style: Self.bold)]))])
        let typing = ReceiptText.typingFormat(for: NSRange(location: 2, length: 2), in: text)
        #expect(typing.style == Self.bold)
        #expect(typing.line == LineFormat(alignment: .center))
    }

    @Test func typingOnAnEmptyLineUsesItsLineBreak() {
        let text = Self.editable([Self.text("A"), Line(alignment: .center, content: .text([])), Self.text("B")])
        #expect(ReceiptText.typingFormat(for: Self.caret(2), in: text).line == LineFormat(alignment: .center))
    }

    @Test func typingInACodeLineIsUnformatted() {
        let text = Self.editable([Line(alignment: .center, content: .qrCode("abc", cellSize: 4))])
        let typing = ReceiptText.typingFormat(for: Self.caret(2), in: text)
        #expect(typing.style == Style())
        #expect(typing.line == LineFormat(alignment: .center, kind: .qrCode, qrCellSize: 4))
    }

    @Test func newLastLineKeepsAlignmentAndStyleButIsText() {
        let styled = Self.editable([Self.text("TOTAL", Self.bold, .right)])
        let afterText = ReceiptText.typingFormat(for: Self.caret(styled.length), in: styled)
        #expect(afterText.style == Self.bold)
        #expect(afterText.line == LineFormat(alignment: .right))

        let code = Self.editable([Line(alignment: .center, content: .qrCode("abc", cellSize: 4))])
        let afterCode = ReceiptText.typingFormat(for: Self.caret(code.length), in: code)
        #expect(afterCode.style == Style())
        #expect(afterCode.line == LineFormat(alignment: .center))
    }

    @Test func typingInAnEmptyDocumentUsesTheDefaults() {
        let typing = ReceiptText.typingFormat(for: Self.caret(0), in: Self.typed(""))
        #expect(typing.style == Style())
        #expect(typing.line == LineFormat())
    }

    @Test func typingAtTheEndOfAnUnterminatedLastLineContinuesIt() {
        let text = Self.typed("AB")
        text.addAttributes(ReceiptText.attributes(style: Self.bold, line: LineFormat(alignment: .center)), range: NSRange(location: 0, length: 2))
        let typing = ReceiptText.typingFormat(for: Self.caret(2), in: text)
        #expect(typing.style == Self.bold)
        #expect(typing.line == LineFormat(alignment: .center))
    }

    // MARK: Return

    /// What Return does: a line break in the typing format goes in at the caret. Returns the caret after it.
    static func pressReturn(at location: Int, in text: NSMutableAttributedString) -> Int {
        let typing = ReceiptText.typingFormat(for: caret(location), in: text)
        let lineBreak = NSAttributedString(string: "\n", attributes: ReceiptText.attributes(style: typing.style, line: typing.line))
        text.insert(lineBreak, at: location)
        return location + 1
    }

    @Test func returnAfterACodeLineLeavesAnEmptyCodeLineToReset() {
        let text = Self.editable([Line(content: .qrCode("abc", cellSize: 4)), Self.text("next")])
        let caret = Self.pressReturn(at: 3, in: text)   // "abc|" → "abc" / "|" / "next"
        #expect(ReceiptText.emptyCodeLines(around: caret, in: text) == [NSRange(location: 4, length: 1)])
    }

    @Test func returnBeforeACodeLinePushesItDownIntact() {
        let text = Self.editable([Line(content: .barcode("123"))])
        let caret = Self.pressReturn(at: 0, in: text)   // "|123" → "" / "|123": only the new empty line is reset
        #expect(ReceiptText.emptyCodeLines(around: caret, in: text) == [NSRange(location: 0, length: 1)])
    }

    @Test func returnInsideACodeLineMakesTwoCodes() {
        let text = Self.editable([Line(content: .barcode("123456"))])
        let caret = Self.pressReturn(at: 3, in: text)
        #expect(ReceiptText.emptyCodeLines(around: caret, in: text).isEmpty)
        #expect(ReceiptText.lines(from: text) == [Line(content: .barcode("123")), Line(content: .barcode("456"))])
    }

    @Test func emptyTextLinesAreNotCodeLines() {
        let text = Self.editable([Self.text("one"), Line(content: .text([]))])
        let caret = Self.pressReturn(at: 3, in: text)
        #expect(ReceiptText.emptyCodeLines(around: caret, in: text).isEmpty)
    }

    @Test func returnAtTheEndOfTheLastCodeLineStartsATextLine() {
        // "abc" has no line break yet: Return adds it, and the caret lands after the last line break.
        let text = Self.typed("abc")
        text.addAttributes(ReceiptText.attributes(style: Style(), line: LineFormat(kind: .qrCode)), range: NSRange(location: 0, length: 3))
        let caret = Self.pressReturn(at: 3, in: text)
        #expect(ReceiptText.emptyCodeLines(around: caret, in: text).isEmpty)
        #expect(ReceiptText.typingFormat(for: Self.caret(caret), in: text).line == LineFormat())
        #expect(ReceiptText.lines(from: text) == [Line(content: .qrCode("abc", cellSize: ReceiptDocument.defaultQRCellSize))])
    }

    // MARK: Input

    @Test func sanitizedInputKeepsLineBreaksAndDropsTheRest() {
        #expect(ReceiptText.sanitized("a\r\nb\rc\u{2028}d\u{2029}e\tf\u{1B}g\u{00}\n") == "a\nb\nc\nd\ne fg\n")
        #expect(ReceiptText.sanitized("plain é €") == "plain é €")
    }
}
