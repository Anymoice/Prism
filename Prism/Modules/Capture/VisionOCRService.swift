import AppKit
import Vision

/// Offline multi-language OCR & QR/Barcode extraction powered by Apple Vision framework.
public enum VisionOCRService {
    public struct Result: Sendable {
        public let fullText: String
        public let lineCount: Int
        public let payloads: [String]
    }

    public static func recognizeTextAndCodes(from cgImage: CGImage) async throws -> Result {
        try await Task.detached(priority: .userInitiated) {
            let textRequest = VNRecognizeTextRequest()
            textRequest.recognitionLevel = .accurate
            textRequest.usesLanguageCorrection = true
            textRequest.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP"]

            let barcodeRequest = VNDetectBarcodesRequest()

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([textRequest, barcodeRequest])

            let lines: [String] = (textRequest.results ?? []).compactMap { observation in
                observation.topCandidates(1).first?.string
            }
            let barcodes: [String] = (barcodeRequest.results ?? []).compactMap {
                $0.payloadStringValue
            }

            var combined = lines
            for code in barcodes where !combined.contains(code) {
                combined.append("[QR/Barcode] \(code)")
            }

            return Result(
                fullText: combined.joined(separator: "\n"),
                lineCount: lines.count,
                payloads: barcodes
            )
        }.value
    }
}
