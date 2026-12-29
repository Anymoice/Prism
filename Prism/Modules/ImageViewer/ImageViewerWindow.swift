import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// Bounded `NSCache` shared across ImageViewer sessions so browsing 500+ RAW/HEIC directories
/// keeps memory strictly bounded while delivering instant neighbor transitions.
@MainActor
private final class ImageViewerMemoryCache {
    static let shared = ImageViewerMemoryCache()
    let thumbnails = NSCache<NSURL, NSImage>()
    let fullImages = NSCache<NSURL, NSImage>()

    private init() {
        thumbnails.countLimit = 180
        fullImages.countLimit = 10
    }
}

/// Native macOS 26+ HDR & Live Text Image Viewer with:
/// - Hardware AppKit `NSScrollView` trackpad pinch-to-zoom (`0.2x–10x`) & smooth two-finger pan
/// - Bottom-right **Navigator Minimap** when zoomed past `1.35x`
/// - Dual-Image **A/B Split Slider Comparison Mode** (Before / After pixel comparison)
/// - Inline **Crop & Resize** + **1-Click Strip Privacy EXIF** + **Batch Format Converter (`PNG/JPEG/HEIC/WebP`)**
@MainActor
public final class ImageViewerCoordinator {
    public static let shared = ImageViewerCoordinator()

    private var openWindows: [NSWindow] = []

    private init() {}

    public func openImage(at url: URL? = nil) {
        guard PrismSettings.shared.isImageViewerEnabled else { return }
        let view = ImageViewerWorkspaceView(initialURL: url)
        let controller = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: controller)
        window.title = url?.lastPathComponent ?? "Prism 极速 HDR 看图"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.setContentSize(NSSize(width: 1060, height: 720))
        window.center()
        openWindows.append(window)
        DockPolicyCoordinator.shared.registerRegularWindow(window)
    }
}

public struct ImageMetadataItem: Identifiable, Sendable {
    public let id = UUID()
    public let label: String
    public let value: String
}

public struct ImageViewerWorkspaceView: View {
    @State private var currentURL: URL?
    @State private var siblingURLs: [URL] = []
    @State private var currentIndex: Int = 0
    @State private var loadedImage: NSImage?
    @State private var compareImageB: NSImage?
    @State private var compareImageBName: String = ""
    @State private var isABCompareActive: Bool = false
    @State private var abSplitFraction: CGFloat = 0.5

    @State private var zoomScale: CGFloat = 1.0
    @State private var viewportNormRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var rotationDegrees: Double = 0
    @State private var mirrored: Bool = false
    @State private var showCheckerboard: Bool = false
    @State private var showInspector: Bool = false
    @State private var showChrome: Bool = true
    @State private var showCropResizeSheet: Bool = false
    @State private var showBatchConverterSheet: Bool = false
    @State private var metadata: [ImageMetadataItem] = []
    @State private var thumbnailGeneration: Int = 0
    @State private var statusBanner: String?

    private static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "avif", "webp", "gif",
        "tiff", "tif", "svg", "bmp", "icns", "dng", "cr2", "nef", "arw", "psd"
    ]

    public init(initialURL: URL? = nil) {
        _currentURL = State(initialValue: initialURL)
    }

    public var body: some View {
        ZStack {
            backgroundSurface

            if let loadedImage {
                if isABCompareActive, let compareB = compareImageB {
                    ABSplitComparisonCanvas(
                        imageA: loadedImage,
                        labelA: currentURL?.lastPathComponent ?? "原图 A",
                        imageB: compareB,
                        labelB: compareImageBName,
                        splitFraction: $abSplitFraction
                    )
                    .padding(.vertical, 54)
                    .padding(.horizontal, 24)
                } else {
                    HardwareZoomHDRImageContainer(
                        image: loadedImage,
                        requestedMagnification: $zoomScale,
                        visibleNormalizedRect: $viewportNormRect
                    )
                    .rotationEffect(.degrees(rotationDegrees))
                    .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                    .onTapGesture(count: 2) {
                        zoomScale = (abs(zoomScale - 1.0) < 0.08) ? 2.0 : 1.0
                    }
                }
            } else {
                emptyPickerPrompt
            }

            // Bottom-Right Navigator Minimap when zoomed > 1.35x
            if let loadedImage, !isABCompareActive, zoomScale > 1.35 {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        navigatorMinimap(for: loadedImage)
                            .padding(.trailing, showInspector ? 274 : 18)
                            .padding(.bottom, siblingURLs.count > 1 && showChrome ? 90 : 18)
                    }
                }
                .allowsHitTesting(false)
            }

            if showChrome {
                VStack {
                    topFloatingGlassBar
                        .padding(.top, 28)
                        .padding(.horizontal, 18)

                    Spacer()

                    if siblingURLs.count > 1 && !isABCompareActive {
                        bottomGlassFilmstrip
                            .padding(.bottom, 14)
                            .padding(.horizontal, 18)
                    }
                }
            }

            if showInspector && currentURL != nil {
                HStack {
                    Spacer()
                    metadataInspectorPanel
                        .padding(.trailing, 14)
                        .padding(.vertical, 76)
                }
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.2)) {
                showChrome = hovering || loadedImage == nil
            }
        }
        .focusable()
        .onKeyPress(.leftArrow) {
            stepImage(by: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            stepImage(by: 1)
            return .handled
        }
        .dropDestination(for: URL.self) { urls, _ in
            if urls.count >= 2, let first = urls.first {
                openSelectedURL(first)
                if let second = NSImage(contentsOf: urls[1]) {
                    compareImageB = second
                    compareImageBName = urls[1].lastPathComponent
                    isABCompareActive = true
                }
                return true
            }
            guard let first = urls.first else { return false }
            openSelectedURL(first)
            return true
        }
        .sheet(isPresented: $showCropResizeSheet) {
            if let loadedImage {
                ImageCropResizeSheet(sourceURL: currentURL, sourceImage: loadedImage) { savedURL in
                    statusBanner = "已保存 \(savedURL.lastPathComponent)"
                    openSelectedURL(savedURL)
                }
            }
        }
        .sheet(isPresented: $showBatchConverterSheet) {
            ImageBatchConverterSheet(initialURLs: siblingURLs.isEmpty ? (currentURL.map { [$0] } ?? []) : siblingURLs)
        }
        .onAppear {
            if let url = currentURL {
                openSelectedURL(url)
            }
        }
    }

    @ViewBuilder
    private var backgroundSurface: some View {
        // Content canvas stays clean & non-translucent (Zero-Bleed rule)
        if showCheckerboard {
            Canvas { ctx, size in
                let cell: CGFloat = 16
                for row in 0...Int(size.height / cell) {
                    for col in 0...Int(size.width / cell) where (row + col).isMultiple(of: 2) {
                        let rect = CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell)
                        ctx.fill(Path(rect), with: .color(.secondary.opacity(0.16)))
                    }
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .ignoresSafeArea()
        } else {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
        }
    }

    private func navigatorMinimap(for image: NSImage) -> some View {
        let aspect = max(image.size.width, 1) / max(image.size.height, 1)
        let boxW: CGFloat = aspect >= 1 ? 140 : round(105 * aspect)
        let boxH: CGFloat = aspect >= 1 ? round(140 / aspect) : 105

        return ZStack(alignment: .topLeading) {
            Image(nsImage: image)
                .resizable()
                .frame(width: boxW, height: boxH)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            let vx = min(max(viewportNormRect.minX, 0), 1) * boxW
            let vy = min(max(viewportNormRect.minY, 0), 1) * boxH
            let vw = min(max(viewportNormRect.width, 0.05), 1 - min(max(viewportNormRect.minX, 0), 0.95)) * boxW
            let vh = min(max(viewportNormRect.height, 0.05), 1 - min(max(viewportNormRect.minY, 0), 0.95)) * boxH

            Rectangle()
                .strokeBorder(Color.cyan, lineWidth: 1.6)
                .background(Color.cyan.opacity(0.16))
                .frame(width: vw, height: vh)
                .offset(x: vx, y: vy)
        }
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.72)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.24), lineWidth: 1))
    }

    private var emptyPickerPrompt: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 56))
                .foregroundStyle(.cyan)
            Text("拖入图片开启 EDR / HDR 硬件缩放看图（拖入 2 张图片直接进入 A/B 滑动对比）")
                .font(.title3.weight(.semibold))
            Text("支持触控板无级捏合缩放 + 导航小地图 · 裁剪改尺寸 · 抹除 GPS 隐私 EXIF · 批量转换 WebP/HEIC/PNG/JPEG")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("打开图片...") {
                    pickImageFromDisk()
                }
                .buttonStyle(.glassProminent)

                Button("批量格式转换与瘦身...") {
                    showBatchConverterSheet = true
                }
                .buttonStyle(.glass)
            }
        }
        .padding(34)
        .prismGlassCard(cornerRadius: 24)
    }

    private var topFloatingGlassBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    pickImageFromDisk()
                } label: {
                    Image(systemName: "folder")
                }
                .help("打开图片")

                if let currentURL {
                    Text(currentURL.lastPathComponent)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: 185)

                    if !siblingURLs.isEmpty {
                        Text("\(currentIndex + 1)/\(siblingURLs.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Divider().frame(height: 16)

                Button {
                    zoomScale = max(zoomScale - 0.25, 0.25)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }

                Button("\(Int(round(zoomScale * 100)))%") {
                    zoomScale = 1.0
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                }
                .font(.caption.monospacedDigit())

                Button {
                    zoomScale = min(zoomScale + 0.25, 8.0)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }

                Button {
                    rotationDegrees += 90
                } label: {
                    Image(systemName: "rotate.right")
                }
                .help("顺时针旋转 90°")

                Button {
                    mirrored.toggle()
                } label: {
                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                }
                .help("水平镜像翻转")

                Button {
                    showCheckerboard.toggle()
                } label: {
                    Image(systemName: "checkerboard.rectangle")
                }
                .help("透明棋盘背景切换")

                if let loadedImage {
                    Button {
                        showCropResizeSheet = true
                    } label: {
                        Image(systemName: "crop")
                    }
                    .help("裁剪、改尺寸与抹除隐私 EXIF")

                    Button {
                        toggleABComparison()
                    } label: {
                        Image(systemName: "slider.horizontal.below.square.and.square.filled")
                    }
                    .tint(isABCompareActive ? .cyan : nil)
                    .help("双图 A/B 滑动对比模式")

                    Button {
                        PinnedImageManager.shared.pin(image: loadedImage)
                    } label: {
                        Image(systemName: "pin")
                    }
                    .help("置顶贴图")

                    Menu("工具/批量") {
                        Button("裁剪与修改尺寸...") { showCropResizeSheet = true }
                        Button("一键抹除 GPS/相机隐私 EXIF 另存...") { exportStrippedEXIFCopy() }
                        Button("选择对比图进入双图 A/B 对比...") { pickSecondImageForABCompare() }
                        Divider()
                        Button("批量图片格式转换与瘦身...") { showBatchConverterSheet = true }
                        Divider()
                        Button("转存为 PNG") { convertCurrentImage(to: .png) }
                        Button("转存为 JPEG") { convertCurrentImage(to: .jpeg) }
                        Button("转存为 HEIC") { convertCurrentImage(to: .heic) }
                        Button("转存为 WebP") { convertCurrentImage(to: .webp) }
                    }
                } else {
                    Button("批量转换") {
                        showBatchConverterSheet = true
                    }
                }

                Button {
                    showInspector.toggle()
                } label: {
                    Image(systemName: "info.circle")
                }
                .tint(showInspector ? .accentColor : nil)
                .help("EXIF 与色彩元数据面板")

                if let statusBanner {
                    Text(statusBanner)
                        .font(.caption2)
                        .foregroundStyle(.cyan)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .prismClearGlassCapsule()
        }
    }

    private var bottomGlassFilmstrip: some View {
        let _ = thumbnailGeneration
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(siblingURLs.enumerated()), id: \.element) { idx, url in
                        let cachedThumb = ImageViewerMemoryCache.shared.thumbnails.object(forKey: url as NSURL)
                        Button {
                            selectSibling(at: idx)
                        } label: {
                            Group {
                                if let thumb = cachedThumb {
                                    Image(nsImage: thumb)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                } else {
                                    Image(systemName: "photo")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(idx == currentIndex ? Color.cyan : Color.clear, lineWidth: 2)
                            )
                        }
                        .buttonStyle(.plain)
                        .id(idx)
                        .task {
                            await ensureThumbnail(for: url)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: 680, maxHeight: 66)
            .prismGlassCard(cornerRadius: 16)
            .onChange(of: currentIndex) { _, newIdx in
                withAnimation {
                    proxy.scrollTo(newIdx, anchor: .center)
                }
            }
        }
    }

    private var metadataInspectorPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("图像与 EXIF 检视器")
                    .font(.subheadline.bold())
                Spacer()
                Button("抹除 EXIF") {
                    exportStrippedEXIFCopy()
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(metadata) { item in
                        HStack(alignment: .top) {
                            Text(item.label)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 72, alignment: .leading)
                            Text(item.value)
                                .font(.caption.monospacedDigit())
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 254)
        .prismGlassCard(cornerRadius: 18)
    }

    // MARK: - A/B Comparison Helpers

    private func toggleABComparison() {
        if isABCompareActive {
            isABCompareActive = false
            return
        }
        if compareImageB != nil {
            isABCompareActive = true
            return
        }
        if siblingURLs.count >= 2 {
            let nextIdx = (currentIndex + 1) % siblingURLs.count
            let nextURL = siblingURLs[nextIdx]
            if let imgB = NSImage(contentsOf: nextURL) {
                compareImageB = imgB
                compareImageBName = nextURL.lastPathComponent
                isABCompareActive = true
                return
            }
        }
        pickSecondImageForABCompare()
    }

    private func pickSecondImageForABCompare() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "选择对比图 B"
        if panel.runModal() == .OK, let url = panel.url, let imgB = NSImage(contentsOf: url) {
            compareImageB = imgB
            compareImageBName = url.lastPathComponent
            isABCompareActive = true
        }
    }

    // MARK: - Async Off-Main-Thread Image Decoding, Neighbor Prefetch & Conversion

    private func pickImageFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            openSelectedURL(url)
        }
    }

    private func openSelectedURL(_ url: URL) {
        currentURL = url
        isABCompareActive = false
        zoomScale = 1.0
        let folder = url.deletingLastPathComponent()
        if let items = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            let filtered = items
                .filter { Self.supportedExtensions.contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            siblingURLs = filtered
            currentIndex = filtered.firstIndex(of: url) ?? 0
        } else {
            siblingURLs = [url]
            currentIndex = 0
        }
        loadImageAndMetadataAsync(from: url)
    }

    private func stepImage(by offset: Int) {
        guard !siblingURLs.isEmpty else { return }
        let next = (currentIndex + offset + siblingURLs.count) % siblingURLs.count
        selectSibling(at: next)
    }

    private func selectSibling(at index: Int) {
        guard siblingURLs.indices.contains(index) else { return }
        currentIndex = index
        let url = siblingURLs[index]
        currentURL = url
        rotationDegrees = 0
        mirrored = false
        zoomScale = 1.0
        loadImageAndMetadataAsync(from: url)
    }

    private func loadImageAndMetadataAsync(from url: URL) {
        if let cached = ImageViewerMemoryCache.shared.fullImages.object(forKey: url as NSURL) {
            loadedImage = cached
        }
        let ext = url.pathExtension.lowercased()
        let needsMainActorAnimatedOrVector = (ext == "gif" || ext == "svg" || ext == "icns")

        Task { @MainActor in
            let (decodedCG, extractedMeta) = await Task.detached(priority: .userInitiated) { () -> (CGImage?, [ImageMetadataItem]) in
                let meta = Self.extractMetadata(from: url)
                guard !needsMainActorAnimatedOrVector,
                      let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
                    return (nil, meta)
                }
                let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
                let cg = CGImageSourceCreateImageAtIndex(src, 0, opts)
                return (cg, meta)
            }.value

            guard self.currentURL == url else { return }
            let finalImage: NSImage?
            if let cg = decodedCG {
                finalImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            } else {
                finalImage = NSImage(contentsOf: url)
            }
            if let finalImage {
                ImageViewerMemoryCache.shared.fullImages.setObject(finalImage, forKey: url as NSURL)
                self.loadedImage = finalImage
            }
            self.metadata = extractedMeta
        }

        for delta in [-2, -1, 1, 2] {
            let neighborIdx = currentIndex + delta
            if siblingURLs.indices.contains(neighborIdx) {
                let neighborURL = siblingURLs[neighborIdx]
                Task { await ensureThumbnail(for: neighborURL) }
            }
        }
    }

    private func ensureThumbnail(for url: URL) async {
        guard ImageViewerMemoryCache.shared.thumbnails.object(forKey: url as NSURL) == nil else { return }
        let cgThumb: CGImage? = await Task.detached(priority: .utility) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 120
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }.value

        if let cgThumb {
            let thumbImg = NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
            ImageViewerMemoryCache.shared.thumbnails.setObject(thumbImg, forKey: url as NSURL)
            thumbnailGeneration += 1
        }
    }

    private static nonisolated func extractMetadata(from url: URL) -> [ImageMetadataItem] {
        var result: [ImageMetadataItem] = [
            ImageMetadataItem(label: "文件名", value: url.lastPathComponent)
        ]
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int64 {
            result.append(ImageMetadataItem(label: "文件大小", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            return result
        }
        if let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int {
            result.append(ImageMetadataItem(label: "像素尺寸", value: "\(w) × \(h)"))
        }
        if let colorModel = props[kCGImagePropertyColorModel] as? String {
            result.append(ImageMetadataItem(label: "色彩模型", value: colorModel))
        }
        if let profile = props[kCGImagePropertyProfileName] as? String {
            result.append(ImageMetadataItem(label: "色彩空间", value: profile))
        }
        if let depth = props[kCGImagePropertyDepth] as? Int {
            result.append(ImageMetadataItem(label: "位深", value: "\(depth)-bit"))
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if let lens = exif[kCGImagePropertyExifLensModel] as? String {
                result.append(ImageMetadataItem(label: "镜头", value: lens))
            }
            if let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                result.append(ImageMetadataItem(label: "拍摄时间", value: date))
            }
        }
        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any], !gps.isEmpty {
            result.append(ImageMetadataItem(label: "隐私提醒", value: "包含 GPS 坐标信息"))
        }
        return result
    }

    private func convertCurrentImage(to format: CaptureExportFormat) {
        guard let currentURL,
              let src = CGImageSourceCreateWithURL(currentURL as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }

        let save = NSSavePanel()
        save.nameFieldStringValue = "\(currentURL.deletingPathExtension().lastPathComponent).\(format.fileExtension)"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        let origProps = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        if ImageProcessingService.exportImage(
            cgImage: cg,
            to: outURL,
            format: format,
            quality: 0.9,
            stripPrivacyEXIF: false,
            originalProperties: origProps
        ) {
            statusBanner = "已导出 \(outURL.lastPathComponent)"
        }
    }

    private func exportStrippedEXIFCopy() {
        guard let currentURL,
              let src = CGImageSourceCreateWithURL(currentURL as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }

        let ext = currentURL.pathExtension.lowercased()
        let fmt: CaptureExportFormat = (ext == "jpg" || ext == "jpeg") ? .jpeg : (ext == "heic" ? .heic : (ext == "webp" ? .webp : .png))
        let save = NSSavePanel()
        save.nameFieldStringValue = "\(currentURL.deletingPathExtension().lastPathComponent)-Clean.\(fmt.fileExtension)"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        if ImageProcessingService.exportImage(
            cgImage: cg,
            to: outURL,
            format: fmt,
            quality: 0.92,
            stripPrivacyEXIF: true
        ) {
            statusBanner = "已抹除隐私 EXIF 导出 \(outURL.lastPathComponent)"
        }
    }
}

// MARK: - Dual-Image A/B Draggable Split Comparison View

private struct ABSplitComparisonCanvas: View {
    let imageA: NSImage
    let labelA: String
    let imageB: NSImage
    let labelB: String
    @Binding var splitFraction: CGFloat

    var body: some View {
        GeometryReader { geo in
            let splitX = min(max(splitFraction, 0.04), 0.96) * geo.size.width

            ZStack(alignment: .leading) {
                // Right / Full Base: Image B
                Image(nsImage: imageB)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: geo.size.width, height: geo.size.height)

                // Left Clipped: Image A
                Image(nsImage: imageA)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .mask(
                        HStack(spacing: 0) {
                            Rectangle().frame(width: splitX)
                            Spacer(minLength: 0)
                        }
                    )

                // Vertical Draggable Divider Handle
                ZStack {
                    Rectangle()
                        .fill(Color.cyan)
                        .frame(width: 2.5, height: geo.size.height)

                    Circle()
                        .fill(Color(red: 0.11, green: 0.12, blue: 0.15))
                        .frame(width: 32, height: 32)
                        .overlay(Circle().stroke(Color.cyan, lineWidth: 2))
                        .overlay(
                            Image(systemName: "arrow.left.and.right")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                        )
                }
                .position(x: splitX, y: geo.size.height / 2)

                // Corner A / B Labels
                VStack {
                    HStack {
                        Text("A · \(labelA)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.black.opacity(0.68)))
                            .foregroundStyle(.white)

                        Spacer()

                        Text("B · \(labelB)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.black.opacity(0.68)))
                            .foregroundStyle(.cyan)
                    }
                    .padding(12)
                    Spacer()
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { val in
                        splitFraction = min(max(val.location.x / max(geo.size.width, 1), 0.04), 0.96)
                    }
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

// MARK: - AppKit NSScrollView Hardware Pinch-to-Zoom + Two-Finger Pan + HDR Live Text Overlay

private struct HardwareZoomHDRImageContainer: NSViewRepresentable {
    let image: NSImage
    @Binding var requestedMagnification: CGFloat
    @Binding var visibleNormalizedRect: CGRect

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView(frame: .zero)
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.25
        scrollView.maxMagnification = 10.0
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true

        let docContainer = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        let imageView = NSImageView(frame: docContainer.bounds)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.preferredImageDynamicRange = .high
        imageView.autoresizingMask = [.width, .height]
        docContainer.addSubview(imageView)

        let overlay = ImageAnalysisOverlayView(frame: docContainer.bounds)
        overlay.autoresizingMask = [.width, .height]
        overlay.trackingImageView = imageView
        docContainer.addSubview(overlay)

        scrollView.documentView = docContainer
        scrollView.contentView.postsBoundsChangedNotifications = true

        context.coordinator.scrollView = scrollView
        context.coordinator.docContainer = docContainer
        context.coordinator.imageView = imageView
        context.coordinator.overlayView = overlay
        context.coordinator.installObservers()
        context.coordinator.analyze(image: image)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        if let doc = context.coordinator.docContainer, scrollView.bounds.width > 10 && scrollView.bounds.height > 10 {
            if doc.frame.size != scrollView.bounds.size && abs(scrollView.magnification - 1.0) < 0.02 {
                doc.frame = NSRect(origin: .zero, size: scrollView.bounds.size)
            }
        }
        if context.coordinator.currentImage !== image {
            context.coordinator.analyze(image: image)
        }
        if abs(scrollView.magnification - requestedMagnification) > 0.02 {
            context.coordinator.isProgrammaticZoom = true
            scrollView.magnification = requestedMagnification
            context.coordinator.isProgrammaticZoom = false
            context.coordinator.publishViewport()
        }
    }

    @MainActor
    final class Coordinator {
        var parent: HardwareZoomHDRImageContainer
        weak var scrollView: NSScrollView?
        weak var docContainer: NSView?
        weak var imageView: NSImageView?
        weak var overlayView: ImageAnalysisOverlayView?
        var currentImage: NSImage?
        var isProgrammaticZoom = false

        private let analyzer = ImageAnalyzer()
        private var analysisTask: Task<Void, Never>?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

        init(parent: HardwareZoomHDRImageContainer) {
            self.parent = parent
        }

        deinit {
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func installObservers() {
            guard let scrollView else { return }
            let nc = NotificationCenter.default
            observers.append(
                nc.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleScrollOrMagnify()
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleScrollOrMagnify()
                    }
                }
            )
        }

        private func handleScrollOrMagnify() {
            guard !isProgrammaticZoom, let scrollView else { return }
            if abs(parent.requestedMagnification - scrollView.magnification) > 0.015 {
                parent.requestedMagnification = scrollView.magnification
            }
            publishViewport()
        }

        func publishViewport() {
            guard let scrollView, let doc = docContainer else { return }
            let docBounds = doc.bounds
            guard docBounds.width > 1, docBounds.height > 1 else { return }
            let vis = scrollView.documentVisibleRect
            let nx = min(max(vis.minX / docBounds.width, 0), 1)
            // Flip Y to top-left normalized coordinates for SwiftUI minimap
            let ny = min(max(1.0 - (vis.maxY / docBounds.height), 0), 1)
            let nw = min(max(vis.width / docBounds.width, 0.05), 1)
            let nh = min(max(vis.height / docBounds.height, 0.05), 1)
            let rect = CGRect(x: nx, y: ny, width: nw, height: nh)
            if parent.visibleNormalizedRect != rect {
                parent.visibleNormalizedRect = rect
            }
        }

        func analyze(image: NSImage) {
            currentImage = image
            if let scrollView, scrollView.bounds.width > 10 {
                docContainer?.frame = NSRect(origin: .zero, size: scrollView.bounds.size)
            }
            imageView?.image = image
            overlayView?.analysis = nil
            analysisTask?.cancel()

            guard ImageAnalyzer.isSupported else { return }
            analysisTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let config = ImageAnalyzer.Configuration([.text, .machineReadableCode])
                if let result = try? await self.analyzer.analyze(image, orientation: .up, configuration: config),
                   !Task.isCancelled {
                    self.overlayView?.analysis = result
                    self.overlayView?.preferredInteractionTypes = .automatic
                }
            }
        }
    }
}
