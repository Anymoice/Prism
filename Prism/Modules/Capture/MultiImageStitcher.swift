import AppKit
import CoreGraphics
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Pure CoreGraphics Multi-Image Horizontal & Vertical Stitcher + PDF Exporter + Drag & Drop Capture Shelf.
public enum MultiImageStitcher {
    public enum StitchDirection: String, CaseIterable, Identifiable, Sendable {
        case vertical = "纵向长图拼接"
        case horizontal = "横向并排对比"

        public var id: String { rawValue }
    }

    public enum CanvasBackground: String, CaseIterable, Identifiable, Sendable {
        case dark = "深灰底"
        case white = "纯白底"
        case transparent = "透明底"

        public var id: String { rawValue }

        public var cgColor: CGColor? {
            switch self {
            case .dark: return CGColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1.0)
            case .white: return CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            case .transparent: return nil
            }
        }
    }

    /// Stitches 2 or more `CGImage` items vertically (normalized to max width) or horizontally (normalized to max height).
    public static func stitch(
        images: [CGImage],
        direction: StitchDirection,
        spacing: CGFloat = 12,
        padding: CGFloat = 16,
        background: CanvasBackground = .dark
    ) -> CGImage? {
        guard !images.isEmpty else { return nil }
        if images.count == 1 { return images[0] }

        let safeSpacing = max(spacing, 0)
        let safePadding = max(padding, 0)

        var frames: [CGRect] = []
        let totalWidth: Int
        let totalHeight: Int

        switch direction {
        case .vertical:
            let maxW = CGFloat(images.map(\.width).max() ?? 1)
            var scaledSizes: [CGSize] = []
            for img in images {
                let ratio = maxW / CGFloat(max(img.width, 1))
                scaledSizes.append(CGSize(width: maxW, height: round(CGFloat(img.height) * ratio)))
            }
            let sumH = scaledSizes.reduce(0) { $0 + $1.height } + safeSpacing * CGFloat(images.count - 1)
            totalWidth = max(Int(round(maxW + safePadding * 2)), 1)
            totalHeight = max(Int(round(sumH + safePadding * 2)), 1)

            // CoreGraphics origin is bottom-left; stack first image at top!
            var cursorTop = CGFloat(totalHeight) - safePadding
            for size in scaledSizes {
                cursorTop -= size.height
                frames.append(CGRect(x: safePadding, y: cursorTop, width: size.width, height: size.height))
                cursorTop -= safeSpacing
            }

        case .horizontal:
            let maxH = CGFloat(images.map(\.height).max() ?? 1)
            var scaledSizes: [CGSize] = []
            for img in images {
                let ratio = maxH / CGFloat(max(img.height, 1))
                scaledSizes.append(CGSize(width: round(CGFloat(img.width) * ratio), height: maxH))
            }
            let sumW = scaledSizes.reduce(0) { $0 + $1.width } + safeSpacing * CGFloat(images.count - 1)
            totalWidth = max(Int(round(sumW + safePadding * 2)), 1)
            totalHeight = max(Int(round(maxH + safePadding * 2)), 1)

            var cursorX = safePadding
            for size in scaledSizes {
                frames.append(CGRect(x: cursorX, y: safePadding, width: size.width, height: size.height))
                cursorX += size.width + safeSpacing
            }
        }

        guard let ctx = CGContext(
            data: nil,
            width: totalWidth,
            height: totalHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        if let bg = background.cgColor {
            ctx.setFillColor(bg)
            ctx.fill(CGRect(x: 0, y: 0, width: totalWidth, height: totalHeight))
        }

        for (idx, img) in images.enumerated() where idx < frames.count {
            ctx.draw(img, in: frames[idx])
        }
        return ctx.makeImage()
    }

    /// Exports an array of `CGImage` items into a multi-page PDF document.
    public static func exportImagesToPDF(images: [CGImage], outputURL: URL) -> Bool {
        guard !images.isEmpty else { return false }
        let doc = PDFDocument()
        for cg in images {
            let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
            if let page = PDFPage(image: ns) {
                doc.insert(page, at: doc.pageCount)
            }
        }
        return doc.write(to: outputURL)
    }
}

/// Interactive Multi-Image Stitch Studio Window Coordinator.
@MainActor
public final class MultiImageStitchCoordinator {
    public static let shared = MultiImageStitchCoordinator()
    private var openWindows: [NSWindow] = []

    private init() {}

    public func presentStudio(images: [CGImage]) {
        guard !images.isEmpty else { return }
        let view = MultiImageStitchStudioView(initialImages: images)
        let vc = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: vc)
        win.title = "Prism 多图拼接与 PDF 合成工作台"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        win.setContentSize(NSSize(width: 900, height: 620))
        win.center()
        openWindows.append(win)
        DockPolicyCoordinator.shared.registerRegularWindow(win)
    }

    public func presentFromFilePicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.prompt = "载入拼接工作台"
        if panel.runModal() == .OK {
            let cgs: [CGImage] = panel.urls.compactMap { url in
                guard let ns = NSImage(contentsOf: url) else { return nil }
                return ns.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            if !cgs.isEmpty {
                presentStudio(images: cgs)
            }
        }
    }
}

private struct StitchInputCard: Identifiable {
    let id = UUID()
    let cgImage: CGImage
}

private struct MultiImageStitchStudioView: View {
    @State private var cards: [StitchInputCard]
    @State private var direction: MultiImageStitcher.StitchDirection = .vertical
    @State private var background: MultiImageStitcher.CanvasBackground = .dark
    @State private var spacing: Double = 16
    @State private var padding: Double = 24
    @State private var previewImage: CGImage?
    @State private var statusNote: String = ""

    init(initialImages: [CGImage]) {
        _cards = State(initialValue: initialImages.map { StitchInputCard(cgImage: $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Window Control Bar (Liquid Glass reserved strictly for window top controls)
            HStack(spacing: 12) {
                Picker("方向", selection: $direction) {
                    ForEach(MultiImageStitcher.StitchDirection.allCases) { dir in
                        Text(dir.rawValue).tag(dir)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)

                Picker("底色", selection: $background) {
                    ForEach(MultiImageStitcher.CanvasBackground.allCases) { bg in
                        Text(bg.rawValue).tag(bg)
                    }
                }
                .frame(width: 125)

                HStack(spacing: 4) {
                    Text("间距 \(Int(spacing))")
                        .font(.caption.monospacedDigit())
                    Slider(value: $spacing, in: 0...48, step: 2)
                        .frame(width: 75)
                }

                HStack(spacing: 4) {
                    Text("边距 \(Int(padding))")
                        .font(.caption.monospacedDigit())
                    Slider(value: $padding, in: 0...64, step: 4)
                        .frame(width: 75)
                }

                Spacer()

                Button("添加图片") {
                    appendMoreImages()
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Button("复制拼接图") {
                    guard let cg = previewImage else { return }
                    let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([ns])
                    statusNote = "已复制到剪贴板"
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)

                Button("贴图") {
                    guard let cg = previewImage else { return }
                    let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width / 2, height: cg.height / 2))
                    PinnedImageManager.shared.pin(image: ns)
                    statusNote = "已贴图到桌面"
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Menu("导出...") {
                    ForEach(CaptureExportFormat.allCases) { fmt in
                        Button("保存为 \(fmt.rawValue)") {
                            if let cg = previewImage {
                                ScreenshotCoordinator.shared.saveToConfiguredDirectory(cgImage: cg, format: fmt)
                                statusNote = "已导出 \(fmt.rawValue)"
                            }
                        }
                    }
                    Divider()
                    Button("导出为多页 PDF...") {
                        exportMultiPagePDF()
                    }
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial)

            Divider()

            HSplitView {
                // Left order list
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("顺序调整 (\(cards.count) 张)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !statusNote.isEmpty {
                            Text(statusNote)
                                .font(.caption2)
                                .foregroundStyle(.cyan)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)

                    List {
                        ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                            HStack(spacing: 8) {
                                Text("#\(index + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Image(decorative: card.cgImage, scale: 2.0)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 52, height: 38)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                Text("\(card.cgImage.width)×\(card.cgImage.height)")
                                    .font(.caption2.monospacedDigit())
                                Spacer()
                                Button {
                                    guard index > 0 else { return }
                                    cards.swapAt(index, index - 1)
                                } label: {
                                    Image(systemName: "arrow.up")
                                }
                                .buttonStyle(.plain)
                                .disabled(index == 0)

                                Button {
                                    guard index < cards.count - 1 else { return }
                                    cards.swapAt(index, index + 1)
                                } label: {
                                    Image(systemName: "arrow.down")
                                }
                                .buttonStyle(.plain)
                                .disabled(index == cards.count - 1)

                                Button {
                                    cards.remove(at: index)
                                } label: {
                                    Image(systemName: "xmark")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .disabled(cards.count <= 1)
                            }
                        }
                    }
                }
                .frame(minWidth: 220, idealWidth: 245, maxWidth: 290)

                // Right clean non-translucent preview canvas (Zero-Bleed rule)
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)
                    if let cg = previewImage {
                        ScrollView([.horizontal, .vertical]) {
                            Image(decorative: cg, scale: 2.0)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: 960, maxHeight: 1600)
                                .padding(20)
                        }
                    } else {
                        Text("请至少添加 1 张图片")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear { rebuildStitch() }
        .onChange(of: cards.map(\.id)) { _, _ in rebuildStitch() }
        .onChange(of: direction) { _, _ in rebuildStitch() }
        .onChange(of: background) { _, _ in rebuildStitch() }
        .onChange(of: spacing) { _, _ in rebuildStitch() }
        .onChange(of: padding) { _, _ in rebuildStitch() }
    }

    private func rebuildStitch() {
        previewImage = MultiImageStitcher.stitch(
            images: cards.map(\.cgImage),
            direction: direction,
            spacing: CGFloat(spacing),
            padding: CGFloat(padding),
            background: background
        )
    }

    private func appendMoreImages() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK {
            for url in panel.urls {
                if let ns = NSImage(contentsOf: url),
                   let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    cards.append(StitchInputCard(cgImage: cg))
                }
            }
        }
    }

    private func exportMultiPagePDF() {
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        save.nameFieldStringValue = "Prism-Stitched.pdf"
        if save.runModal() == .OK, let url = save.url {
            if MultiImageStitcher.exportImagesToPDF(images: cards.map(\.cgImage), outputURL: url) {
                PDFToolkitCoordinator.shared.openDocument(at: url)
            }
        }
    }
}

// MARK: - 1Capture-Style Multi-Card Drag & Drop Shelf with Multi-Image Stitch & PDF Export

struct DragDropShelfView: View {
    private let coordinator = ScreenshotCoordinator.shared
    let onSave: (ShelfCaptureItem, CaptureExportFormat) -> Void
    let onDismiss: () -> Void

    @State private var activeIndex: Int = 0

    private var currentItem: ShelfCaptureItem? {
        guard !coordinator.shelfItems.isEmpty else { return nil }
        let clamped = min(max(activeIndex, 0), coordinator.shelfItems.count - 1)
        return coordinator.shelfItems[clamped]
    }

    var body: some View {
        VStack(spacing: 8) {
            if let item = currentItem {
                let nsImage = NSImage(
                    cgImage: item.cgImage,
                    size: NSSize(width: item.cgImage.width, height: item.cgImage.height)
                )

                HStack(spacing: 6) {
                    Label(item.toastNote ?? "拖入聊天/AI · 右键拼接或转 PDF", systemImage: "hand.draw.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.cyan)
                        .lineLimit(1)
                    Spacer()

                    if coordinator.shelfItems.count > 1 {
                        Button {
                            activeIndex = max(activeIndex - 1, 0)
                        } label: {
                            Image(systemName: "chevron.left").font(.caption2)
                        }
                        .buttonStyle(.plain)

                        Text("\(min(activeIndex, coordinator.shelfItems.count - 1) + 1)/\(coordinator.shelfItems.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)

                        Button {
                            activeIndex = min(activeIndex + 1, coordinator.shelfItems.count - 1)
                        } label: {
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        coordinator.removeShelfItem(item.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("删除此张截图")

                    Button(action: onDismiss) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 132)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onTapGesture(count: 2) {
                        AnnotationEditorCoordinator.shared.openEditor(for: item.cgImage)
                    }
                    .draggable(item.tempFileURL)
                    .contextMenu {
                        Button("复制图片") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([nsImage])
                        }
                        Menu("保存图片...") {
                            Button("保存为 PNG") { onSave(item, .png) }
                            Button("保存为 JPEG") { onSave(item, .jpeg) }
                            Button("保存为 HEIC") { onSave(item, .heic) }
                            Button("保存为 WebP") { onSave(item, .webp) }
                        }
                        Button("在访达中显示临时文件") {
                            NSWorkspace.shared.activateFileViewerSelecting([item.tempFileURL])
                        }
                        Divider()
                        if coordinator.shelfItems.count >= 2 {
                            Button("将收纳架 \(coordinator.shelfItems.count) 张截图纵向拼接长图") {
                                quickStitchShelf(direction: .vertical)
                            }
                            Button("将收纳架 \(coordinator.shelfItems.count) 张截图横向并排拼接") {
                                quickStitchShelf(direction: .horizontal)
                            }
                            Button("打开多图拼接调整工作台...") {
                                MultiImageStitchCoordinator.shared.presentStudio(images: coordinator.shelfItems.map(\.cgImage))
                            }
                            Button("将收纳架全部截图合成多页 PDF") {
                                exportShelfToPDF()
                            }
                            Divider()
                        }
                        Button("置顶贴图到桌面") {
                            PinnedImageManager.shared.pin(image: nsImage)
                        }
                        Button("进入标注与美化工作台") {
                            AnnotationEditorCoordinator.shared.openEditor(for: item.cgImage)
                        }
                        Button("离线 OCR 识字 / 二维码") {
                            Task { @MainActor in
                                if let res = try? await VisionOCRService.recognizeTextAndCodes(from: item.cgImage),
                                   !res.fullText.isEmpty {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(res.fullText, forType: .string)
                                }
                            }
                        }
                        Button("离线神经截图翻译") {
                            ScreenshotTranslationCoordinator.shared.translateAndPresent(cgImage: item.cgImage)
                        }
                        Button("Vision 一键抠图（去背景）") {
                            Task { @MainActor in
                                if let cutout = try? await CaptureImageProcessor.removeBackground(from: item.cgImage) {
                                    coordinator.deliverCapturedImage(cutout, toast: "抠图已复制")
                                }
                            }
                        }
                        Button("用 Prism HDR 看图器打开") {
                            ImageViewerCoordinator.shared.openImage(at: item.tempFileURL)
                        }
                        Divider()
                        Button("删除此张截图") {
                            coordinator.removeShelfItem(item.id)
                        }
                        Button("清空收纳架全部截图") {
                            coordinator.clearAllShelfItems()
                        }
                    }

                GlassEffectContainer(spacing: 5) {
                    HStack(spacing: 5) {
                        Button("标注") {
                            AnnotationEditorCoordinator.shared.openEditor(for: item.cgImage)
                        }
                        Button("贴图") {
                            PinnedImageManager.shared.pin(image: nsImage)
                        }
                        Button("翻译") {
                            ScreenshotTranslationCoordinator.shared.translateAndPresent(cgImage: item.cgImage)
                        }
                        if coordinator.shelfItems.count >= 2 {
                            Button("拼接(\(coordinator.shelfItems.count))") {
                                MultiImageStitchCoordinator.shared.presentStudio(images: coordinator.shelfItems.map(\.cgImage))
                            }
                        } else {
                            Button("OCR") {
                                Task { @MainActor in
                                    if let res = try? await VisionOCRService.recognizeTextAndCodes(from: item.cgImage),
                                       !res.fullText.isEmpty {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(res.fullText, forType: .string)
                                    }
                                }
                            }
                        }
                        Button("保存") {
                            onSave(item, .png)
                        }
                        .buttonStyle(.glassProminent)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
    }

    private func quickStitchShelf(direction: MultiImageStitcher.StitchDirection) {
        let images = Array(coordinator.shelfItems.map(\.cgImage).reversed())
        if let stitched = MultiImageStitcher.stitch(images: images, direction: direction) {
            coordinator.deliverCapturedImage(stitched, toast: "\(direction.rawValue)完成")
            activeIndex = 0
        }
    }

    private func exportShelfToPDF() {
        let images = Array(coordinator.shelfItems.map(\.cgImage).reversed())
        let folder = PrismSettings.shared.saveDirectoryURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pdfURL = folder.appendingPathComponent("Prism-Shelf-\(Int(Date().timeIntervalSince1970)).pdf")
        if MultiImageStitcher.exportImagesToPDF(images: images, outputURL: pdfURL) {
            PDFToolkitCoordinator.shared.openDocument(at: pdfURL)
        }
    }
}
