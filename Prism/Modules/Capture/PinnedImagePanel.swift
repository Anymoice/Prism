import AppKit
import SwiftUI

/// Floating desktop Pinned Image ("贴图") borderless NSPanel with full 1Capture parity:
/// - Scroll-to-zoom (20%–500%), opacity presets, click-through lock
/// - Full Right-Click Context Menu (Copy, Save PNG/JPEG/WebP, OCR, Vision Remove Background,
///   Re-annotate, Quick Note, Square/Rounded Corners, 1px Border, Zoom/Opacity presets, Hide/Close All)
/// - Pin Clipboard Image OR Pin Clipboard Text rendered as a clean desktop card!
/// - Hide / Show All Pinned Images & Restore Last Closed Pinned Image
@MainActor
public final class PinnedImageManager {
    public static let shared = PinnedImageManager()

    public private(set) var activePanels: [PinnedImagePanel] = []
    public private(set) var allHidden: Bool = false
    public private(set) var lastClosedImage: NSImage?

    private init() {}

    public func pin(image: NSImage, at origin: CGPoint? = nil, initialNote: String = "") {
        let size = image.size
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1200, height: 800)
        let clampedWidth = min(max(size.width, 180), screenFrame.width * 0.65)
        let scale = size.width > 0 ? (clampedWidth / size.width) : 1.0
        let targetSize = NSSize(width: max(size.width * scale, 180), height: max(size.height * scale, 110))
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
        }
        activePanels.append(panel)
        allHidden = false
        panel.orderFrontRegardless()
    }

    /// 1Capture v1.8.2 parity: Pins clipboard image, OR if clipboard holds text, renders it as a crisp desktop memo card!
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
    }

    public func closeAll() {
        for panel in activePanels {
            panel.close()
        }
        activePanels.removeAll()
        allHidden = false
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

    private func installContentView(image: NSImage, initialNote: String) {
        let root = PinnedImageContentView(
            image: image,
            initialNote: initialNote,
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

private struct PinnedImageContentView: View {
    let image: NSImage
    @State var noteText: String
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

    init(
        image: NSImage,
        initialNote: String,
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
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(.white.opacity(showCrispBorder ? 0.35 : 0), lineWidth: 1)
                    )
                    .onTapGesture(count: 2) {
                        onClose()
                    }

                if isHovering {
                    GlassEffectContainer(spacing: 6) {
                        HStack(spacing: 6) {
                            Slider(value: $opacity, in: 0.25...1.0)
                                .frame(width: 56)
                                .onChange(of: opacity) { _, val in
                                    onOpacityChange(CGFloat(val))
                                }

                            Button {
                                showNoteEditor.toggle()
                            } label: {
                                Image(systemName: showNoteEditor ? "note.text.badge.plus" : "note.text")
                            }
                            .help("快捷便签 (Quick Note)")

                            Button {
                                showCrispBorder.toggle()
                            } label: {
                                Image(systemName: "rectangle.dashed")
                            }
                            .help("切换 1px 描边")

                            Button(action: onAnnotate) {
                                Image(systemName: "pencil.and.outline")
                            }
                            .help("重新进入标注美化")

                            Button(action: onOCR) {
                                Image(systemName: "text.viewfinder")
                            }
                            .help("离线 OCR")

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
        // Full 1Capture-Parity Pinned Window Right-Click Context Menu
        .contextMenu {
            Button("复制图片") { onCopy() }

            Menu("另存为图片...") {
                Button("保存为 PNG") { onSaveFormat(.png) }
                Button("保存为 JPEG") { onSaveFormat(.jpeg) }
                Button("保存为 WebP") { onSaveFormat(.webp) }
            }

            Divider()

            Button("离线 OCR 识别文字 / 二维码") { onOCR() }
            Button("截图翻译（文本 / 图片覆盖模式）") {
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
