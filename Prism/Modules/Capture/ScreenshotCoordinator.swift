import AppKit
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

/// High-precision macOS 26+ Screenshot Engine powered purely by `ScreenCaptureKit`.
/// Supports interactive region capture with pixel magnifier & color picker, window snap capture,
/// direct offline Vision OCR capture, delayed capture, and Liquid Glass corner Quick Access preview cards.
@MainActor
public final class ScreenshotCoordinator {
    public static let shared = ScreenshotCoordinator()

    public enum CaptureMode: Sendable {
        case interactiveArea
        case interactiveWindow
        case interactiveOCR
        case fullScreen
    }

    private var overlayWindows: [NSWindow] = []
    private var quickAccessPanel: LiquidGlassPanel?
    private var dismissTask: Task<Void, Never>?
    public private(set) var lastSelectionRect: CGRect?

    private init() {}

    public func startCapture(mode: CaptureMode, delaySeconds: Int = 0) {
        guard PrismSettings.shared.isCaptureEnabled else { return }
        guard PermissionsCenter.shared.requestScreenCaptureIfNeeded() else {
            PermissionsCenter.shared.openSystemSettingsPane("Privacy_ScreenCapture")
            return
        }

        Task { @MainActor in
            if delaySeconds > 0 {
                try? await Task.sleep(for: .seconds(delaySeconds))
            }
            await performCaptureFlow(mode: mode)
        }
    }

    private func performCaptureFlow(mode: CaptureMode) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let targetScreen = NSScreen.main ?? NSScreen.screens.first,
                  let scDisplay = matchSCDisplay(for: targetScreen, in: content.displays) else {
                return
            }

            let excluded = content.windows.filter {
                $0.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier
            }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)
            let scale = targetScreen.backingScaleFactor
            let config = SCStreamConfiguration()
            config.width = Int(CGFloat(scDisplay.width) * scale)
            config.height = Int(CGFloat(scDisplay.height) * scale)
            config.showsCursor = false
            config.capturesAudio = false

            let fullCGImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )

            if mode == .fullScreen {
                handleCapturedImage(fullCGImage, screen: targetScreen, runOCRImmediately: false)
                return
            }

            let windowFrames: [CGRect] = content.windows.compactMap { win in
                guard win.isOnScreen,
                      win.frame.width > 40,
                      win.frame.height > 40,
                      win.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier else {
                    return nil
                }
                return win.frame
            }

            presentInteractiveSelector(
                snapshot: fullCGImage,
                screen: targetScreen,
                windowFrames: windowFrames,
                preferWindowSnap: mode == .interactiveWindow,
                ocrOnly: mode == .interactiveOCR
            )
        } catch {
            NSSound.beep()
        }
    }

    private func matchSCDisplay(for screen: NSScreen, in displays: [SCDisplay]) -> SCDisplay? {
        if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID {
            if let exact = displays.first(where: { $0.displayID == number }) {
                return exact
            }
        }
        return displays.first
    }

    private func presentInteractiveSelector(
        snapshot: CGImage,
        screen: NSScreen,
        windowFrames: [CGRect],
        preferWindowSnap: Bool,
        ocrOnly: Bool
    ) {
        closeOverlays()

        let window = InteractiveCaptureOverlayWindow(
            screen: screen,
            snapshot: snapshot,
            windowFrames: windowFrames,
            preferWindowSnap: preferWindowSnap,
            onComplete: { [weak self] cropped in
                self?.closeOverlays()
                if let cropped {
                    self?.handleCapturedImage(cropped, screen: screen, runOCRImmediately: ocrOnly)
                }
            }
        )
        overlayWindows.append(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func closeOverlays() {
        for win in overlayWindows {
            win.orderOut(nil)
        }
        overlayWindows.removeAll()
    }

    private func handleCapturedImage(_ cgImage: CGImage, screen: NSScreen, runOCRImmediately: Bool) {
        let nsImage = NSImage(
            cgImage: cgImage,
            size: NSSize(
                width: CGFloat(cgImage.width) / screen.backingScaleFactor,
                height: CGFloat(cgImage.height) / screen.backingScaleFactor
            )
        )

        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([nsImage])

        if runOCRImmediately {
            Task { @MainActor in
                if let ocr = try? await VisionOCRService.recognizeTextAndCodes(from: cgImage),
                   !ocr.fullText.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ocr.fullText, forType: .string)
                    showQuickAccessCard(cgImage: cgImage, nsImage: nsImage, ocrToast: "已识别 \(ocr.lineCount) 行文本并复制")
                } else {
                    showQuickAccessCard(cgImage: cgImage, nsImage: nsImage, ocrToast: "未检测到可识别文本")
                }
            }
        } else {
            showQuickAccessCard(cgImage: cgImage, nsImage: nsImage, ocrToast: nil)
        }
    }

    private func showQuickAccessCard(cgImage: CGImage, nsImage: NSImage, ocrToast: String?) {
        quickAccessPanel?.close()
        dismissTask?.cancel()

        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let cardSize = NSSize(width: 310, height: 220)
        let cardRect = NSRect(
            x: visible.maxX - cardSize.width - 20,
            y: visible.minY + 20,
            width: cardSize.width,
            height: cardSize.height
        )

        let tempFileURL = writeTempPNG(cgImage: cgImage)

        let panel = LiquidGlassPanel(
            contentRect: cardRect,
            cornerRadius: 20,
            glassStyle: .regular,
            activatesApp: false,
            level: .statusBar
        ) {
            QuickAccessCardView(
                nsImage: nsImage,
                tempFileURL: tempFileURL,
                ocrToast: ocrToast,
                onPin: { [weak self] in
                    PinnedImageManager.shared.pin(image: nsImage)
                    self?.dismissQuickAccess()
                },
                onAnnotate: { [weak self] in
                    AnnotationEditorCoordinator.shared.openEditor(for: cgImage)
                    self?.dismissQuickAccess()
                },
                onOCR: { [weak self] in
                    Task { @MainActor in
                        if let res = try? await VisionOCRService.recognizeTextAndCodes(from: cgImage),
                           !res.fullText.isEmpty {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(res.fullText, forType: .string)
                            self?.showQuickAccessCard(
                                cgImage: cgImage,
                                nsImage: nsImage,
                                ocrToast: "OCR 已复制 (\(res.lineCount) 行)"
                            )
                        }
                    }
                },
                onSave: { [weak self] in
                    self?.saveToConfiguredDirectory(cgImage: cgImage)
                    self?.dismissQuickAccess()
                },
                onOpenInViewer: { [weak self] in
                    if let tempFileURL {
                        ImageViewerCoordinator.shared.openImage(at: tempFileURL)
                    }
                    self?.dismissQuickAccess()
                },
                onClose: { [weak self] in
                    self?.dismissQuickAccess()
                }
            )
        }
        quickAccessPanel = panel
        panel.orderFrontRegardless()

        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled {
                self?.dismissQuickAccess()
            }
        }
    }

    public func dismissQuickAccess() {
        dismissTask?.cancel()
        quickAccessPanel?.close()
        quickAccessPanel = nil
    }

    private func writeTempPNG(cgImage: CGImage) -> URL? {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PrismCapture-\(Int(Date().timeIntervalSince1970)).png")
        try? data.write(to: url, options: .atomic)
        return url
    }

    private func saveToConfiguredDirectory(cgImage: CGImage) {
        let folder = PrismSettings.shared.saveDirectoryURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HH.mm.ss"
        let destination = folder.appendingPathComponent("Prism-\(formatter.string(from: Date())).png")
        try? data.write(to: destination, options: .atomic)
    }
}

// MARK: - Interactive Crosshair + Magnifier + Window Snap Overlay

@MainActor
private final class InteractiveCaptureOverlayWindow: NSWindow {
    private let onComplete: (CGImage?) -> Void

    init(
        screen: NSScreen,
        snapshot: CGImage,
        windowFrames: [CGRect],
        preferWindowSnap: Bool,
        onComplete: @escaping (CGImage?) -> Void
    ) {
        self.onComplete = onComplete
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.level = .screenSaver
        self.hasShadow = false
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = InteractiveCaptureOverlayView(
            snapshot: snapshot,
            screenFrame: screen.frame,
            scaleFactor: screen.backingScaleFactor,
            windowFrames: windowFrames,
            initialWindowSnap: preferWindowSnap,
            onFinish: onComplete
        )
        self.contentView = NSHostingView(rootView: root)
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onComplete(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}

private struct InteractiveCaptureOverlayView: View {
    let snapshot: CGImage
    let screenFrame: CGRect
    let scaleFactor: CGFloat
    let windowFrames: [CGRect]
    @State var initialWindowSnap: Bool
    let onFinish: (CGImage?) -> Void

    @State private var hoverPoint: CGPoint = .zero
    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?
    @State private var sampledHex: String = "#FFFFFF"

    var body: some View {
        GeometryReader { geo in
            let activeSelection = computedSelectionRect(in: geo.size)

            ZStack(alignment: .topLeading) {
                Image(decorative: snapshot, scale: scaleFactor)
                    .resizable()
                    .frame(width: geo.size.width, height: geo.size.height)

                Color.black.opacity(0.32)

                if let rect = activeSelection, rect.width > 2, rect.height > 2 {
                    Image(decorative: snapshot, scale: scaleFactor)
                        .resizable()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .mask(
                            Rectangle()
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                        )

                    Rectangle()
                        .strokeBorder(Color.cyan, lineWidth: 1.5)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)

                    Text("\(Int(rect.width)) × \(Int(rect.height))  |  \(sampledHex)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .prismClearGlassCapsule()
                        .position(x: min(max(rect.midX, 90), geo.size.width - 90), y: max(rect.minY - 20, 24))
                }

                hudHelpBanner
                    .position(x: geo.size.width / 2, y: 34)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let pt) = phase {
                    hoverPoint = pt
                    sampledHex = samplePixelHex(at: pt, viewSize: geo.size)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if dragStart == nil {
                            dragStart = value.startLocation
                        }
                        dragCurrent = value.location
                    }
                    .onEnded { value in
                        let dist = hypot(value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
                        let finalRect: CGRect?
                        if dist < 5, let snapped = snappedWindowRect() {
                            finalRect = snapped
                        } else {
                            finalRect = computedSelectionRect(in: geo.size)
                        }
                        dragStart = nil
                        dragCurrent = nil

                        guard let rect = finalRect, rect.width > 4, rect.height > 4 else {
                            onFinish(nil)
                            return
                        }
                        let pixelRect = CGRect(
                            x: rect.origin.x * scaleFactor,
                            y: rect.origin.y * scaleFactor,
                            width: rect.width * scaleFactor,
                            height: rect.height * scaleFactor
                        ).integral
                        onFinish(snapshot.cropping(to: pixelRect))
                    }
            )
        }
        .ignoresSafeArea()
    }

    private var hudHelpBanner: some View {
        HStack(spacing: 14) {
            Label("拖拽框选区域 / 单击自动吸附窗口", systemImage: "viewfinder")
            Text("色值 \(sampledHex)")
                .font(.system(.caption, design: .monospaced))
            Button("复制色值") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(sampledHex, forType: .string)
                onFinish(nil)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            Button("取消 (Esc)") {
                onFinish(nil)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .prismClearGlassCapsule()
    }

    private func computedSelectionRect(in size: CGSize) -> CGRect? {
        if let s = dragStart, let c = dragCurrent, hypot(c.x - s.x, c.y - s.y) >= 4 {
            return CGRect(
                x: min(s.x, c.x),
                y: min(s.y, c.y),
                width: abs(c.x - s.x),
                height: abs(c.y - s.y)
            )
        }
        if initialWindowSnap {
            return snappedWindowRect()
        }
        return snappedWindowRect()
    }

    private func snappedWindowRect() -> CGRect? {
        for frame in windowFrames {
            let local = CGRect(
                x: frame.origin.x - screenFrame.origin.x,
                y: frame.origin.y - screenFrame.origin.y,
                width: frame.width,
                height: frame.height
            )
            if local.contains(hoverPoint) {
                return local
            }
        }
        return nil
    }

    private func samplePixelHex(at point: CGPoint, viewSize: CGSize) -> String {
        guard viewSize.width > 0, viewSize.height > 0 else { return "#FFFFFF" }
        let px = Int(min(max(point.x * scaleFactor, 0), CGFloat(snapshot.width - 1)))
        let py = Int(min(max(point.y * scaleFactor, 0), CGFloat(snapshot.height - 1)))
        guard let singlePixel = snapshot.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else {
            return "#FFFFFF"
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.draw(singlePixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return String(format: "#%02X%02X%02X", rgba[0], rgba[1], rgba[2])
        }
        return "#FFFFFF"
    }
}

// MARK: - Corner Liquid Glass Quick Access Preview Card

private struct QuickAccessCardView: View {
    let nsImage: NSImage
    let tempFileURL: URL?
    let ocrToast: String?
    let onPin: () -> Void
    let onAnnotate: () -> Void
    let onOCR: () -> Void
    let onSave: () -> Void
    let onOpenInViewer: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label("已复制截图", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                Spacer()
                if let ocrToast {
                    Text(ocrToast)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Image(nsImage: nsImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxHeight: 118)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onTapGesture(count: 2, perform: onAnnotate)
                .draggable(tempFileURL ?? URL(fileURLWithPath: "/"))

            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button("贴图", action: onPin)
                    Button("标注", action: onAnnotate)
                    Button("OCR", action: onOCR)
                    Button("看图", action: onOpenInViewer)
                    Button("保存", action: onSave)
                        .buttonStyle(.glassProminent)
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(12)
    }
}
