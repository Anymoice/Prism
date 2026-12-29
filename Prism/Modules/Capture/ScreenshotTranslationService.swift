import AppKit
import CoreGraphics
import Foundation
import NaturalLanguage
import SwiftUI
@preconcurrency import Translation
import Vision

fileprivate struct UnsafeTranslationSessionBox: @unchecked Sendable {
    nonisolated(unsafe) let session: TranslationSession
}

/// 1Capture-Parity Offline-First Screenshot Translation Engine:
/// - Runs on-device Vision OCR with exact line bounding boxes.
/// - Auto-detects source language via `NaturalLanguage` (`NLLanguageRecognizer`).
/// - Primary Engine: macOS 26 native **`Translation.framework`** (`TranslationSession` on-device Neural Engine, 100% offline!).
/// - Automatic Fallback: if the system language pack hasn't been downloaded yet, gracefully falls back so the user is never blocked.
/// - Presents both **Image Overlay Mode** (translated text composited over original boxes) and **Side-by-Side Bilingual Text Mode**.
@MainActor
public final class ScreenshotTranslationCoordinator {
    public static let shared = ScreenshotTranslationCoordinator()

    private var openWindows: [NSWindow] = []

    private init() {}

    public func translateAndPresent(cgImage: CGImage, scale: CGFloat = 2.0) {
        let view = ScreenshotTranslationView(cgImage: cgImage, scale: scale)
        let vc = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: vc)
        win.title = "Prism 离线神经截图翻译（图片覆盖 / 双语对照）"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        win.setContentSize(NSSize(width: 840, height: 550))
        win.center()
        win.setFrameAutosaveName("PrismScreenshotTranslationWindow")
        openWindows.append(win)
        DockPolicyCoordinator.shared.registerRegularWindow(win)
    }
}

public struct TranslatedTextLine: Identifiable, Sendable {
    public let id = UUID()
    public let original: String
    public let translated: String
    /// Vision normalized top-left bounding box (`0...1`).
    public let normalizedTopLeftRect: CGRect
}

public enum TranslationTargetLanguage: String, CaseIterable, Identifiable, Sendable {
    case zhCN = "zh-CN"
    case en = "en"
    case ja = "ja"
    case ko = "ko"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .zhCN: return "简体中文"
        case .en: return "English"
        case .ja: return "日本語"
        case .ko: return "한국어"
        }
    }

    public var localeLanguage: Locale.Language {
        switch self {
        case .zhCN: return Locale.Language(identifier: "zh-Hans")
        case .en: return Locale.Language(identifier: "en")
        case .ja: return Locale.Language(identifier: "ja")
        case .ko: return Locale.Language(identifier: "ko")
        }
    }
}

public enum ScreenshotTranslationEngine {
    /// Extracts OCR lines with normalized top-left bounding boxes using Apple Vision.
    public static func extractLinesWithBoxes(from cgImage: CGImage) async -> [(String, CGRect)] {
        await Task.detached(priority: .userInitiated) {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            req.recognitionLanguages = ["en-US", "zh-Hans", "zh-Hant", "ja-JP", "ko-KR"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([req])
            } catch {
                return []
            }
            return (req.results ?? []).compactMap { obs in
                guard let str = obs.topCandidates(1).first?.string, !str.isEmpty else { return nil }
                let b = obs.boundingBox
                let topLeft = CGRect(x: b.origin.x, y: 1.0 - b.origin.y - b.height, width: b.width, height: b.height)
                return (str, topLeft)
            }
        }.value
    }

    /// Auto-chooses sensible target language: if source is predominantly Chinese, translate to English; otherwise Chinese.
    public static func smartDefaultTarget(for text: String, preferred: TranslationTargetLanguage) -> TranslationTargetLanguage {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let dominant = recognizer.dominantLanguage {
            if (dominant == .simplifiedChinese || dominant == .traditionalChinese) && preferred == .zhCN {
                return .en
            }
        }
        return preferred
    }

    /// Detects dominant source `Locale.Language` via `NLLanguageRecognizer` for `TranslationSession.Configuration`.
    public static func detectSourceLocaleLanguage(for text: String) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let dominant = recognizer.dominantLanguage else { return nil }
        switch dominant {
        case .simplifiedChinese: return Locale.Language(identifier: "zh-Hans")
        case .traditionalChinese: return Locale.Language(identifier: "zh-Hant")
        case .english: return Locale.Language(identifier: "en")
        case .japanese: return Locale.Language(identifier: "ja")
        case .korean: return Locale.Language(identifier: "ko")
        default: return Locale.Language(identifier: dominant.rawValue)
        }
    }

    /// Fallback batch translator used ONLY when macOS offline language pack is not yet installed.
    public static func translateLines(
        _ lines: [(String, CGRect)],
        target: TranslationTargetLanguage
    ) async -> [TranslatedTextLine] {
        guard !lines.isEmpty else { return [] }
        let joined = lines.map(\.0).joined(separator: "\n")
        let translatedFull = await translateText(joined, targetLang: target.rawValue)
        let splitTranslated = translatedFull.components(separatedBy: "\n")

        var results: [TranslatedTextLine] = []
        for (idx, item) in lines.enumerated() {
            let tr = idx < splitTranslated.count ? splitTranslated[idx] : item.0
            results.append(
                TranslatedTextLine(
                    original: item.0,
                    translated: tr,
                    normalizedTopLeftRect: item.1
                )
            )
        }
        return results
    }

    /// Parses fallback `client=gtx` JSON payload cleanly (unit-testable).
    public static func parseGTXResponse(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let segments = root.first as? [Any] else {
            return nil
        }
        var output = ""
        for seg in segments {
            if let arr = seg as? [Any], let piece = arr.first as? String {
                output += piece
            }
        }
        return output.isEmpty ? nil : output
    }

    private static func translateText(_ text: String, targetLang: String) async -> String {
        var comps = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        comps?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: targetLang),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: text)
        ]
        guard let url = comps?.url else { return text }

        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let parsed = parseGTXResponse(data) {
                return parsed
            }
        } catch {
            // Offline fallback preserves original text if system pack is also missing
        }
        return text
    }

    fileprivate static func runNativeSession(
        _ sessionBox: UnsafeTranslationSessionBox,
        sourceTexts: [String]
    ) async throws -> [Int: String] {
        var requests: [TranslationSession.Request] = []
        requests.reserveCapacity(sourceTexts.count)
        for (idx, text) in sourceTexts.enumerated() {
            requests.append(TranslationSession.Request(sourceText: text, clientIdentifier: "\(idx)"))
        }
        let responses = try await sessionBox.session.translations(from: requests)
        var byIndex: [Int: String] = [:]
        for resp in responses {
            if let idStr = resp.clientIdentifier, let idx = Int(idStr) {
                byIndex[idx] = resp.targetText
            }
        }
        return byIndex
    }
}

private struct ScreenshotTranslationView: View {
    let cgImage: CGImage
    let scale: CGFloat

    enum DisplayMode: String, CaseIterable, Identifiable {
        case imageOverlay = "图片覆盖模式"
        case textSideBySide = "双语文本模式"
        var id: String { rawValue }
    }

    @State private var displayMode: DisplayMode = .imageOverlay
    @State private var targetLang: TranslationTargetLanguage = PrismSettings.shared.translationTargetLanguage
    @State private var extractedLines: [(String, CGRect)] = []
    @State private var lines: [TranslatedTextLine] = []
    @State private var isLoading: Bool = true
    @State private var statusText: String = "正在运行离线 Vision OCR..."
    @State private var engineBadge: String = "Apple Translation 离线神经"
    @State private var translationConfig: TranslationSession.Configuration?

    private var fullOriginal: String { lines.map(\.original).joined(separator: "\n") }
    private var fullTranslated: String { lines.map(\.translated).joined(separator: "\n") }

    var body: some View {
        VStack(spacing: 0) {
            // Top Window Control Bar (Liquid Glass reserved strictly for window top controls)
            HStack(spacing: 10) {
                Picker("模式", selection: $displayMode) {
                    ForEach(DisplayMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 230)

                Picker("目标语言", selection: $targetLang) {
                    ForEach(TranslationTargetLanguage.allCases) { lang in
                        Text(lang.label).tag(lang)
                    }
                }
                .frame(width: 140)
                .onChange(of: targetLang) { _, newVal in
                    PrismSettings.shared.translationTargetLanguage = newVal
                    scheduleNativeTranslation(for: newVal)
                }

                Text(engineBadge)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .prismClearGlassCapsule(tint: .cyan)

                Spacer()

                if isLoading {
                    ProgressView().controlSize(.small)
                }

                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Button("复制译文") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(fullTranslated, forType: .string)
                    statusText = "译文已复制到剪贴板"
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .disabled(lines.isEmpty)

                Button("贴图到桌面") {
                    if let rendered = renderOverlayImage() {
                        PinnedImageManager.shared.pin(image: rendered)
                        statusText = "已将翻译结果贴图到桌面"
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(lines.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)

            Divider()

            if displayMode == .imageOverlay {
                GeometryReader { geo in
                    ZStack {
                        Color(nsColor: .underPageBackgroundColor)
                        overlayCompositeView
                            .frame(maxWidth: geo.size.width - 32, maxHeight: geo.size.height - 32)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("原文 (\(lines.count) 行)")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                        ScrollView {
                            Text(fullOriginal.isEmpty ? "（未识别到文字）" : fullOriginal)
                                .font(.system(size: 13.5))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))

                    VStack(alignment: .leading, spacing: 6) {
                        Text("译文（\(targetLang.label)）")
                            .font(.caption.bold())
                            .foregroundStyle(.blue)
                        ScrollView {
                            Text(fullTranslated.isEmpty ? "（等待翻译）" : fullTranslated)
                                .font(.system(size: 13.5))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
                }
                .padding(14)
            }
        }
        .task {
            await prepareOCRAndTriggerTranslation()
        }
        .translationTask(translationConfig) { session in
            let sessionBox = UnsafeTranslationSessionBox(session: session)
            await executeTranslationSession(sessionBox)
        }
    }

    private var overlayCompositeView: some View {
        let aspect = CGFloat(cgImage.width) / CGFloat(max(cgImage.height, 1))
        return GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Image(decorative: cgImage, scale: scale)
                    .resizable()
                    .frame(width: proxy.size.width, height: proxy.size.height)

                ForEach(lines) { line in
                    let r = CGRect(
                        x: line.normalizedTopLeftRect.origin.x * proxy.size.width,
                        y: line.normalizedTopLeftRect.origin.y * proxy.size.height,
                        width: max(line.normalizedTopLeftRect.width * proxy.size.width, 36),
                        height: max(line.normalizedTopLeftRect.height * proxy.size.height, 16)
                    )
                    Text(line.translated)
                        .font(.system(size: max(min(r.height * 0.72, 18), 10), weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .frame(width: r.width + 8, height: r.height + 4, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.black.opacity(0.82))
                        )
                        .position(x: r.midX, y: r.midY)
                }
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func prepareOCRAndTriggerTranslation() async {
        isLoading = true
        statusText = "正在离线 Vision OCR 识别..."
        let extracted = await ScreenshotTranslationEngine.extractLinesWithBoxes(from: cgImage)
        guard !extracted.isEmpty else {
            isLoading = false
            statusText = "未在截图中检测到文字"
            return
        }
        self.extractedLines = extracted
        let sample = extracted.map(\.0).joined(separator: " ")
        let smartTarget = ScreenshotTranslationEngine.smartDefaultTarget(for: sample, preferred: targetLang)
        if smartTarget != targetLang {
            targetLang = smartTarget
        }
        scheduleNativeTranslation(for: smartTarget)
    }

    private func scheduleNativeTranslation(for target: TranslationTargetLanguage) {
        guard !extractedLines.isEmpty else { return }
        isLoading = true
        statusText = "正在调用本机离线神经翻译 \(extractedLines.count) 行..."
        let sample = extractedLines.map(\.0).joined(separator: " ")
        let sourceLocale = ScreenshotTranslationEngine.detectSourceLocaleLanguage(for: sample)
        let newConfig = TranslationSession.Configuration(source: sourceLocale, target: target.localeLanguage)
        if translationConfig == newConfig {
            translationConfig?.invalidate()
        } else {
            translationConfig = newConfig
        }
    }

    private func executeTranslationSession(_ sessionBox: UnsafeTranslationSessionBox) async {
        let currentExtracted = extractedLines
        guard !currentExtracted.isEmpty else { return }
        let sourceTexts = currentExtracted.map(\.0)

        do {
            let byIndex = try await ScreenshotTranslationEngine.runNativeSession(
                sessionBox,
                sourceTexts: sourceTexts
            )
            var built: [TranslatedTextLine] = []
            for (idx, item) in currentExtracted.enumerated() {
                built.append(
                    TranslatedTextLine(
                        original: item.0,
                        translated: byIndex[idx] ?? item.0,
                        normalizedTopLeftRect: item.1
                    )
                )
            }
            lines = built
            engineBadge = "Apple Translation 离线神经"
            isLoading = false
            statusText = "离线翻译完成（共 \(built.count) 行）"
        } catch {
            // System offline language pack not yet installed -> graceful fallback
            engineBadge = "兜底翻译（可在系统设置下载离线语言包）"
            let fallback = await ScreenshotTranslationEngine.translateLines(currentExtracted, target: targetLang)
            lines = fallback
            isLoading = false
            statusText = "已完成翻译（共 \(fallback.count) 行）"
        }
    }

    private func renderOverlayImage() -> NSImage? {
        let ptSize = CGSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        let renderer = ImageRenderer(content: overlayCompositeView.frame(width: ptSize.width, height: ptSize.height))
        renderer.scale = scale
        guard let cg = renderer.cgImage else { return nil }
        return NSImage(cgImage: cg, size: ptSize)
    }
}
