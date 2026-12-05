import Foundation

/// Encodes a bitmap as the image document StarXpand's `actionPrintImage` produces: `ESC GS S` bands for
/// StarPRNT, Star raster mode for StarGraphic (docs/starprnt-command-map.md #25, #26, 26a, 26c).
/// Both forms reproduce the captured `image.bin` of their model byte for byte.
public enum RasterEncoder {
    /// Rows per `ESC GS S` band: what the SDK sends for a full-width image.
    static let bandHeight = 8

    public static func encode(_ bitmap: PaperBitmap, commandSet: CommandSet, cut: ReceiptDocument.Cut) -> Data {
        let rows = packedRows(bitmap)
        switch commandSet {
        case .starPRNT: return Data(bands(rows, widthBytes: (bitmap.width + 7) / 8, cut: cut))
        case .starGraphic: return Data(rasterMode(rows, cut: cut))
        }
    }

    /// One byte array per dot row: MSB = leftmost dot, 1 = black.
    static func packedRows(_ bitmap: PaperBitmap) -> [[UInt8]] {
        let widthBytes = (bitmap.width + 7) / 8
        return (0..<bitmap.height).map { y in
            var row = [UInt8](repeating: 0, count: widthBytes)
            for x in 0..<bitmap.width where bitmap.ink[y * bitmap.width + x] != 0 {
                row[x / 8] |= 0x80 >> UInt8(x % 8)
            }
            return row
        }
    }

    // MARK: StarPRNT

    /// prefix · N × (`ESC GS S 1 xL xH 8 0 0` + 8 rows) · [`ESC d n`] · `ESC D NUL`
    private static func bands(_ rows: [[UInt8]], widthBytes: Int, cut: ReceiptDocument.Cut) -> [UInt8] {
        var bytes = StarPRNTEncoder.prefix
        let header: [UInt8] = [0x1B, 0x1D, 0x53, 0x01, UInt8(widthBytes & 0xFF), UInt8(widthBytes >> 8), UInt8(bandHeight), 0x00, 0x00]
        for start in stride(from: 0, to: rows.count, by: bandHeight) {
            let band = rows[start..<min(start + bandHeight, rows.count)]
            bytes += header + band.joined()
            // UNVERIFIED: the last band is padded with blank rows so every band has the captured shape.
            bytes += [UInt8](repeating: 0, count: (bandHeight - band.count) * widthBytes)
        }
        // UNVERIFIED: `ESC d` after raster bands. Both commands are SDK-verified, the pair is not captured.
        if let type = cut.cutType { bytes += [0x1B, 0x64, type.rawValue] }
        return bytes + StarPRNTEncoder.suffix
    }

    // MARK: StarGraphic

    /// `ESC * r A` (enter raster mode) · `ESC * r P 0 NUL` · `ESC * r E 1 NUL`
    private static let rasterEnter: [UInt8] = [0x1B, 0x2A, 0x72, 0x41, 0x1B, 0x2A, 0x72, 0x50, 0x30, 0x00, 0x1B, 0x2A, 0x72, 0x45, 0x31, 0x00]
    /// `ESC * r B`
    private static let rasterExit: [UInt8] = [0x1B, 0x2A, 0x72, 0x42]
    /// `ESC * r e n NUL` picks the cut (13 partial, 9 full), `ESC FF EM` ends the page with it.
    private static let rasterCuts: [ReceiptDocument.Cut: [UInt8]] = [
        .partial: [0x1B, 0x2A, 0x72, 0x65, 0x31, 0x33, 0x00, 0x1B, 0x0C, 0x19],
        .full: [0x1B, 0x2A, 0x72, 0x65, 0x39, 0x00, 0x1B, 0x0C, 0x19],
    ]

    /// enter · rows × (`b nL nH` + row) · [cut] · exit
    private static func rasterMode(_ rows: [[UInt8]], cut: ReceiptDocument.Cut) -> [UInt8] {
        var bytes = rasterEnter
        for row in rows {
            bytes += [0x62, UInt8(row.count & 0xFF), UInt8(row.count >> 8)] + row
        }
        return bytes + (rasterCuts[cut] ?? []) + rasterExit
    }
}
