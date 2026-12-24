import AppKit
import SwiftUI

/// Floating desktop Pinned Image ("贴图") borderless NSPanel supporting:
/// - Scroll-to-zoom (20%–500%), opacity slider, click-through lock
/// - 1Capture Quick Notes (editable memo attached right on the pinned card!)
/// - Border style toggle (1px crisp / clean borderless)
/// - Pin current Clipboard image directly to desktop
/// - Hide / Show All Pinned Images workflow
@MainActor
public final class PinnedImageManager {
    public static let shared = PinnedImageManager()

    public private(set) var activePanels: [PinnedImagePanel] = []
    public private(set) var allHidden: Bool = false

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
        ) { [weak self] closed in
            self?.activePanels.removeAll { $0 === closed }
        }
        activePanels.append(panel)
        allHidden = false
        panel.orderFrontRegardless()
    }

    public func pinCurrentClipboardImage() {
        if let img = NSImage(pasteboard: NSPasteboard.general) {
            pin(image: img)
        } else {
            NSSound.beep()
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
}

@MainActor
public final class PinnedImagePanel: NSPanel {
    private let pinnedImage: NSImage
    private var zoomFactor: CGFloat = 1.0
    private let baseSize: NSSize
    private var isClickThrough: Bool = false
    private let onCloseCallback: (PinnedImagePanel) -> Void

    public init(
        image: NSImage,
        initialNote: String = "",
        contentRect: NSRect,
        onClose: @escaping (PinnedImagePanel) -> Void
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

        let root = PinnedImageContentView(
            image: image,
            initialNote: initialNote,
            onOpacityChange: { [weak self] alpha in
                self?.alphaValue = alpha
            },
            onToggleClickThrough: { [weak self] in
                self?.setClickThrough(true)
            },
            onCopy: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([image])
            },
            onOCR: {
                guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                Task { @MainActor in
                    if let res = try? await VisionOCRService.recognizeTextAndCodes(from: cg),
                       !res.fullText.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(res.fullText, forType: .string)
                    }
                }
            },
            onAnnotate: {
                if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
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

    public override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY * 0.008
        zoomFactor = min(max(zoomFactor + delta, 0.2), 5.0)
        let newSize = NSSize(width: baseSize.width * zoomFactor, height: baseSize.height * zoomFactor)
        var frame = self.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        frame.size = newSize
        frame.origin = CGPoint(x: center.x - newSize.width / 2, y: center.y - newSize.height / 2)
        setFrame(frame, display: true)
    }

    public override func close() {
        onCloseCallback(self)
        super.close()
    }

    public override var canBecomeKey: Bool { !isClickThrough }
}

private struct PinnedImageContentView: View {
    let image: NSImage
    @State var noteText: String
    let onOpacityChange: (CGFloat) -> Void
    let onToggleClickThrough: () -> Void
    let onCopy: () -> Void
    let onOCR: () -> Void
    let onAnnotate: () -> Void
    let onClose: () -> Void

    @State private var isHovering = false
    @State private var opacity: Double = 1.0
    @State private var showNoteEditor: Bool = false
    @State private var showCrispBorder: Bool = true

    init(
        image: NSImage,
        initialNote: String,
        onOpacityChange: @escaping (CGFloat) -> Void,
        onToggleClickThrough: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onOCR: @escaping () -> Void,
        onAnnotate: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.image = image
        _noteText = State(initialValue: initialNote)
        _showNoteEditor = State(initialValue: !initialNote.isEmpty)
        self.onOpacityChange = onOpacityChange
        self.onToggleClickThrough = onToggleClickThrough
        self.onCopy = onCopy
        self.onOCR = onOCR
        self.onAnnotate = onAnnotate
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.white.opacity(showCrispBorder ? 0.35 : 0), lineWidth: 1)
                    )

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
                            .help("进入标注美化")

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
    }
}
