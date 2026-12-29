import AppKit
import SwiftUI
import VisionKit

/// Floating desktop Pinned Image ("贴图") borderless NSPanel with full 1Capture Pro parity:
/// - Scroll-to-zoom (20%–500%), opacity presets, click-through lock
/// - 8pt Magnetic Edge Snapping against screen visibleFrame edges and sibling pinned panels (hold `⌥` to bypass)
/// - Interactive Live Text (`实况文本` via `ImageAnalysisOverlayView`) for direct text highlighting & link/QR clicking
/// - Full Right-Click Context Menu (Copy, Save PNG/JPEG/HEIC/WebP, OCR, Offline Translate, Remove Background,
///   Re-annotate, Quick Note, Square/Rounded Corners, 1px Border, Zoom/Opacity presets, Hide/Close All)
/// - Pin Clipboard Image OR Pin Clipboard Text rendered as a clean desktop memo card!
@MainActor
public final class PinnedImageManager {
    public static let shared = PinnedImageManager()

    public private(set) var activePanels: [PinnedImagePanel] = []
    public private(set) var allHidden: Bool = false
    public private(set) var lastClosedImage: NSImage?

    private struct PersistedPinItem: Codable {
        let fileName: String
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat
        let alpha: CGFloat
        let isClickThrough: Bool
    }

    private let sessionDir: URL = {
        let d = PrismDatabase.shared.appSupportDirectory.appendingPathComponent("PinnedSessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private init() {}

    public func pin(
        image: NSImage,
        at origin: CGPoint? = nil,
        explicitSize: NSSize? = nil,
        initialNote: String = "",
        persist: Bool = true
    ) {
        let size = image.size
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1200, height: 800)
        let clampedWidth = min(max(size.width, 180), screenFrame.width * 0.65)
        let scale = size.width > 0 ? (clampedWidth / size.width) : 1.0
        let targetSize = explicitSize ?? NSSize(width: max(size.width * scale, 180), height: max(size.height * scale, 110))
        let resolvedOrigin = origin ?? CGPoint(
            x: screenFrame.midX - targetSize.width / 2,
            y: screenFrame.midY - targetSize.height / 2
        )

        let panel = PinnedImagePanel(
            image: image,
            initialNote: initialNote,
            contentRect: NSRect(origin: resolvedOrigin, size: targetSize)
        ) { [weak self] closed, closedImage in
            self?.lastClosedImage = closedImage
            self?.activePanels.removeAll { $0 === closed }
            self?.persistActiveSession()
        }
        activePanels.append(panel)
        allHidden = false
        panel.orderFrontRegardless()
        if persist {
            persistActiveSession()
        }
    }

    /// Pins clipboard image, OR if clipboard holds text, renders it as a crisp desktop memo card!
    public func pinCurrentClipboardImage() {
        let pb = NSPasteboard.general
        if let img = NSImage(pasteboard: pb) {
            pin(image: img)
            return
        }
        if let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty,
           let rendered = renderTextCardImage(text: text) {
            pin(image: rendered)
            return
        }
        NSSound.beep()
    }

    public func restoreLastClosedPin() {
        if let img = lastClosedImage {
            pin(image: img)
        }
    }

    public func toggleHideShowAll() {
        allHidden.toggle()
        for panel in activePanels {
            if allHidden {
                panel.orderOut(nil)
            } else {
                panel.orderFrontRegardless()
            }
        }
    }

    public func unlockAllClickThroughPanels() {
        for panel in activePanels {
            panel.setClickThrough(false)
        }
        persistActiveSession()
    }

    public func closeAll() {
        for panel in activePanels {
            panel.close()
        }
        activePanels.removeAll()
        allHidden = false
        persistActiveSession()
    }

    public func persistActiveSession() {
        guard PrismSettings.shared.restorePinnedImagesOnLaunch else { return }
        let manifestURL = sessionDir.appendingPathComponent("session.json")
        if let existing = try? FileManager.default.contentsOfDirectory(at: sessionDir, includingPropertiesForKeys: nil) {
            for f in existing { try? FileManager.default.removeItem(at: f) }
        }
        var items: [PersistedPinItem] = []
        for (idx, panel) in activePanels.enumerated() {
            guard let tiff = panel.currentPinnedImage.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { continue }
            let name = "pin-\(idx).png"
            try? png.write(to: sessionDir.appendingPathComponent(name), options: .atomic)
            let fr = panel.frame
            items.append(PersistedPinItem(
                fileName: name,
                x: fr.origin.x,
                y: fr.origin.y,
                width: fr.width,
                height: fr.height,
                alpha: panel.alphaValue,
                isClickThrough: panel.isLockedClickThrough
            ))
        }
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }

    public func restorePersistedSessionIfEnabled() {
        guard PrismSettings.shared.restorePinnedImagesOnLaunch, activePanels.isEmpty else { return }
        let manifestURL = sessionDir.appendingPathComponent("session.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let items = try? JSONDecoder().decode([PersistedPinItem].self, from: data) else { return }
        for item in items {
            let url = sessionDir.appendingPathComponent(item.fileName)
            guard let img = NSImage(contentsOf: url) else { continue }
            pin(
                image: img,
                at: CGPoint(x: item.x, y: item.y),
                explicitSize: NSSize(width: item.width, height: item.height),
                persist: false
            )
            if let last = activePanels.last {
                last.alphaValue = item.alpha
                if item.isClickThrough {
                    last.setClickThrough(true)
                }
            }
        }
    }

    /// Pure magnetic snap calculation (8pt threshold against screen visibleFrame and sibling frames).
    public static func snapRect(
        _ candidate: NSRect,
        screenVisibleFrame: NSRect,
        siblingFrames: [NSRect],
        threshold: CGFloat = 8.0
    ) -> NSRect {
        var result = candidate

        // Screen edge snapping
        if abs(result.minX - screenVisibleFrame.minX) <= threshold {
            result.origin.x = screenVisibleFrame.minX
        } else if abs(result.maxX - screenVisibleFrame.maxX) <= threshold {
            result.origin.x = screenVisibleFrame.maxX - result.width
        }

        if abs(result.minY - screenVisibleFrame.minY) <= threshold {
            result.origin.y = screenVisibleFrame.minY
        } else if abs(result.maxY - screenVisibleFrame.maxY) <= threshold {
            result.origin.y = screenVisibleFrame.maxY - result.height
        }

        // Sibling panel edge & alignment snapping (with 6pt clean gap for adjacent edges)
        let gap: CGFloat = 6.0
        for sib in siblingFrames {
            // Horizontal adjacency & edge alignment
            if abs(result.minX - (sib.maxX + gap)) <= threshold {
                result.origin.x = sib.maxX + gap
            } else if abs(result.maxX - (sib.minX - gap)) <= threshold {
                result.origin.x = sib.minX - gap - result.width
            } else if abs(result.minX - sib.minX) <= threshold {
                result.origin.x = sib.minX
            } else if abs(result.maxX - sib.maxX) <= threshold {
                result.origin.x = sib.maxX - result.width
            }

            // Vertical adjacency & edge alignment
            if abs(result.minY - (sib.maxY + gap)) <= threshold {
                result.origin.y = sib.maxY + gap
            } else if abs(result.maxY - (sib.minY - gap)) <= threshold {
                result.origin.y = sib.minY - gap - result.height
            } else if abs(result.minY - sib.minY) <= threshold {
                result.origin.y = sib.minY
            } else if abs(result.maxY - sib.maxY) <= threshold {
                result.origin.y = sib.maxY - result.height
            }
        }
        return result
    }

    private func renderTextCardImage(text: String) -> NSImage? {
        let cardView = VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "pin.fill")
                    .font(.caption)
                    .foregroundStyle(.cyan)
                Text("剪贴板贴图便签")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text(text)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(width: 360, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.12, green: 0.13, blue: 0.16))
        )

        let renderer = ImageRenderer(content: cardView)
        renderer.scale = 2.0
        guard let cg = renderer.cgImage else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2.0, height: CGFloat(cg.height) / 2.0))
    }
}

@MainActor
public final class PinnedImagePanel: NSPanel {
    private var pinnedImage: NSImage
    private var zoomFactor: CGFloat = 1.0
    private let baseSize: NSSize
    private var isClickThrough: Bool = false
    private let onCloseCallback: (PinnedImagePanel, NSImage) -> Void

    public var currentPinnedImage: NSImage { pinnedImage }
    public var isLockedClickThrough: Bool { isClickThrough }

    public init(
        image: NSImage,
        initialNote: String = "",
        contentRect: NSRect,
        onClose: @escaping (PinnedImagePanel, NSImage) -> Void
    ) {
        self.pinnedImage = image
        self.baseSize = contentRect.size
        self.onCloseCallback = onClose

        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )

        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .floating
        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.isMovableByWindowBackground = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        installContentView(image: image, initialNote: initialNote)
    }

    public override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // Hold Option (⌥) while dragging to bypass magnetic snapping
        if NSEvent.modifierFlags.contains(.option) {
            return frameRect
        }
        let targetScreen = screen ?? self.screen ?? NSScreen.main
        guard let visible = targetScreen?.visibleFrame else { return frameRect }
        let siblings = PinnedImageManager.shared.activePanels
            .filter { $0 !== self && $0.isVisible }
            .map(\.frame)
        return PinnedImageManager.snapRect(frameRect, screenVisibleFrame: visible, siblingFrames: siblings)
    }

    private func installContentView(image: NSImage, initialNote: String) {
        let root = PinnedImageContentView(
            image: image,
            initialNote: initialNote,
            onLiveTextModeChanged: { [weak self] active in
                // Disable window-background dragging while highlighting Live Text words
                self?.isMovableByWindowBackground = !active
            },
            onOpacityChange: { [weak self] alpha in
                self?.alphaValue = alpha
            },
            onSetZoom: { [weak self] factor in
                self?.applyZoom(factor)
            },
            onToggleClickThrough: { [weak self] in
                self?.setClickThrough(true)
            },
            onCopy: { [weak self] in
                guard let img = self?.pinnedImage else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([img])
            },
            onSaveFormat: { [weak self] fmt in
                guard let cg = self?.pinnedImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                ScreenshotCoordinator.shared.saveToConfiguredDirectory(cgImage: cg, format: fmt)
            },
            onOCR: { [weak self] in
                guard let cg = self?.pinnedImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                Task { @MainActor in
                    if let res = try? await VisionOCRService.recognizeTextAndCodes(from: cg),
                       !res.fullText.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(res.fullText, forType: .string)
                    }
                }
            },
            onRemoveBackground: { [weak self] in
                guard let self,
                      let cg = self.pinnedImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                Task { @MainActor in
                    if let cutout = try? await CaptureImageProcessor.removeBackground(from: cg) {
                        let ns = NSImage(cgImage: cutout, size: self.pinnedImage.size)
                        self.pinnedImage = ns
                        self.installContentView(image: ns, initialNote: initialNote)
                    }
                }
            },
            onAnnotate: { [weak self] in
                if let cg = self?.pinnedImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    AnnotationEditorCoordinator.shared.openEditor(for: cg)
                }
            },
            onClose: { [weak self] in
                self?.close()
            }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        self.contentView = hosting
    }

    public func setClickThrough(_ enabled: Bool) {
        isClickThrough = enabled
        ignoresMouseEvents = enabled
        alphaValue = enabled ? min(alphaValue, 0.85) : 1.0
    }

    public func applyZoom(_ factor: CGFloat) {
        zoomFactor = min(max(factor, 0.2), 5.0)
        let newSize = NSSize(width: baseSize.width * zoomFactor, height: baseSize.height * zoomFactor)
        var frame = self.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        frame.size = newSize
        frame.origin = CGPoint(x: center.x - newSize.width / 2, y: center.y - newSize.height / 2)
        setFrame(frame, display: true)
    }

    public override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY * 0.008
        applyZoom(zoomFactor + delta)
    }

    public override func close() {
        onCloseCallback(self, pinnedImage)
        super.close()
    }

    public override var canBecomeKey: Bool { !isClickThrough }
}

private struct PinnedLiveTextOverlay: NSViewRepresentable {
    let image: NSImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        let imageView = NSImageView(frame: .zero)
        imageView.imageScaling = .scaleProportionallyUpOrDown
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
        private var task: Task<Void, Never>?

        func analyze(image: NSImage) {
            currentImage = image
            imageView?.image = image
            overlayView?.analysis = nil
            task?.cancel()
            guard ImageAnalyzer.isSupported else { return }
            task = Task { @MainActor [weak self] in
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

private struct PinnedImageContentView: View {
    let image: NSImage
    @State var noteText: String
    let onLiveTextModeChanged: (Bool) -> Void
    let onOpacityChange: (CGFloat) -> Void
    let onSetZoom: (CGFloat) -> Void
    let onToggleClickThrough: () -> Void
    let onCopy: () -> Void
    let onSaveFormat: (CaptureExportFormat) -> Void
    let onOCR: () -> Void
    let onRemoveBackground: () -> Void
    let onAnnotate: () -> Void
    let onClose: () -> Void

    @State private var isHovering = false
    @State private var opacity: Double = 1.0
    @State private var showNoteEditor: Bool = false
    @State private var showCrispBorder: Bool = true
    @State private var useRoundedCorners: Bool = true
    @State private var isLiveTextActive: Bool = false

    init(
        image: NSImage,
        initialNote: String,
        onLiveTextModeChanged: @escaping (Bool) -> Void,
        onOpacityChange: @escaping (CGFloat) -> Void,
        onSetZoom: @escaping (CGFloat) -> Void,
        onToggleClickThrough: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onSaveFormat: @escaping (CaptureExportFormat) -> Void,
        onOCR: @escaping () -> Void,
        onRemoveBackground: @escaping () -> Void,
        onAnnotate: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.image = image
        _noteText = State(initialValue: initialNote)
        _showNoteEditor = State(initialValue: !initialNote.isEmpty)
        self.onLiveTextModeChanged = onLiveTextModeChanged
        self.onOpacityChange = onOpacityChange
        self.onSetZoom = onSetZoom
        self.onToggleClickThrough = onToggleClickThrough
        self.onCopy = onCopy
        self.onSaveFormat = onSaveFormat
        self.onOCR = onOCR
        self.onRemoveBackground = onRemoveBackground
        self.onAnnotate = onAnnotate
        self.onClose = onClose
    }

    var body: some View {
        let radius: CGFloat = useRoundedCorners ? 10 : 0

        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if isLiveTextActive {
                        PinnedLiveTextOverlay(image: image)
                    } else {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .onTapGesture(count: 2) {
                                onClose()
                            }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(isLiveTextActive ? .cyan.opacity(0.75) : .white.opacity(showCrispBorder ? 0.35 : 0), lineWidth: isLiveTextActive ? 1.5 : 1)
                )

                if isHovering {
                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            Slider(value: $opacity, in: 0.25...1.0)
                                .frame(width: 52)
                                .onChange(of: opacity) { _, val in
                                    onOpacityChange(CGFloat(val))
                                }

                            Button {
                                isLiveTextActive.toggle()
                                onLiveTextModeChanged(isLiveTextActive)
                            } label: {
                                Image(systemName: isLiveTextActive ? "text.viewfinder" : "character.cursor.ibeam")
                                    .foregroundStyle(isLiveTextActive ? .cyan : .primary)
                            }
                            .help(isLiveTextActive ? "退出实况文本划词（恢复拖动）" : "开启实况文本（直接划词复制/点链接）")

                            Button {
                                showNoteEditor.toggle()
                            } label: {
                                Image(systemName: showNoteEditor ? "note.text.badge.plus" : "note.text")
                            }
                            .help("快捷便签 (Quick Note)")

                            Button(action: onAnnotate) {
                                Image(systemName: "pencil.and.outline")
                            }
                            .help("重新进入标注美化")

                            Button(action: onOCR) {
                                Image(systemName: "doc.text.viewfinder")
                            }
                            .help("一键提取全文 OCR")

                            Button(action: onCopy) {
                                Image(systemName: "doc.on.doc")
                            }
                            .help("复制图片")

                            Button(action: onToggleClickThrough) {
                                Image(systemName: "hand.point.up.braille")
                            }
                            .help("鼠标穿透锁定")

                            Button(action: onClose) {
                                Image(systemName: "xmark")
                            }
                            .help("关闭贴图")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .prismClearGlassCapsule()
                    }
                    .padding(8)
                }
            }

            if showNoteEditor {
                TextField("添加快捷便签...", text: $noteText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .prismGlassCard(cornerRadius: 8)
                    .padding(.top, 4)
            }
        }
        .onHover { hovering in
            isHovering = hovering
        }
        .contextMenu {
            Button("复制图片") { onCopy() }

            Menu("另存为图片...") {
                Button("保存为 PNG") { onSaveFormat(.png) }
                Button("保存为 JPEG") { onSaveFormat(.jpeg) }
                Button("保存为 HEIC") { onSaveFormat(.heic) }
                Button("保存为 WebP") { onSaveFormat(.webp) }
            }

            Divider()

            Button(isLiveTextActive ? "退出实况文本划词模式" : "开启实况文本（直接划词复制 / 点击链接二维码）") {
                isLiveTextActive.toggle()
                onLiveTextModeChanged(isLiveTextActive)
            }
            Button("离线 OCR 一键提取全文") { onOCR() }
            Button("识别表格为 Markdown / CSV (Excel)") {
                if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    CaptureTableExtractorCoordinator.shared.extractAndPresent(cgImage: cg)
                }
            }
            Button("离线神经截图翻译（图片覆盖 / 双语文本）") {
                if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    ScreenshotTranslationCoordinator.shared.translateAndPresent(cgImage: cg)
                }
            }
            Button("Vision 一键去背景（透明贴图）") { onRemoveBackground() }
            Button("重新进入标注与美化工作台") { onAnnotate() }
            Button(showNoteEditor ? "隐藏快捷便签" : "添加 / 编辑快捷便签") {
                showNoteEditor.toggle()
            }

            Divider()

            Button(useRoundedCorners ? "切换为直角边框" : "切换为圆角边框") {
                useRoundedCorners.toggle()
            }
            Button(showCrispBorder ? "隐藏 1px 描边" : "显示 1px 描边") {
                showCrispBorder.toggle()
            }

            Menu("缩放比例") {
                Button("50%") { onSetZoom(0.5) }
                Button("100% (原始大小)") { onSetZoom(1.0) }
                Button("150%") { onSetZoom(1.5) }
                Button("200%") { onSetZoom(2.0) }
            }

            Menu("窗口透明度") {
                Button("100% 不透明") { opacity = 1.0; onOpacityChange(1.0) }
                Button("80%") { opacity = 0.8; onOpacityChange(0.8) }
                Button("60%") { opacity = 0.6; onOpacityChange(0.6) }
                Button("40%") { opacity = 0.4; onOpacityChange(0.4) }
                Button("25%") { opacity = 0.25; onOpacityChange(0.25) }
            }

            Button("开启幽灵描图穿透模式（45% 半透明 + 鼠标穿透，菜单栏可一键解锁）") {
                opacity = 0.45
                onOpacityChange(0.45)
                onToggleClickThrough()
            }
            Button("启用鼠标穿透锁定") { onToggleClickThrough() }

            Divider()

            Button("隐藏所有置顶贴图") {
                PinnedImageManager.shared.toggleHideShowAll()
            }
            Button("关闭当前贴图（双击也可关闭）") {
                onClose()
            }
            Button("关闭全部置顶贴图") {
                PinnedImageManager.shared.closeAll()
            }
        }
    }
}
