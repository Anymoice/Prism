import CoreGraphics
import Foundation
import NaturalLanguage
import Vision

#if canImport(FoundationModels) && arch(arm64)
@preconcurrency import FoundationModels
#endif

/// 100% On-Device, Zero-Network, Zero-API-Key Intelligence Engine for macOS 26+:
/// 1. Spatial 2D Vision Table Reconstructor: converts screenshot/PDF table regions into GFM Markdown & CSV.
/// 2. Apple Intelligence `FoundationModels` (`SystemLanguageModel.default`) integration on Apple Silicon
///    for offline document summarization, action-item extraction, and messy clipboard log/text cleanup,
///    with deterministic NaturalLanguage extractive fallback when Apple Intelligence is disabled or on Intel.
public enum PrismOnDeviceAIService {
    public struct TableExtractionResult: Sendable, Equatable {
        public let markdown: String
        public let csv: String
        public let rowCount: Int
        public let columnCount: Int
    }

    public static var isAppleIntelligenceAvailable: Bool {
        #if canImport(FoundationModels) && arch(arm64)
        if case .available = SystemLanguageModel.default.availability {
            return true
        }
        return false
        #else
        return false
        #endif
    }

    // MARK: - 1. Vision 2D Spatial Table -> Markdown / CSV Reconstructor

    public static func extractTable(from cgImage: CGImage) async -> TableExtractionResult {
        let observations: [(String, CGRect)] = await Task.detached(priority: .userInitiated) {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try? handler.perform([req])
            return (req.results ?? []).compactMap { obs in
                guard let text = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty else { return nil }
                let b = obs.boundingBox
                let topLeft = CGRect(x: b.origin.x, y: 1.0 - b.origin.y - b.height, width: b.width, height: b.height)
                return (text, topLeft)
            }
        }.value

        return reconstructTableGrid(cells: observations)
    }

    /// Pure deterministic 2D row/column clustering algorithm (unit-testable).
    public static func reconstructTableGrid(cells: [(String, CGRect)]) -> TableExtractionResult {
        guard !cells.isEmpty else {
            return TableExtractionResult(markdown: "", csv: "", rowCount: 0, columnCount: 0)
        }

        let sortedByY = cells.sorted { $0.1.midY < $1.1.midY }
        var rawRows: [[(String, CGRect)]] = []

        for item in sortedByY {
            if var lastRow = rawRows.last {
                let avgMidY = lastRow.map(\.1.midY).reduce(0, +) / CGFloat(lastRow.count)
                let avgH = max(lastRow.map(\.1.height).reduce(0, +) / CGFloat(lastRow.count), 0.012)
                if abs(item.1.midY - avgMidY) <= max(avgH, item.1.height) * 0.62 {
                    lastRow.append(item)
                    rawRows[rawRows.count - 1] = lastRow
                    continue
                }
            }
            rawRows.append([item])
        }

        // Sort each row left-to-right and build X-column anchors
        for i in rawRows.indices {
            rawRows[i].sort { $0.1.minX < $1.1.minX }
        }

        var colAnchors: [CGFloat] = []
        let anchorRow = rawRows.max(by: { $0.count < $1.count }) ?? []
        for cell in anchorRow {
            colAnchors.append(cell.1.minX)
        }
        for row in rawRows {
            for cell in row {
                if !colAnchors.contains(where: { abs($0 - cell.1.minX) < 0.065 }) {
                    colAnchors.append(cell.1.minX)
                }
            }
        }
        colAnchors.sort()
        let colCount = max(colAnchors.count, 1)

        var grid: [[String]] = []
        for row in rawRows {
            var line = Array(repeating: "", count: colCount)
            for (txt, rect) in row {
                let bestCol = colAnchors.enumerated().min(by: { abs($0.element - rect.minX) < abs($1.element - rect.minX) })?.offset ?? 0
                if line[bestCol].isEmpty {
                    line[bestCol] = txt
                } else {
                    line[bestCol] += " " + txt
                }
            }
            grid.append(line)
        }

        // Format GFM Markdown Table
        var mdLines: [String] = []
        for (rIdx, row) in grid.enumerated() {
            let escaped = row.map { $0.replacingOccurrences(of: "|", with: "\\|") }
            mdLines.append("| " + escaped.joined(separator: " | ") + " |")
            if rIdx == 0 {
                mdLines.append("| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |")
            }
        }

        // Format RFC-4180 CSV
        let csvLines: [String] = grid.map { row in
            row.map { cell in
                if cell.contains(",") || cell.contains("\"") || cell.contains("\n") {
                    return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                return cell
            }.joined(separator: ",")
        }

        return TableExtractionResult(
            markdown: mdLines.joined(separator: "\n"),
            csv: csvLines.joined(separator: "\n"),
            rowCount: grid.count,
            columnCount: colCount
        )
    }

    // MARK: - 2. Offline Document / OCR Smart Summary & Action Items

    public static func summarizeOffline(_ rawText: String, maxSentences: Int = 5) async -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "（无可用文本内容）" }

        #if canImport(FoundationModels) && arch(arm64)
        if case .available = SystemLanguageModel.default.availability {
            let capped = String(trimmed.prefix(6000))
            do {
                let session = LanguageModelSession(
                    instructions: "你是 macOS 原生离线文档助手。请用简洁清晰的中文要点（• 列表）提炼输入内容的核心摘要与待办行动项，不添加无关寒暄。"
                )
                let response = try await session.respond(to: "请总结以下内容并提取关键要点：\n\n\(capped)")
                let out = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !out.isEmpty {
                    return out
                }
            } catch {
                // Fall through to deterministic NaturalLanguage extractive summary
            }
        }
        #endif

        return deterministicExtractiveSummary(trimmed, maxSentences: maxSentences)
    }

    // MARK: - 3. Offline Clipboard Smart Cleanup (Logs / cURL / Messy Paragraphs)

    public static func cleanClipboardTextOffline(_ rawText: String) async -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return rawText }

        #if canImport(FoundationModels) && arch(arm64)
        if case .available = SystemLanguageModel.default.availability {
            let capped = String(trimmed.prefix(4000))
            do {
                let session = LanguageModelSession(
                    instructions: "请将用户剪贴板中的杂乱文本、报错日志或表格整理为清晰易读的规范 Markdown 或结构化文本，只输出整理后的结果。"
                )
                let response = try await session.respond(to: capped)
                let out = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !out.isEmpty {
                    return out
                }
            } catch {
                // Fall through to deterministic cleanup
            }
        }
        #endif

        return deterministicTextCleanup(trimmed)
    }

    public static func deterministicExtractiveSummary(_ text: String, maxSentences: Int = 5) -> String {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let s = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if s.count >= 8 {
                sentences.append(s)
            }
            return true
        }
        if sentences.isEmpty {
            let lines = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return lines.prefix(maxSentences).map { "• \($0)" }.joined(separator: "\n")
        }

        // Score sentences by term frequency of meaningful tokens
        let wordTokenizer = NLTokenizer(unit: .word)
        wordTokenizer.string = text
        var freq: [String: Int] = [:]
        wordTokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let w = text[range].lowercased()
            if w.count >= 2 { freq[w, default: 0] += 1 }
            return true
        }

        let ranked = sentences.enumerated().map { idx, sentence -> (Int, Double, String) in
            var score = idx == 0 ? 3.5 : 0.0
            let wt = NLTokenizer(unit: .word)
            wt.string = sentence
            var count = 0
            wt.enumerateTokens(in: sentence.startIndex..<sentence.endIndex) { r, _ in
                let w = sentence[r].lowercased()
                score += Double(freq[w] ?? 0)
                count += 1
                return true
            }
            let norm = score / Double(max(count, 4))
            return (idx, norm, sentence)
        }
        .sorted { $0.1 > $1.1 }
        .prefix(maxSentences)
        .sorted { $0.0 < $1.0 }

        return ranked.map { "• \($0.2)" }.joined(separator: "\n")
    }

    public static func deterministicTextCleanup(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        var cleaned: [String] = []
        var blankRun = 0
        for raw in lines {
            let s = raw.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            if s.trimmingCharacters(in: .whitespaces).isEmpty {
                blankRun += 1
                if blankRun <= 1 { cleaned.append("") }
            } else {
                blankRun = 0
                cleaned.append(s)
            }
        }
        return cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
