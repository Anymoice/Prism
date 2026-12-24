import AppKit
import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Essential offline native PDF operations powered by `PDFKit`, `CoreGraphics`, and `Vision`.
public enum PDFOperationsService {
    public enum CompressionQuality: String, CaseIterable, Identifiable, Sendable {
        case printQuality = "打印级清晰 (200 DPI)"
        case screenReading = "屏幕阅读均衡 (130 DPI)"
        case compact = "极限瘦身 (85 DPI)"

        public var id: String { rawValue }

        fileprivate var targetDPI: CGFloat {
            switch self {
            case .printQuality: return 200
            case .screenReading: return 130
            case .compact: return 85
            }
        }

        fileprivate var jpegQuality: CGFloat {
            switch self {
            case .printQuality: return 0.82
            case .screenReading: return 0.65
            case .compact: return 0.48
            }
        }
    }

    // MARK: - Merge Multiple PDFs

    public static func mergePDFs(urls: [URL], outputURL: URL) throws {
        let merged = PDFDocument()
        var insertIndex = 0
        for url in urls {
            guard let doc = PDFDocument(url: url) else { continue }
            for i in 0..<doc.pageCount {
                if let page = doc.page(at: i) {
                    merged.insert(page, at: insertIndex)
                    insertIndex += 1
                }
            }
        }
        merged.write(to: outputURL)
    }

    // MARK: - Split / Extract Page Range (1-based inclusive)

    public static func extractPageRange(
        from document: PDFDocument,
        range: ClosedRange<Int>,
        outputURL: URL
    ) {
        let outDoc = PDFDocument()
        var targetIdx = 0
        let lower = max(range.lowerBound - 1, 0)
        let upper = min(range.upperBound - 1, document.pageCount - 1)
        guard lower <= upper else { return }

        for idx in lower...upper {
            if let pageCopy = document.page(at: idx)?.copy() as? PDFPage {
                outDoc.insert(pageCopy, at: targetIdx)
                targetIdx += 1
            }
        }
        outDoc.write(to: outputURL)
    }

    // MARK: - Offline CoreGraphics PDF Compression

    public static func compressPDF(
        document: PDFDocument,
        quality: CompressionQuality,
        outputURL: URL
    ) {
        let outDoc = PDFDocument()
        let scale = quality.targetDPI / 72.0

        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let pixelWidth = max(Int(box.width * scale), 1)
            let pixelHeight = max(Int(box.height * scale), 1)

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: pixelWidth,
                height: pixelHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { continue }

            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            ctx.saveGState()
            ctx.scaleBy(x: scale, y: scale)
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()

            if let cg = ctx.makeImage() {
                let bitmap = NSBitmapImageRep(cgImage: cg)
                if let jpgData = bitmap.representation(
                    using: .jpeg,
                    properties: [.compressionFactor: quality.jpegQuality]
                ),
                   let compressedNSImage = NSImage(data: jpgData),
                   let newPage = PDFPage(image: compressedNSImage) {
                    newPage.setBounds(box, for: .mediaBox)
                    outDoc.insert(newPage, at: outDoc.pageCount)
                }
            }
        }
        outDoc.write(to: outputURL)
    }

    // MARK: - Password Encryption

    public static func writeEncrypted(
        document: PDFDocument,
        userPassword: String,
        ownerPassword: String,
        outputURL: URL
    ) -> Bool {
        let opts: [PDFDocumentWriteOption: Any] = [
            .userPasswordOption: userPassword,
            .ownerPasswordOption: ownerPassword.isEmpty ? userPassword : ownerPassword
        ]
        return document.write(to: outputURL, withOptions: opts)
    }

    // MARK: - Images <-> PDF Conversion

    public static func imagesToPDF(imageURLs: [URL], outputURL: URL) {
        let doc = PDFDocument()
        for url in imageURLs {
            if let img = NSImage(contentsOf: url), let page = PDFPage(image: img) {
                doc.insert(page, at: doc.pageCount)
            }
        }
        doc.write(to: outputURL)
    }

    public static func exportPagesAsPNG(document: PDFDocument, outputDirectory: URL) throws {
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let scale: CGFloat = 2.0
            let img = page.thumbnail(of: NSSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
            if let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                let target = outputDirectory.appendingPathComponent(String(format: "Page-%03d.png", i + 1))
                try png.write(to: target, options: .atomic)
            }
        }
    }

    // MARK: - Offline Vision OCR Across Scanned PDF Pages

    @MainActor
    public static func recognizeAllPagesText(document: PDFDocument) async -> String {
        var collected: [String] = []
        for idx in 0..<document.pageCount {
            guard let page = document.page(at: idx) else { continue }
            let existing = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !existing.isEmpty {
                collected.append("--- 第 \(idx + 1) 页 ---\n\(existing)")
                continue
            }
            let box = page.bounds(for: .mediaBox)
            let thumb = page.thumbnail(of: NSSize(width: box.width * 2, height: box.height * 2), for: .mediaBox)
            if let cg = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil),
               let ocr = try? await VisionOCRService.recognizeTextAndCodes(from: cg),
               !ocr.fullText.isEmpty {
                collected.append("--- 第 \(idx + 1) 页 (Vision OCR) ---\n\(ocr.fullText)")
            }
        }
        return collected.joined(separator: "\n\n")
    }
}
