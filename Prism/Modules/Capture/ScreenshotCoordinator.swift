import AppKit
import Observation
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

public struct ShelfCaptureItem: Identifiable, Sendable {
    public let id = UUID()
    public let cgImage: CGImage
    public let tempFileURL: URL
    public let capturedAt: Date
    public var toastNote: String?
}

/// 1Capture-Parity Unified Capture Coordinator:
/// - One single shortcut (`⌥A` or Double-Tap Option `⌥⌥`) opens the interactive frozen overlay with
///   live 5x pixel magnifier loupe + HEX/RGB color picker + automatic window snapping.
/// - After selecting an area/window, an attached Liquid Glass Action Bar lets you immediately choose:
///   Annotate/Beautify, Vertical/Horizontal Scrolling Capture, Screen Record (Video/GIF) on that exact area,
///   OCR/QR, One-Click Vision Remove Background, Pin to Screen, Copy, or Save.
/// - Completed captures land on a Multi-Card Drag-and-Drop Shelf for instant dragging into AI tools / Slack / Finder.
@MainActor
@Observable
public final class ScreenshotCoordinator {
    public static let shared = ScreenshotCoordinator()

    public enum CaptureMode: Sendable {
        case interactiveArea
        case interactiveWindow
        case interactiveOCR
        case fullScreen
    }

    public private(set) var shelfItems: [ShelfCaptureItem] = []

    private var overlayWindows: [NSWindow] = []
    private var shelfPanel: LiquidGlassPanel?
    private var dismissTask: Task<Void, Never>?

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
                deliverCapturedImage(fullCGImage, scale: scale, toast: nil)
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
                directOCR: mode == .interactiveOCR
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
        directOCR: Bool
    ) {
        closeOverlays()

        let window = UnifiedCaptureOverlayWindow(
            screen: screen,
            snapshot: snapshot,
            windowFrames: windowFrames,
            preferWindowSnap: preferWindowSnap,
            directOCR: directOCR,
            onAction: { [weak self] outcome in
                self?.closeOverlays()
                self?.handleOverlayOutcome(outcome, screen: screen)
            }
        )
        overlayWindows.append(window)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func handleOverlayOutcome(_ outcome: CaptureOverlayOutcome, screen: NSScreen) {
        let scale = screen.backingScaleFactor
        switch outcome {
        case .cancelled:
            break
        case .copy(let cg):
            deliverCapturedImage(cg, scale: scale, toast: "已复制")
        case .save(let cg):
            saveToConfiguredDirectory(cgImage: cg)
            deliverCapturedImage(cg, scale: scale, toast: "已保存并复制")
        case .annotate(let cg):
            AnnotationEditorCoordinator.shared.openEditor(for: cg)
        case .pin(let cg):
            let ns = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
            PinnedImageManager.shared.pin(image: ns)
        case .ocr(let cg):
            Task { @MainActor in
                if let res = try? await VisionOCRService.recognizeTextAndCodes(from: cg), !res.fullText.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(res.fullText, forType: .string)
                    deliverCapturedImage(cg, scale: scale, toast: "OCR 已复制 \(res.lineCount) 行")
                } else {
                    deliverCapturedImage(cg, scale: scale, toast: "未检测到文字或二维码")
                }
            }
        case .removeBackground(let cg):
            Task { @MainActor in
                if let cutout = try? await CaptureImageProcessor.removeBackground(from: cg) {
                    deliverCapturedImage(cutout, scale: scale, toast: "Vision 抠图已复制")
                } else {
                    deliverCapturedImage(cg, scale: scale, toast: "未检测到前景主体")
                }
            }
        case .scrollingCapture(let screenRect):
            ScrollingCaptureEngine.shared.start(regionInScreenPoints: screenRect, direction: .vertical) { [weak self] stitched in
                if let stitched {
                    self?.deliverCapturedImage(stitched, scale: scale, toast: "长截图拼接完成")
                }
            }
        case .recordRegion(let screenRect, let asGIF):
            let cgCrop = CGRect(
                x: screenRect.origin.x - screen.frame.origin.x,
                y: screen.frame.maxY - screenRect.maxY,
                width: screenRect.width,
                height: screenRect.height
            )
            ScreenRecorderEngine.shared.selectedFormat = asGIF ? .gif : .mp4
            Task { @MainActor in
                await ScreenRecorderEngine.shared.startRecordingWithCountdown(cropRect: cgCrop)
            }
        }
    }

    private func closeOverlays() {
        for win in overlayWindows {
            win.orderOut(nil)
        }
        overlayWindows.removeAll()
    }

    public func deliverCapturedImage(_ cgImage: CGImage, scale: CGFloat = 2.0, toast: String?) {
        let nsImage = NSImage(
            cgImage: cgImage,
            size: NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([nsImage])

        guard let tempURL = writeTempPNG(cgImage: cgImage) else { return }
        let entry = ShelfCaptureItem(cgImage: cgImage, tempFileURL: tempURL, capturedAt: Date(), toastNote: toast)
        shelfItems.insert(entry, at: 0)
        if shelfItems.count > 5 {
            shelfItems = Array(shelfItems.prefix(5))
        }
        presentDragDropShelf()
    }

    public func removeShelfItem(_ id: UUID) {
        shelfItems.removeAll { $0.id == id }
        if shelfItems.isEmpty {
            dismissShelf()
        }
    }

    public func presentDragDropShelf() {
        dismissTask?.cancel()
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cardSize = NSSize(width: 332, height: 244)
        let cardRect = NSRect(
            x: visible.maxX - cardSize.width - 20,
            y: visible.minY + 20,
            width: cardSize.width,
            height: cardSize.height
        )

        if let panel = shelfPanel {
            panel.setFrame(cardRect, display: true)
            panel.orderFrontRegardless()
        } else {
            let panel = LiquidGlassPanel(
                contentRect: cardRect,
                cornerRadius: 20,
                glassStyle: .regular,
                activatesApp: false,
                level: .statusBar
            ) {
                DragDropShelfView(
                    onSave: { [weak self] item in
                        self?.saveToConfiguredDirectory(cgImage: item.cgImage)
                    },
                    onDismiss: { [weak self] in
                        self?.dismissShelf()
                    }
                )
            }
            shelfPanel = panel
            panel.orderFrontRegardless()
        }
    }

    public func dismissShelf() {
        dismissTask?.cancel()
        shelfPanel?.close()
        shelfPanel = nil
    }

    private func writeTempPNG(cgImage: CGImage) -> URL? {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PrismCapture-\(UUID().uuidString.prefix(8)).png")
        try? data.write(to: url, options: .atomic)
        return url
    }

    public func saveToConfiguredDirectory(cgImage: CGImage) {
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

// MARK: - Unified 1Capture Overlay Outcome & Window

private enum CaptureOverlayOutcome {
    case cancelled
    case copy(CGImage)
    case save(CGImage)
    case annotate(CGImage)
    case pin(CGImage)
    case ocr(CGImage)
    case removeBackground(CGImage)
    case scrollingCapture(CGRect)
    case recordRegion(CGRect, Bool)
}

@MainActor
private final class UnifiedCaptureOverlayWindow: NSWindow {
    private let onAction: (CaptureOverlayOutcome) -> Void

    init(
        screen: NSScreen,
        snapshot: CGImage,
        windowFrames: [CGRect],
        preferWindowSnap: Bool,
        directOCR: Bool,
        onAction: @escaping (CaptureOverlayOutcome) -> Void
    ) {
        self.onAction = onAction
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

        let root = UnifiedCaptureOverlayView(
            snapshot: snapshot,
            screenFrame: screen.frame,
            scaleFactor: screen.backingScaleFactor,
            windowFrames: windowFrames,
            preferWindowSnap: preferWindowSnap,
            directOCR: directOCR,
            onOutcome: onAction
        )
        self.contentView = NSHostingView(rootView: root)
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Esc
            onAction(.cancelled)
        } else {
            super.keyDown(with: event)
        }
    }
}

private struct UnifiedCaptureOverlayView: View {
    let snapshot: CGImage
    let screenFrame: CGRect
    let scaleFactor: CGFloat
    let windowFrames: [CGRect]
    let preferWindowSnap: Bool
    let directOCR: Bool
    let onOutcome: (CaptureOverlayOutcome) -> Void

    @State private var hoverPoint: CGPoint = .zero
    @State private var dragStart: CGPoint?
    @State private var dragCurrent: CGPoint?
    @State private var lockedSelection: CGRect?
    @State private var sampledHex: String = "#FFFFFF"
    @State private var sampledRGB: String = "255, 255, 255"
    @State private var magnifierCrop: CGImage?

    var body: some View {
        GeometryReader { geo in
            let activeSelection = lockedSelection ?? liveSelectionRect()

            ZStack(alignment: .topLeading) {
                Image(decorative: snapshot, scale: scaleFactor)
                    .resizable()
                    .frame(width: geo.size.width, height: geo.size.height)

                Color.black.opacity(0.36)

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
                        .strokeBorder(Color.cyan, lineWidth: 1.8)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)

                    // Size & color badge above selection
                    Text("\(Int(rect.width)) × \(Int(rect.height))  ·  \(sampledHex)")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .prismClearGlassCapsule()
                        .position(
                            x: min(max(rect.midX, 110), geo.size.width - 110),
                            y: max(rect.minY - 20, 26)
                        )

                    // 1Capture-style Attached Floating Liquid Glass Action Bar below locked selection
                    if lockedSelection != nil {
                        attachedActionBar(for: rect, canvasSize: geo.size)
                            .position(
                                x: min(max(rect.midX, 340), geo.size.width - 340),
                                y: min(rect.maxY + 34, geo.size.height - 34)
                            )
                    }
                }

                // Live 5x Pixel Magnifier Loupe while selecting
                if lockedSelection == nil {
                    pixelMagnifierLoupe
                        .position(
                            x: hoverPoint.x + 86 < geo.size.width ? hoverPoint.x + 86 : hoverPoint.x - 86,
                            y: hoverPoint.y + 86 < geo.size.height ? hoverPoint.y + 86 : hoverPoint.y - 86
                        )
                        .allowsHitTesting(false)
                }

                topHintCapsule
                    .position(x: geo.size.width / 2, y: 34)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let pt) = phase {
                    hoverPoint = pt
                    updateColorAndMagnifier(at: pt)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        lockedSelection = nil
                        if dragStart == nil { dragStart = value.startLocation }
                        dragCurrent = value.location
                        hoverPoint = value.location
                        updateColorAndMagnifier(at: value.location)
                    }
                    .onEnded { value in
                        let dist = hypot(value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
                        let resolved: CGRect?
                        if dist < 5, let snapped = snappedWindowRect() {
                            resolved = snapped
                        } else {
                            resolved = liveSelectionRect()
                        }
                        dragStart = nil
                        dragCurrent = nil

                        guard let rect = resolved, rect.width > 6, rect.height > 6 else {
                            onOutcome(.cancelled)
                            return
                        }

                        if directOCR, let cropped = cropSnapshot(rect: rect) {
                            onOutcome(.ocr(cropped))
                        } else {
                            lockedSelection = rect
                        }
                    }
            )
        }
        .ignoresSafeArea()
    }

    private var topHintCapsule: some View {
        HStack(spacing: 12) {
            Label("拖拽框选 / 单击吸附窗口 · 选中后可一键标注、长截图、录屏或抠图", systemImage: "viewfinder")
            Button("复制色值 \(sampledHex)") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(sampledHex, forType: .string)
                onOutcome(.cancelled)
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            Button("全屏截图") {
                onOutcome(.copy(snapshot))
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            Button("取消 (Esc)") {
                onOutcome(.cancelled)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .prismClearGlassCapsule()
    }

    private var pixelMagnifierLoupe: some View {
        VStack(spacing: 4) {
            ZStack {
                if let magnifierCrop {
                    Image(decorative: magnifierCrop, scale: 1.0)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.6)).frame(width: 96, height: 96)
                }

                Rectangle()
                    .strokeBorder(Color.cyan, lineWidth: 1.5)
                    .frame(width: 8, height: 8)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.white.opacity(0.5), lineWidth: 1.5)
            )

            VStack(spacing: 1) {
                Text(sampledHex)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                Text("RGB \(sampledRGB)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .prismGlassCard(cornerRadius: 16)
    }

    private func attachedActionBar(for rect: CGRect, canvasSize: CGSize) -> some View {
        let appKitScreenRect = CGRect(
            x: screenFrame.origin.x + rect.origin.x,
            y: screenFrame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )

        return GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    if let cg = cropSnapshot(rect: rect) { onOutcome(.annotate(cg)) }
                } label: {
                    Label("标注美化", systemImage: "pencil.and.outline")
                }

                Button {
                    onOutcome(.scrollingCapture(appKitScreenRect))
                } label: {
                    Label("长截图", systemImage: "scroll.fill")
                }

                Button {
                    onOutcome(.recordRegion(appKitScreenRect, false))
                } label: {
                    Label("录视频", systemImage: "record.circle")
                }

                Button {
                    onOutcome(.recordRegion(appKitScreenRect, true))
                } label: {
                    Label("录 GIF", systemImage: "photo.stack")
                }

                Button {
                    if let cg = cropSnapshot(rect: rect) { onOutcome(.ocr(cg)) }
                } label: {
                    Label("OCR", systemImage: "text.viewfinder")
                }

                Button {
                    if let cg = cropSnapshot(rect: rect) { onOutcome(.removeBackground(cg)) }
                } label: {
                    Label("抠图", systemImage: "person.and.background.dotted")
                }

                Button {
                    if let cg = cropSnapshot(rect: rect) { onOutcome(.pin(cg)) }
                } label: {
                    Label("贴图", systemImage: "pin.fill")
                }

                Button {
                    if let cg = cropSnapshot(rect: rect) { onOutcome(.save(cg)) }
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .help("保存 PNG")

                Button {
                    if let cg = cropSnapshot(rect: rect) { onOutcome(.copy(cg)) }
                } label: {
                    Label("复制", systemImage: "checkmark")
                }
                .buttonStyle(.glassProminent)

                Button {
                    onOutcome(.cancelled)
                } label: {
                    Image(systemName: "xmark")
                }
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
    }

    private func liveSelectionRect() -> CGRect? {
        if let s = dragStart, let c = dragCurrent, hypot(c.x - s.x, c.y - s.y) >= 4 {
            return CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(c.x - s.x), height: abs(c.y - s.y))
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

    private func cropSnapshot(rect: CGRect) -> CGImage? {
        let pixelRect = CGRect(
            x: rect.origin.x * scaleFactor,
            y: rect.origin.y * scaleFactor,
            width: rect.width * scaleFactor,
            height: rect.height * scaleFactor
        ).integral
        return snapshot.cropping(to: pixelRect)
    }

    private func updateColorAndMagnifier(at point: CGPoint) {
        let px = Int(min(max(point.x * scaleFactor, 0), CGFloat(snapshot.width - 1)))
        let py = Int(min(max(point.y * scaleFactor, 0), CGFloat(snapshot.height - 1)))

        let patchRadius = 11
        let patchRect = CGRect(
            x: max(px - patchRadius, 0),
            y: max(py - patchRadius, 0),
            width: min(patchRadius * 2 + 1, snapshot.width - max(px - patchRadius, 0)),
            height: min(patchRadius * 2 + 1, snapshot.height - max(py - patchRadius, 0))
        )
        magnifierCrop = snapshot.cropping(to: patchRect)

        guard let singlePixel = snapshot.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else { return }
        var rgba = [UInt8](repeating: 0, count: 4)
        if let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.draw(singlePixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            sampledHex = String(format: "#%02X%02X%02X", rgba[0], rgba[1], rgba[2])
            sampledRGB = "\(rgba[0]), \(rgba[1]), \(rgba[2])"
        }
    }
}

// MARK: - 1Capture-Style Multi-Card Drag & Drop Shelf (AI Workflow Ready)

private struct DragDropShelfView: View {
    private let coordinator = ScreenshotCoordinator.shared
    let onSave: (ShelfCaptureItem) -> Void
    let onDismiss: () -> Void

    @State private var activeIndex: Int = 0

    private var currentItem: ShelfCaptureItem? {
        guard !coordinator.shelfItems.isEmpty else { return nil }
        let clamped = min(max(activeIndex, 0), coordinator.shelfItems.count - 1)
        return coordinator.shelfItems[clamped]
    }

    var body: some View {
        VStack(spacing: 10) {
            if let item = currentItem {
                let nsImage = NSImage(
                    cgImage: item.cgImage,
                    size: NSSize(width: item.cgImage.width, height: item.cgImage.height)
                )

                HStack(spacing: 6) {
                    Label(item.toastNote ?? "拖入 AI 工具 / 聊天窗即可发送", systemImage: "hand.draw.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.cyan)
                        .lineLimit(1)
                    Spacer()

                    if coordinator.shelfItems.count > 1 {
                        Text("\(min(activeIndex, coordinator.shelfItems.count - 1) + 1)/\(coordinator.shelfItems.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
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

                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Button("标注") {
                            AnnotationEditorCoordinator.shared.openEditor(for: item.cgImage)
                        }
                        Button("贴图") {
                            PinnedImageManager.shared.pin(image: nsImage)
                        }
                        Button("OCR") {
                            Task { @MainActor in
                                if let res = try? await VisionOCRService.recognizeTextAndCodes(from: item.cgImage),
                                   !res.fullText.isEmpty {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(res.fullText, forType: .string)
                                }
                            }
                        }
                        Button("看图") {
                            ImageViewerCoordinator.shared.openImage(at: item.tempFileURL)
                        }
                        Button("保存") {
                            onSave(item)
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
}
