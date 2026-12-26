import AppKit
import CoreGraphics
import Foundation
import NaturalLanguage
import SwiftUI
import Vision

/// 1Capture v1.13.0-Parity Screenshot Translation Engine:
/// - Runs on-device Vision OCR with exact line bounding boxes.
/// - Auto-detects source language via `NaturalLanguage` (`NLLanguageRecognizer`).
/// - Translates to the user's target language (zh-CN / en / ja / ko).
/// - Presents a clean floating result window supporting BOTH **Text Mode** (side-by-side original & translated)
///   and **Image Mode** (translated text composited directly over the original text boxes on the screenshot!).
@MainActor
public final class ScreenshotTranslationCoordinator {
    public static let shared = ScreenshotTranslationCoordinator()

    private var openWindows: [NSWindow] = []

    private init() {}

    public func translateAndPresent(cgImage: CGImage, scale: CGFloat = 2.0) {
        let view = ScreenshotTranslationView(cgImage: cgImage, scale: scale)
        let vc = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: vc)
        win.title = "Prism 截图翻译（文本模式 / 图片覆盖模式）"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        win.setContentSize(NSSize(width: 820, height: 540))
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

    /// Translates an array of lines using a single batched HTTPS request (keyless gtx endpoint).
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

    /// Parses Google Translate `client=gtx` JSON payload cleanly (unit-testable).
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
        req.timeoutInterval = 12
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let parsed = parseGTXResponse(data) {
                return parsed
            }
        } catch {
            // Fall through to original text on offline network
        }
        return text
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
    @State private var lines: [TranslatedTextLine] = []
    @State private var isLoading: Bool = true
    @State private var statusText: String = "正在运行离线 Vision OCR 与翻译..."

    private var fullOriginal: String { lines.map(\.original).joined(separator: "\n") }
    private var fullTranslated: String { lines.map(\.translated).joined(separator: "\n") }

    var body: some View {
        VStack(spacing: 0) {
            // Top Window Control Bar (Glass effect reserved for window top controls)
            HStack(spacing: 12) {
                Picker("模式", selection: $displayMode) {
                    ForEach(DisplayMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)

                Picker("目标语言", selection: $targetLang) {
                    ForEach(TranslationTargetLanguage.allCases) { lang in
                        Text(lang.label).tag(lang)
                    }
                }
                .frame(width: 145)
                .onChange(of: targetLang) { _, newVal in
                    PrismSettings.shared.translationTargetLanguage = newVal
                    Task { await runTranslation(useSmartAuto: false) }
                }

                Spacer()

                if isLoading {
                    ProgressView().controlSize(.small)
                }

                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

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
                    .background(RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.05)))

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
                    .background(RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.05)))
                }
                .padding(14)
            }
        }
        .task {
            await runTranslation(useSmartAuto: true)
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
                                .fill(Color.black.opacity(0.78))
                        )
                        .position(x: r.midX, y: r.midY)
                }
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func runTranslation(useSmartAuto: Bool) async {
        isLoading = true
        statusText = "正在离线 OCR 识别..."
        let extracted = await ScreenshotTranslationEngine.extractLinesWithBoxes(from: cgImage)
        guard !extracted.isEmpty else {
            isLoading = false
            statusText = "未在截图中检测到文字"
            return
        }
        let chosenTarget: TranslationTargetLanguage
        if useSmartAuto {
            let sample = extracted.map(\.0).joined(separator: " ")
            chosenTarget = ScreenshotTranslationEngine.smartDefaultTarget(for: sample, preferred: targetLang)
            targetLang = chosenTarget
        } else {
            chosenTarget = targetLang
        }
        statusText = "正在翻译 \(extracted.count) 行..."
        let translated = await ScreenshotTranslationEngine.translateLines(extracted, target: chosenTarget)
        lines = translated
        isLoading = false
        statusText = "翻译完成（共 \(translated.count) 行）"
    }

    private func renderOverlayImage() -> NSImage? {
        let ptSize = CGSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        let renderer = ImageRenderer(content: overlayCompositeView.frame(width: ptSize.width, height: ptSize.height))
        renderer.scale = scale
        guard let cg = renderer.cgImage else { return nil }
        return NSImage(cgImage: cg, size: ptSize)
    }
}
