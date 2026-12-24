import AppKit
import SwiftUI

/// Floating desktop Pinned Image ("贴图") borderless NSPanel supporting scroll-to-zoom,
/// opacity control, click-through lock (`ignoresMouseEvents`), and Liquid Glass hover controls.
@MainActor
public final class PinnedImageManager {
    public static let shared = PinnedImageManager()

    public private(set) var activePanels: [PinnedImagePanel] = []

    private init() {}

    public func pin(image: NSImage, at origin: CGPoint? = nil) {
        let size = image.size
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 100, y: 100, width: 1200, height: 800)
        let clampedWidth = min(max(size.width, 160), screenFrame.width * 0.65)
        let scale = size.width > 0 ? (clampedWidth / size.width) : 1.0
        let targetSize = NSSize(width: max(size.width * scale, 160), height: max(size.height * scale, 100))
        let resolvedOrigin = origin ?? CGPoint(
            x: screenFrame.midX - targetSize.width / 2,
            y: screenFrame.midY - targetSize.height / 2
        )

        let panel = PinnedImagePanel(
            image: image,
            contentRect: NSRect(origin: resolvedOrigin, size: targetSize)
        ) { [weak self] closed in
            self?.activePanels.removeAll { $0 === closed }
        }
        activePanels.append(panel)
        panel.orderFrontRegardless()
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
        if enabled {
            alphaValue = min(alphaValue, 0.85)
        } else {
            alphaValue = 1.0
        }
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
    let onOpacityChange: (CGFloat) -> Void
    let onToggleClickThrough: () -> Void
    let onCopy: () -> Void
    let onOCR: () -> Void
    let onClose: () -> Void

    @State private var isHovering = false
    @State private var opacity: Double = 1.0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(.white.opacity(0.28), lineWidth: 1)
                )

            if isHovering {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Slider(value: $opacity, in: 0.25...1.0)
                            .frame(width: 64)
                            .onChange(of: opacity) { _, val in
                                onOpacityChange(CGFloat(val))
                            }

                        Button(action: onOCR) {
                            Image(systemName: "text.viewfinder")
                        }
                        .help("离线 OCR 识字并复制")

                        Button(action: onCopy) {
                            Image(systemName: "doc.on.doc")
                        }
                        .help("复制图片")

                        Button(action: onToggleClickThrough) {
                            Image(systemName: "hand.point.up.braille")
                        }
                        .help("开启鼠标穿透（可在菜单栏恢复解锁）")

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
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
