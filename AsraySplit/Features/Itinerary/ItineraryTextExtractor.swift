import Foundation
import PDFKit
import UIKit

/// Gets text out of an imported PDF or screenshots, entirely on device: PDFKit for text PDFs, Vision
/// OCR (the same recognizer receipts use) for scanned pages and images.
enum ItineraryTextExtractor {
    static let maxPages = 40
    static let maxImages = 10
    static let maxFileBytes = 30_000_000

    static func text(fromPDF data: Data) async throws -> String {
        guard data.count <= maxFileBytes else { throw ItineraryImportError.tooLarge }
        guard let document = PDFDocument(data: data), document.pageCount > 0 else { throw ItineraryImportError.unreadable }
        var pages: [String] = []
        for index in 0..<min(document.pageCount, maxPages) {
            guard let page = document.page(at: index) else { continue }
            let embedded = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if embedded.count >= 25 {
                pages.append(embedded)
            } else if let image = render(page) {
                // Scanned page (no text layer): OCR it.
                pages.append((try? await ReceiptTextParser.recognizeText(in: image).joined(separator: "\n")) ?? embedded)
            }
        }
        return try nonEmpty(pages.joined(separator: "\n\n"))
    }

    static func text(fromImages datas: [Data]) async throws -> String {
        var pages: [String] = []
        for data in datas.prefix(maxImages) {
            guard data.count <= maxFileBytes, let image = UIImage(data: data) else { continue }
            if let lines = try? await ReceiptTextParser.recognizeText(in: normalized(image)) { pages.append(lines.joined(separator: "\n")) }
        }
        return try nonEmpty(pages.joined(separator: "\n\n"))
    }

    private static func nonEmpty(_ text: String) throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ItineraryImportError.unreadable }
        return text
    }

    private static func render(_ page: PDFPage) -> UIImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(2, 2000 / max(bounds.width, bounds.height))
        return page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
    }

    /// Bakes in EXIF orientation so Vision reads rotated photos upright.
    private static func normalized(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: image.size)) }
    }
}
