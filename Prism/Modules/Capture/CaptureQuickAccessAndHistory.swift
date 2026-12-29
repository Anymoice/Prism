import AppKit
import CoreGraphics
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 1. Bottom-Left 5s Capture Quick Access Overlay (CleanShot X / 1Capture Style)

@MainActor
public final class CaptureQuickAccessController {
    public static let shared = CaptureQuickAccessController()

    private var panel: LiquidGlassPanel?
    private var autoDismissTask: Task<Void, Never>?
    private var isPointerHovering: Bool = false

    private init() {}

    public func present(cgImage: CGImage, fileURL: URL, scale: CGFloat = 2.0, titleNote: String? = nil) {
        guard PrismSettings.shared.showCaptureQuickAccessOverlay else { return }
        autoDismissTask?.cancel()
        panel?.close()

        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cardSize = NSSize(width: 316, height: 172)
        let rect = NSRect(x: visible.minX + 20, y: visible.minY + 20, width: cardSize.width, height: cardSize.height)

        let p = LiquidGlassPanel(
            contentRect: rect,
            cornerRadius: 18,
            glassStyle: .regular,
            activatesApp: false,
            level: .floating
        ) {
            QuickAccessCardView(
                cgImage: cgImage,
                fileURL: fileURL,
                scale: scale,
                titleNote: titleNote,
                onHoverChanged: { [weak self] hovering in
                    self?.isPointerHovering = hovering
                    if !hovering {
                        self?.scheduleAutoDismiss(seconds: 3.5)
                    } else {
                        self?.autoDismissTask?.cancel()
                    }
                },
                onDismiss: { [weak self] in
                    self?.dismiss()
                }
            )
        }
        panel = p
        p.orderFrontRegardless()
        scheduleAutoDismiss(seconds: 5.5)
    }

    public func dismiss() {
        autoDismissTask?.cancel()
        panel?.close()
        panel = nil
    }

    private func scheduleAutoDismiss(seconds: Double) {
        autoDismissTask?.cancel()
        autoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
            guard let self, !Task.isCancelled, !self.isPointerHovering else { return }
            self.dismiss()
        }
    }
}

private struct QuickAccessCardView: View {
    let cgImage: CGImage
    let fileURL: URL
    let scale: CGFloat
    let titleNote: String?
    let onHoverChanged: (Bool) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(decorative: cgImage, scale: scale)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 88, height: 64)
                    .background(Color.black.opacity(0.22))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(.white.opacity(0.28), lineWidth: 0.8)
                    )
                    .onDrag {
                        NSItemProvider(object: fileURL as NSURL)
                    }
                    .help("按住缩略图可直接拖拽到微信、飞书、邮件或浏览器上传")

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(titleNote ?? "截图已就绪")
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                        Spacer()
                        Button(action: onDismiss) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Text("\(cgImage.width) × \(cgImage.height) px · 按住左图可直接拖出")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Button("画廊") {
                            onDismiss()
                            CaptureHistoryManager.shared.openGalleryWindow()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)

                        ShareLink(item: fileURL) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                    }
                }
            }

            HStack(spacing: 6) {
                quickButton("贴图", icon: "pin.fill") {
                    let ns = NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
                    )
                    PinnedImageManager.shared.pin(image: ns)
                    onDismiss()
                }
                quickButton("标注", icon: "pencil.tip.crop.circle") {
                    AnnotationEditorCoordinator.shared.openEditor(for: cgImage)
                    onDismiss()
                }
                quickButton("表格MD", icon: "tablecells") {
                    CaptureTableExtractorCoordinator.shared.extractAndPresent(cgImage: cgImage, scale: scale)
                    onDismiss()
                }
                quickButton("翻译", icon: "character.bubble") {
                    ScreenshotTranslationCoordinator.shared.translateAndPresent(cgImage: cgImage, scale: scale)
                    onDismiss()
                }
            }
        }
        .padding(12)
        .onHover { hovering in
            onHoverChanged(hovering)
        }
    }

    private func quickButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                Text(title)
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.small)
    }
}

// MARK: - 2. Capture History Auto-Staged Gallery (Up to 50 Recent Captures / 7 Days)

@MainActor
@Observable
public final class CaptureHistoryManager {
    public static let shared = CaptureHistoryManager()

    public struct HistoryRecord: Identifiable, Codable, Sendable {
        public let id: String
        public let fileName: String
        public let pixelWidth: Int
        public let pixelHeight: Int
        public let createdAt: Date
    }

    public private(set) var records: [HistoryRecord] = []
    private let historyDir: URL
    private let manifestURL: URL
    private var galleryWindow: NSWindow?

    private init() {
        let dir = PrismDatabase.shared.appSupportDirectory.appendingPathComponent("CaptureHistory", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.historyDir = dir
        self.manifestURL = dir.appendingPathComponent("manifest.json")
        loadAndPrune()
    }

    public func fileURL(for record: HistoryRecord) -> URL {
        historyDir.appendingPathComponent(record.fileName)
    }

    public func recordCapture(cgImage: CGImage) {
        guard PrismSettings.shared.keepCaptureHistoryGallery else { return }
        let id = UUID().uuidString
        let fileName = "cap-\(id).png"
        let outURL = historyDir.appendingPathComponent(fileName)

        guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            return
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return }

        let rec = HistoryRecord(
            id: id,
            fileName: fileName,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            createdAt: Date()
        )
        records.insert(rec, at: 0)
        pruneIfNeeded()
        saveManifest()
    }

    public func deleteRecord(_ record: HistoryRecord) {
        try? FileManager.default.removeItem(at: fileURL(for: record))
        records.removeAll { $0.id == record.id }
        saveManifest()
    }

    public func clearAll() {
        for rec in records {
            try? FileManager.default.removeItem(at: fileURL(for: rec))
        }
        records.removeAll()
        saveManifest()
    }

    public func openGalleryWindow() {
        if let existing = galleryWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let vc = NSHostingController(rootView: CaptureHistoryGalleryView())
        let win = NSWindow(contentViewController: vc)
        win.title = "Prism 最近截图暂存画廊（本地 7 天防误丢）"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.setContentSize(NSSize(width: 820, height: 540))
        win.center()
        win.setFrameAutosaveName("PrismCaptureHistoryWindow")
        galleryWindow = win
        DockPolicyCoordinator.shared.registerRegularWindow(win)
    }

    private func loadAndPrune() {
        if let data = try? Data(contentsOf: manifestURL),
           let decoded = try? JSONDecoder().decode([HistoryRecord].self, from: data) {
            records = decoded.filter { FileManager.default.fileExists(atPath: historyDir.appendingPathComponent($0.fileName).path) }
        }
        pruneIfNeeded()
        saveManifest()
    }

    private func pruneIfNeeded() {
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        var kept: [HistoryRecord] = []
        for (idx, rec) in records.enumerated() {
            if idx < 50 && rec.createdAt >= cutoff {
                kept.append(rec)
            } else {
                try? FileManager.default.removeItem(at: fileURL(for: rec))
            }
        }
        records = kept
    }

    private func saveManifest() {
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }
}

private struct CaptureHistoryGalleryView: View {
    private let manager = CaptureHistoryManager.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("最近截图暂存库 (\(manager.records.count) / 50)", systemImage: "photo.stack.fill")
                    .font(.headline)
                Spacer()
                Button("立即新截图") {
                    ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)

                Button("清空全部暂存", role: .destructive) {
                    manager.clearAll()
                }
                .controlSize(.small)
                .disabled(manager.records.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)

            Divider()

            if manager.records.isEmpty {
                ContentUnavailableView(
                    "暂无最近截图记录",
                    systemImage: "camera.viewfinder",
                    description: Text("截图后将自动在本地保留最近 50 张，防止剪贴板被覆盖丢失。")
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], spacing: 14) {
                        ForEach(manager.records) { rec in
                            historyCard(rec)
                        }
                    }
                    .padding(16)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
            }
        }
    }

    private func historyCard(_ rec: CaptureHistoryManager.HistoryRecord) -> some View {
        let url = manager.fileURL(for: rec)
        let nsImage = NSImage(contentsOf: url)
        return VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Color.black.opacity(0.18)
                if let nsImage {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(height: 130)
                        .onDrag { NSItemProvider(object: url as NSURL) }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 136)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack {
                Text("\(rec.pixelWidth)×\(rec.pixelHeight)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(rec.createdAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Button("复制") {
                    if let nsImage {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([nsImage])
                    }
                }
                Button("贴图") {
                    if let nsImage { PinnedImageManager.shared.pin(image: nsImage) }
                }
                Button("标注") {
                    if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                       let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                        AnnotationEditorCoordinator.shared.openEditor(for: cg)
                    }
                }
                Button("表格") {
                    if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                       let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                        CaptureTableExtractorCoordinator.shared.extractAndPresent(cgImage: cg)
                    }
                }
                Spacer()
                Button(role: .destructive) {
                    manager.deleteRecord(rec)
                } label: {
                    Image(systemName: "trash")
                }
            }
            .controlSize(.mini)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

// MARK: - 3. On-Device Table-to-Markdown/CSV & AI Summary Studio

@MainActor
public final class CaptureTableExtractorCoordinator {
    public static let shared = CaptureTableExtractorCoordinator()
    private var openWindows: [NSWindow] = []

    private init() {}

    public func extractAndPresent(cgImage: CGImage, scale: CGFloat = 2.0) {
        let vc = NSHostingController(rootView: CaptureTableExtractorView(cgImage: cgImage, scale: scale))
        let win = NSWindow(contentViewController: vc)
        win.title = "Prism 离线表格识别与端侧 AI 摘要（Markdown / CSV / Excel）"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.setContentSize(NSSize(width: 780, height: 520))
        win.center()
        openWindows.append(win)
        DockPolicyCoordinator.shared.registerRegularWindow(win)
    }
}

private struct CaptureTableExtractorView: View {
    let cgImage: CGImage
    let scale: CGFloat

    enum OutputTab: String, CaseIterable, Identifiable {
        case markdown = "Markdown 表格"
        case csv = "CSV (Excel / Numbers)"
        case summary = "端侧 AI 要点摘要"
        var id: String { rawValue }
    }

    @State private var selectedTab: OutputTab = .markdown
    @State private var markdownText: String = ""
    @State private var csvText: String = ""
    @State private var summaryText: String = ""
    @State private var dimensionsBadge: String = "正在离线分析..."
    @State private var isWorking: Bool = true

    private var activeOutput: String {
        switch selectedTab {
        case .markdown: return markdownText
        case .csv: return csvText
        case .summary: return summaryText
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("格式", selection: $selectedTab) {
                    ForEach(OutputTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 360)

                Text(dimensionsBadge)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .prismClearGlassCapsule(tint: .cyan)

                Spacer()

                if isWorking {
                    ProgressView().controlSize(.small)
                }

                Button("复制当前结果") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(activeOutput, forType: .string)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .disabled(activeOutput.isEmpty)

                if selectedTab == .csv {
                    Button("导出 .csv") {
                        exportCSVFile()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(csvText.isEmpty)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)

            Divider()

            HSplitView {
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)
                    Image(decorative: cgImage, scale: scale)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(12)
                }
                .frame(minWidth: 240)

                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: Binding(
                        get: { activeOutput },
                        set: { edited in
                            switch selectedTab {
                            case .markdown: markdownText = edited
                            case .csv: csvText = edited
                            case .summary: summaryText = edited
                            }
                        }
                    ))
                    .font(.system(size: 12.5, design: .monospaced))
                    .padding(8)
                }
                .frame(minWidth: 340)
            }
        }
        .task {
            isWorking = true
            let table = await PrismOnDeviceAIService.extractTable(from: cgImage)
            markdownText = table.markdown
            csvText = table.csv
            let aiTag = PrismOnDeviceAIService.isAppleIntelligenceAvailable ? "Apple Intelligence 端侧模型" : "离线 NLP 引擎"
            dimensionsBadge = "\(table.rowCount) 行 × \(table.columnCount) 列 · \(aiTag)"
            let ocrPlain = (try? await VisionOCRService.recognizeTextAndCodes(from: cgImage).fullText) ?? table.csv
            summaryText = await PrismOnDeviceAIService.summarizeOffline(ocrPlain)
            isWorking = false
        }
    }

    private func exportCSVFile() {
        let save = NSSavePanel()
        save.nameFieldStringValue = "Prism-Table-\(Int(Date().timeIntervalSince1970)).csv"
        guard save.runModal() == .OK, let outURL = save.url else { return }
        // Prepend UTF-8 BOM so Excel on macOS/Windows opens Chinese columns without mojibake
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(csvText.utf8))
        try? data.write(to: outURL, options: .atomic)
        NSWorkspace.shared.activateFileViewerSelecting([outURL])
    }
}
