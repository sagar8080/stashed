import CoreGraphics
import FinanceCore
import Foundation
import ImageIO
import Vision

/// Reads a photographed or scanned receipt on the Mac with the system's text recognizer.
/// Nothing leaves the Mac, and only a total, a day and a merchant name are kept from the text.
public enum ReceiptReader {
    static let imageBytes = 32 * 1024 * 1024
    static let longestSide = 3000

    /// Reads one image (JPEG, PNG, HEIC or TIFF) the person chose.
    public static func read(image data: Data, calendar: Calendar = .current) async throws -> Receipt {
        try Task.checkCancellation()
        guard data.count <= imageBytes else { throw ProviderError.invalidStatement("Choose a receipt image smaller than 32 MB.") }
        // Decoding at a bounded size keeps a huge or crafted image from exhausting memory.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: longestSide, kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) >= 1,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ProviderError.invalidStatement("Choose a readable photo or scan of a receipt.")
        }
        return try await read(image: image, calendar: calendar)
    }

    public static func read(image: CGImage, calendar: Calendar = .current) async throws -> Receipt {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Corrections would turn prices and store codes into words.
        request.usesLanguageCorrection = false
        let observations: [RecognizedTextObservation]
        do { observations = try await request.perform(on: image) }
        catch {
            try Task.checkCancellation()
            throw ProviderError.invalidStatement("This Mac could not read the receipt. Try a clearer photo.")
        }
        try Task.checkCancellation()
        let pieces = observations.prefix(2000).compactMap { observation -> (text: String, box: CGRect)? in
            guard let text = observation.topCandidates(1).first?.string, text.utf8.count <= 512 else { return nil }
            return (text, observation.boundingBox.cgRect)
        }
        let receipt = ReceiptParser.parse(lines: lines(from: pieces), calendar: calendar)
        guard receipt.total != nil else { throw ProviderError.invalidStatement("No total could be read from this receipt. Try a clearer photo.") }
        return receipt
    }

    /// Joins recognized pieces into printed lines, top to bottom. A receipt's label and its price
    /// are recognized apart ("Total" on the left, "10.73" on the right), so pieces whose centres
    /// sit at the same height become one line, left to right. Boxes have their origin at the
    /// bottom left, as Vision reports them.
    static func lines(from pieces: [(text: String, box: CGRect)]) -> [String] {
        var rows: [(midY: CGFloat, height: CGFloat, pieces: [(text: String, box: CGRect)])] = []
        for piece in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = rows.indices.last, abs(rows[last].midY - piece.box.midY) <= max(rows[last].height, piece.box.height) / 2 {
                rows[last].pieces.append(piece)
            } else {
                rows.append((piece.box.midY, piece.box.height, [piece]))
            }
        }
        return rows.map { row in row.pieces.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }
    }
}
