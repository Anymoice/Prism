import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// Native macOS 26+ HDR & Live Text Image Viewer with `ImageIO` metadata inspection,
/// neighbor preloading, auto-hiding Liquid Glass Filmstrip & toolbar, and batch format conversion.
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
        window.title = url?.lastPathComponent ?? "Prism 极速看图"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.setContentSize(NSSize(width: 1020, height: 700))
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
    @State private var zoomScale: CGFloat = 1.0
    @State private var rotationDegrees: Double = 0
    @State private var mirrored: Bool = false
    @State private var showCheckerboard: Bool = false
    @State private var showInspector: Bool = false
    @State private var showChrome: Bool = true
    @State private var metadata: [ImageMetadataItem] = []
    @State private var thumbnailCache: [URL: NSImage] = [:]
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
                GeometryReader { geo in
                    ScrollView([.horizontal, .vertical], showsIndicators: false) {
                        HDRLiveTextImageContainer(image: loadedImage)
                            .frame(
                                width: max(geo.size.width * zoomScale, 120),
                                height: max(geo.size.height * zoomScale, 120)
                            )
                            .rotationEffect(.degrees(rotationDegrees))
                            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                    }
                }
                .onTapGesture(count: 2) {
                    withAnimation(.spring(duration: 0.25)) {
                        zoomScale = (zoomScale == 1.0) ? 2.0 : 1.0
                    }
                }
            } else {
                emptyPickerPrompt
            }

            if showChrome {
                VStack {
                    topFloatingGlassBar
                        .padding(.top, 28)
                        .padding(.horizontal, 18)

                    Spacer()

                    if siblingURLs.count > 1 {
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
            guard let first = urls.first else { return false }
            openSelectedURL(first)
            return true
        }
        .onAppear {
            if let url = currentURL {
                openSelectedURL(url)
            }
        }
    }

    @ViewBuilder
    private var backgroundSurface: some View {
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
            .ignoresSafeArea()
        } else {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
        }
    }

    private var emptyPickerPrompt: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 56))
                .foregroundStyle(.cyan)
            Text("拖入图片文件，极速开启 EDR / HDR 看图与实况文本抠图")
                .font(.title3.weight(.semibold))
            Text("支持 HEIC / AVIF / WebP / PNG / JPEG / GIF / SVG / RAW · 左右方向键零延迟翻页")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("打开图片...") {
                pickImageFromDisk()
            }
            .buttonStyle(.glassProminent)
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
                        .frame(maxWidth: 220)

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

                Button("\(Int(zoomScale * 100))%") {
                    zoomScale = 1.0
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                }
                .font(.caption.monospacedDigit())

                Button {
                    zoomScale = min(zoomScale + 0.25, 6.0)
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
                        PinnedImageManager.shared.pin(image: loadedImage)
                    } label: {
                        Image(systemName: "pin")
                    }
                    .help("置顶贴图")

                    Menu("转存格式") {
                        Button("导出为 PNG") { convertCurrentImage(to: .png, ext: "png") }
                        Button("导出为 JPEG") { convertCurrentImage(to: .jpeg, ext: "jpg") }
                        Button("导出为 HEIC") { convertCurrentImage(to: .heic, ext: "heic") }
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
                        .foregroundStyle(.secondary)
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
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(siblingURLs.enumerated()), id: \.element) { idx, url in
                        Button {
                            selectSibling(at: idx)
                        } label: {
                            Group {
                                if let thumb = thumbnailCache[url] {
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
            Text("图像与 EXIF 检视器")
                .font(.subheadline.bold())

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
        .frame(width: 250)
        .prismGlassCard(cornerRadius: 18)
    }

    // MARK: - Loading, Neighbor Prefetch & Conversion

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
        loadImageAndMetadata(from: url)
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
        loadImageAndMetadata(from: url)
    }

    private func loadImageAndMetadata(from url: URL) {
        loadedImage = NSImage(contentsOf: url)
        metadata = Self.extractMetadata(from: url)

        // Prefetch +/- 2 neighbors for zero-latency arrow-key navigation
        for delta in [-2, -1, 1, 2] {
            let neighborIdx = currentIndex + delta
            if siblingURLs.indices.contains(neighborIdx) {
                let neighborURL = siblingURLs[neighborIdx]
                Task { await ensureThumbnail(for: neighborURL) }
            }
        }
    }

    private func ensureThumbnail(for url: URL) async {
        guard thumbnailCache[url] == nil else { return }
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
            thumbnailCache[url] = NSImage(cgImage: cgThumb, size: NSSize(width: cgThumb.width, height: cgThumb.height))
        }
    }

    private static func extractMetadata(from url: URL) -> [ImageMetadataItem] {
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
        return result
    }

    private func convertCurrentImage(to utType: UTType, ext: String) {
        guard let currentURL,
              let src = CGImageSourceCreateWithURL(currentURL as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }

        let save = NSSavePanel()
        save.allowedContentTypes = [utType]
        save.nameFieldStringValue = "\(currentURL.deletingPathExtension().lastPathComponent).\(ext)"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        if let dest = CGImageDestinationCreateWithURL(outURL as CFURL, utType.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cg, nil)
            if CGImageDestinationFinalize(dest) {
                statusBanner = "已导出 \(outURL.lastPathComponent)"
            }
        }
    }
}

// MARK: - AppKit HDR NSImageView + VisionKit Live Text & Subject Lifting Overlay

private struct HDRLiveTextImageContainer: NSViewRepresentable {
    let image: NSImage

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)

        let imageView = NSImageView(frame: .zero)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.animates = true
        imageView.preferredImageDynamicRange = .high
        imageView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(imageView)

        let overlay = ImageAnalysisOverlayView(frame: .zero)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        overlay.trackingImageView = imageView
        container.addSubview(overlay)

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: container.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: container.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        context.coordinator.imageView = imageView
        context.coordinator.overlayView = overlay
        context.coordinator.analyze(image: image)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if context.coordinator.currentImage !== image {
            context.coordinator.analyze(image: image)
        }
    }

    @MainActor
    final class Coordinator {
        weak var imageView: NSImageView?
        weak var overlayView: ImageAnalysisOverlayView?
        var currentImage: NSImage?
        private let analyzer = ImageAnalyzer()
        private var analysisTask: Task<Void, Never>?

        func analyze(image: NSImage) {
            currentImage = image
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
