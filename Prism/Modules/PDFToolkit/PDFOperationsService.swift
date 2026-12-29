import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import UniformTypeIdentifiers
import Vision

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

    /// Unlocks a password-protected PDF using a known password and writes an unencrypted copy.
    public static func writeDecrypted(
        inputURL: URL,
        password: String,
        outputURL: URL
    ) -> Bool {
        guard let doc = PDFDocument(url: inputURL) else { return false }
        if doc.isLocked {
            guard doc.unlock(withPassword: password) else { return false }
        }
        return doc.write(to: outputURL)
    }

    // MARK: - Auto-Crop White Margins & Flatten Annotations / Signatures

    /// Detects non-white content bounds on every page and tightens `.cropBox` with `paddingPoints` margin.
    @MainActor
    public static func autoCropMargins(document: PDFDocument, paddingPoints: CGFloat = 14) -> Int {
        var croppedCount = 0
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            let media = page.bounds(for: .mediaBox)
            guard media.width > 40, media.height > 40 else { continue }

            let sampleW = max(Int(media.width * 0.5), 64)
            let sampleH = max(Int(media.height * 0.5), 64)
            var pixels = [UInt8](repeating: 255, count: sampleW * sampleH * 4)
            guard let ctx = CGContext(
                data: &pixels,
                width: sampleW,
                height: sampleH,
                bitsPerComponent: 8,
                bytesPerRow: sampleW * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { continue }

            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: sampleW, height: sampleH))
            ctx.saveGState()
            ctx.scaleBy(x: CGFloat(sampleW) / media.width, y: CGFloat(sampleH) / media.height)
            ctx.translateBy(x: -media.minX, y: -media.minY)
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()

            var minX = sampleW, minY = sampleH, maxX = 0, maxY = 0
            var foundInk = false
            for row in 0..<sampleH {
                let rowBase = row * sampleW * 4
                for col in 0..<sampleW {
                    let off = rowBase + col * 4
                    if pixels[off] < 245 || pixels[off + 1] < 245 || pixels[off + 2] < 245 {
                        foundInk = true
                        if col < minX { minX = col }
                        if col > maxX { maxX = col }
                        if row < minY { minY = row }
                        if row > maxY { maxY = row }
                    }
                }
            }
            guard foundInk, maxX > minX, maxY > minY else { continue }

            // Note: CGBitmapContext row 0 is top of image, whereas PDF mediaBox Y=0 is bottom!
            let sx = media.width / CGFloat(sampleW)
            let sy = media.height / CGFloat(sampleH)
            let pdfMinX = max(media.minX + CGFloat(minX) * sx - paddingPoints, media.minX)
            let pdfMaxX = min(media.minX + CGFloat(maxX + 1) * sx + paddingPoints, media.maxX)
            let pdfMinY = max(media.minY + CGFloat(sampleH - 1 - maxY) * sy - paddingPoints, media.minY)
            let pdfMaxY = min(media.minY + CGFloat(sampleH - minY) * sy + paddingPoints, media.maxY)

            let newBox = CGRect(
                x: pdfMinX,
                y: pdfMinY,
                width: max(pdfMaxX - pdfMinX, 36),
                height: max(pdfMaxY - pdfMinY, 36)
            )
            page.setBounds(newBox, for: .cropBox)
            croppedCount += 1
        }
        return croppedCount
    }

    /// Bakes all interactive annotations, highlights, and vector ink signatures permanently into page artwork.
    public static func flattenDocument(document: PDFDocument, outputURL: URL) -> Bool {
        guard document.pageCount > 0 else { return false }
        var firstBox = document.page(at: 0)?.bounds(for: .cropBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: outputURL as CFURL),
              let pdfCtx = CGContext(consumer: consumer, mediaBox: &firstBox, nil) else {
            return false
        }

        for idx in 0..<document.pageCount {
            guard let page = document.page(at: idx) else { continue }
            let box = page.bounds(for: .cropBox)
            let pageInfo = [kCGPDFContextMediaBox: NSValue(rect: box)] as CFDictionary
            pdfCtx.beginPDFPage(pageInfo)
            page.draw(with: .cropBox, to: pdfCtx)
            pdfCtx.endPDFPage()
        }
        pdfCtx.closePDF()
        return true
    }

    // MARK: - Physical Text Redaction & Batch Page Numbers

    public static let redactionAnnotationTag = "PRISM_REDACTION"

    /// Marks the given `PDFSelection` with opaque black redaction blocks tagged for physical raster burn-in.
    @MainActor
    public static func markSelectionForRedaction(_ selection: PDFSelection) -> Int {
        var added = 0
        for lineSel in selection.selectionsByLine() {
            guard let page = lineSel.pages.first else { continue }
            let bounds = lineSel.bounds(for: page).insetBy(dx: -1.5, dy: -1.0)
            let box = PDFAnnotation(bounds: bounds, forType: .square, withProperties: nil)
            box.userName = redactionAnnotationTag
            box.color = .black
            box.interiorColor = .black
            let border = PDFBorder()
            border.lineWidth = 1.0
            box.border = border
            page.addAnnotation(box)
            added += 1
        }
        return added
    }

    /// Permanently destroys underlying PDF text/vector streams on every page containing a `PRISM_REDACTION` mark
    /// by rasterizing redacted pages at 216 DPI with opaque black bars, while keeping unredacted pages 100% vector.
    @MainActor
    public static func exportPhysicallyRedactedPDF(document: PDFDocument, outputURL: URL) -> (success: Bool, redactedPages: Int) {
        guard document.pageCount > 0 else { return (false, 0) }
        let outDoc = PDFDocument()
        var burnedPages = 0

        for idx in 0..<document.pageCount {
            guard let page = document.page(at: idx) else { continue }
            let hasRedaction = page.annotations.contains { $0.userName == redactionAnnotationTag }

            if hasRedaction {
                let media = page.bounds(for: .mediaBox)
                let scale: CGFloat = 3.0 // 216 DPI crisp raster burn-in
                let pxW = max(Int(media.width * scale), 1)
                let pxH = max(Int(media.height * scale), 1)
                guard let ctx = CGContext(
                    data: nil,
                    width: pxW,
                    height: pxH,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) else { continue }

                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
                ctx.saveGState()
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -media.minX, y: -media.minY)
                page.draw(with: .mediaBox, to: ctx)
                // Paint guaranteed opaque black bars over every redaction rect
                ctx.setFillColor(NSColor.black.cgColor)
                for ann in page.annotations where ann.userName == redactionAnnotationTag {
                    ctx.fill(ann.bounds)
                }
                ctx.restoreGState()

                if let cg = ctx.makeImage() {
                    let nsImg = NSImage(cgImage: cg, size: media.size)
                    if let safePage = PDFPage(image: nsImg) {
                        safePage.setBounds(media, for: .mediaBox)
                        outDoc.insert(safePage, at: outDoc.pageCount)
                        burnedPages += 1
                    }
                }
            } else if let cleanCopy = page.copy() as? PDFPage {
                outDoc.insert(cleanCopy, at: outDoc.pageCount)
            }
        }

        let ok = outDoc.write(to: outputURL)
        return (ok, burnedPages)
    }

    /// Stamps vector footer page numbers (`第 X / N 页`) across all pages in the document.
    @MainActor
    public static func stampPageNumbers(document: PDFDocument) -> Int {
        let total = document.pageCount
        guard total > 0 else { return 0 }
        for idx in 0..<total {
            guard let page = document.page(at: idx) else { continue }
            let box = page.bounds(for: .cropBox)
            let labelWidth: CGFloat = 120
            let labelHeight: CGFloat = 18
            let rect = CGRect(
                x: box.midX - labelWidth / 2,
                y: max(box.minY + 12, 8),
                width: labelWidth,
                height: labelHeight
            )
            let stamp = PDFAnnotation(bounds: rect, forType: .freeText, withProperties: nil)
            stamp.contents = "第 \(idx + 1) / \(total) 页"
            stamp.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
            stamp.fontColor = NSColor.darkGray
            stamp.alignment = .center
            stamp.color = .clear
            let border = PDFBorder()
            border.lineWidth = 0
            stamp.border = border
            page.addAnnotation(stamp)
        }
        return total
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

    // MARK: - Native Vector Ink Signature Stamping

    @MainActor
    public static func stampInkSignature(
        strokes: [[CGPoint]],
        padSize: CGSize,
        color: NSColor,
        onto page: PDFPage
    ) {
        guard !strokes.isEmpty, padSize.width > 1, padSize.height > 1 else { return }
        let media = page.bounds(for: .mediaBox)
        let targetW = min(media.width * 0.34, 210)
        let targetH = targetW * (padSize.height / padSize.width)
        let bounds = CGRect(
            x: media.maxX - targetW - 44,
            y: media.minY + 44,
            width: targetW,
            height: targetH
        )

        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        annotation.color = color
        let border = PDFBorder()
        border.lineWidth = 2.4
        annotation.border = border

        let sx = targetW / padSize.width
        let sy = targetH / padSize.height

        for pts in strokes where pts.count >= 2 {
            let bezier = NSBezierPath()
            // PDFAnnotation ink paths are relative to the annotation's bounds origin (bottom-left)
            let p0 = NSPoint(x: pts[0].x * sx, y: (padSize.height - pts[0].y) * sy)
            bezier.move(to: p0)
            for pt in pts.dropFirst() {
                bezier.line(to: NSPoint(x: pt.x * sx, y: (padSize.height - pt.y) * sy))
            }
            annotation.add(bezier)
        }
        page.addAnnotation(annotation)
    }

    // MARK: - Searchable Dual-Layer OCR PDF Export

    /// Renders every page into a new PDF with an invisible selectable Vision OCR text layer
    /// so scanned documents become 100% searchable in Preview, Spotlight, and Prism.
    @MainActor
    public static func exportSearchableOCRPDF(
        document: PDFDocument,
        outputURL: URL
    ) async -> Int {
        guard document.pageCount > 0 else { return 0 }
        var firstBox = document.page(at: 0)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: outputURL as CFURL),
              let pdfCtx = CGContext(consumer: consumer, mediaBox: &firstBox, nil) else {
            return 0
        }

        var recognizedLineCount = 0
        for idx in 0..<document.pageCount {
            guard let page = document.page(at: idx) else { continue }
            let box = page.bounds(for: .mediaBox)
            let pageInfo = [kCGPDFContextMediaBox: NSValue(rect: box)] as CFDictionary
            pdfCtx.beginPDFPage(pageInfo)

            // 1. Draw original page artwork
            page.draw(with: .mediaBox, to: pdfCtx)

            // 2. Run local Vision OCR on rasterized page image to embed invisible selectable text
            let thumb = page.thumbnail(of: NSSize(width: box.width * 2, height: box.height * 2), for: .mediaBox)
            if let cg = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let observations = await recognizeLinesWithBoxes(cgImage: cg)
                pdfCtx.saveGState()
                pdfCtx.setTextDrawingMode(.invisible)
                for (text, normBox) in observations {
                    let rect = CGRect(
                        x: normBox.origin.x * box.width,
                        y: normBox.origin.y * box.height,
                        width: max(normBox.width * box.width, 1),
                        height: max(normBox.height * box.height, 8)
                    )
                    let fontSize = max(rect.height * 0.82, 6)
                    let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
                    let attrs: [NSAttributedString.Key: Any] = [
                        NSAttributedString.Key(kCTFontAttributeName as String): font
                    ]
                    let attrStr = NSAttributedString(string: text, attributes: attrs)
                    let line = CTLineCreateWithAttributedString(attrStr)
                    pdfCtx.textPosition = CGPoint(x: rect.minX, y: rect.minY)
                    CTLineDraw(line, pdfCtx)
                    recognizedLineCount += 1
                }
                pdfCtx.restoreGState()
            }

            pdfCtx.endPDFPage()
        }
        pdfCtx.closePDF()
        return recognizedLineCount
    }

    private static func recognizeLinesWithBoxes(cgImage: CGImage) async -> [(String, CGRect)] {
        await Task.detached(priority: .userInitiated) {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.recognitionLanguages = ["zh-Hans", "en-US"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([req])
            } catch {
                return []
            }
            return (req.results ?? []).compactMap { obs in
                guard let str = obs.topCandidates(1).first?.string, !str.isEmpty else { return nil }
                return (str, obs.boundingBox)
            }
        }.value
    }
}
