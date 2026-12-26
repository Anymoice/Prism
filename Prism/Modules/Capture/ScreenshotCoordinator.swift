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
            PermissionsCenter.shared.presentScreenCaptureTroubleshooter(error: error)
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

private enum InlineCaptureTool: String, CaseIterable, Identifiable {
    case none = "移动选区"
    case arrow = "箭头"
    case rectangle = "矩形"
    case ellipse = "椭圆"
    case pen = "画笔"
    case mosaic = "马赛克"
    case stepBadge = "序号"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .none: return "arrow.up.and.down.and.arrow.left.and.right"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .pen: return "pencil.tip"
        case .mosaic: return "checkerboard.rectangle"
        case .stepBadge: return "1.circle.fill"
        }
    }
}

private struct InlineAnnotationStroke: Identifiable {
    let id = UUID()
    let tool: InlineCaptureTool
    var start: CGPoint // normalized 0...1 relative to lockedSelection
    var end: CGPoint
    var points: [CGPoint]
    let color: NSColor
    let lineWidth: CGFloat
    let stepNumber: Int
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
    @State private var movingInitialRect: CGRect?
    @State private var sampledHex: String = "#FFFFFF"
    @State private var sampledRGB: String = "255, 255, 255"
    @State private var magnifierCrop: CGImage?

    // Inline on-selection annotation state
    @State private var inlineTool: InlineCaptureTool = .none
    @State private var inlineColor: NSColor = .systemRed
    @State private var inlineStrokes: [InlineAnnotationStroke] = []
    @State private var activeInlineStroke: InlineAnnotationStroke?
    @State private var inlineStepCounter: Int = 1
    @State private var isRedacting: Bool = false
    @State private var inlineStatusHint: String?

    private let quickColors: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .white]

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

                    // Inline vector/mosaic annotations drawn directly over the selection
                    if lockedSelection != nil && (!inlineStrokes.isEmpty || activeInlineStroke != nil) {
                        Canvas { ctx, size in
                            let all = inlineStrokes + (activeInlineStroke.map { [$0] } ?? [])
                            for s in all {
                                drawInlineStroke(s, in: &ctx, size: size)
                            }
                        }
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                    }

                    Rectangle()
                        .strokeBorder(Color.cyan, lineWidth: 1.8)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)

                    // Corner indicator dots when selection is locked
                    if lockedSelection != nil {
                        ForEach(0..<4, id: \.self) { corner in
                            let cx = (corner == 0 || corner == 2) ? rect.minX : rect.maxX
                            let cy = (corner == 0 || corner == 1) ? rect.minY : rect.maxY
                            Circle()
                                .fill(Color.white)
                                .overlay(Circle().stroke(Color.cyan, lineWidth: 1.5))
                                .frame(width: 8, height: 8)
                                .position(x: cx, y: cy)
                                .allowsHitTesting(false)
                        }
                    }

                    // Size & color badge above selection
                    HStack(spacing: 8) {
                        Text("\(Int(rect.width)) × \(Int(rect.height))  ·  \(sampledHex)")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        if let inlineStatusHint {
                            Text(inlineStatusHint)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.cyan)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .prismClearGlassCapsule()
                    .position(
                        x: min(max(rect.midX, 150), geo.size.width - 150),
                        y: max(rect.minY - 22, 28)
                    )

                    // Attached Floating Liquid Glass Action Bar + Inline Annotation Strip below locked selection
                    if lockedSelection != nil {
                        attachedActionBar(for: rect, canvasSize: geo.size)
                            .position(
                                x: min(max(rect.midX, 380), geo.size.width - 380),
                                y: min(rect.maxY + 52, geo.size.height - 56)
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
                        if let locked = lockedSelection {
                            if inlineTool != .none {
                                // Inline annotate directly inside lockedSelection
                                let normStart = normalizeToRect(value.startLocation, rect: locked)
                                let normEnd = normalizeToRect(value.location, rect: locked)
                                if activeInlineStroke == nil {
                                    activeInlineStroke = InlineAnnotationStroke(
                                        tool: inlineTool,
                                        start: normStart,
                                        end: normEnd,
                                        points: [normStart, normEnd],
                                        color: inlineColor,
                                        lineWidth: 3.5,
                                        stepNumber: inlineStepCounter
                                    )
                                } else {
                                    activeInlineStroke?.end = normEnd
                                    if inlineTool == .pen {
                                        activeInlineStroke?.points.append(normEnd)
                                    }
                                }
                                return
                            } else if locked.contains(value.startLocation) || movingInitialRect != nil {
                                // Drag to reposition the locked selection
                                let base = movingInitialRect ?? locked
                                movingInitialRect = base
                                let dx = value.location.x - value.startLocation.x
                                let dy = value.location.y - value.startLocation.y
                                let newX = min(max(base.origin.x + dx, 0), geo.size.width - base.width)
                                let newY = min(max(base.origin.y + dy, 0), geo.size.height - base.height)
                                lockedSelection = CGRect(x: newX, y: newY, width: base.width, height: base.height)
                                return
                            } else {
                                // Dragging outside starts a fresh selection
                                lockedSelection = nil
                                inlineStrokes.removeAll()
                                inlineStepCounter = 1
                            }
                        }

                        if dragStart == nil { dragStart = value.startLocation }
                        dragCurrent = value.location
                        hoverPoint = value.location
                        updateColorAndMagnifier(at: value.location)
                    }
                    .onEnded { value in
                        if movingInitialRect != nil {
                            movingInitialRect = nil
                            return
                        }
                        if let finalized = activeInlineStroke {
                            inlineStrokes.append(finalized)
                            if finalized.tool == .stepBadge {
                                inlineStepCounter += 1
                            }
                            activeInlineStroke = nil
                            return
                        }
                        if lockedSelection != nil { return }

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

    private func normalizeToRect(_ pt: CGPoint, rect: CGRect) -> CGPoint {
        guard rect.width > 0, rect.height > 0 else { return .zero }
        return CGPoint(
            x: min(max((pt.x - rect.minX) / rect.width, 0), 1),
            y: min(max((pt.y - rect.minY) / rect.height, 0), 1)
        )
    }

    private func drawInlineStroke(_ item: InlineAnnotationStroke, in ctx: inout GraphicsContext, size: CGSize) {
        let p1 = CGPoint(x: item.start.x * size.width, y: item.start.y * size.height)
        let p2 = CGPoint(x: item.end.x * size.width, y: item.end.y * size.height)
        let rect = CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
        let color = Color(nsColor: item.color)

        switch item.tool {
        case .none:
            break
        case .rectangle:
            ctx.stroke(Path(roundedRect: rect, cornerRadius: 4), with: .color(color), lineWidth: item.lineWidth)
        case .ellipse:
            ctx.stroke(Path(ellipseIn: rect), with: .color(color), lineWidth: item.lineWidth)
        case .arrow:
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            let angle = atan2(p2.y - p1.y, p2.x - p1.x)
            let head: CGFloat = 14
            path.move(to: p2)
            path.addLine(to: CGPoint(x: p2.x - head * cos(angle - .pi / 6), y: p2.y - head * sin(angle - .pi / 6)))
            path.move(to: p2)
            path.addLine(to: CGPoint(x: p2.x - head * cos(angle + .pi / 6), y: p2.y - head * sin(angle + .pi / 6)))
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: item.lineWidth, lineCap: .round))
        case .pen:
            guard item.points.count >= 2 else { return }
            var path = Path()
            path.move(to: CGPoint(x: item.points[0].x * size.width, y: item.points[0].y * size.height))
            for pt in item.points.dropFirst() {
                path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: item.lineWidth, lineCap: .round, lineJoin: .round))
        case .mosaic:
            let block: CGFloat = 8
            var y = rect.minY
            var row = 0
            while y < rect.maxY {
                var x = rect.minX
                var col = 0
                while x < rect.maxX {
                    let cell = CGRect(x: x, y: y, width: min(block, rect.maxX - x), height: min(block, rect.maxY - y))
                    let shade = ((row + col) % 2 == 0) ? 0.22 : 0.42
                    ctx.fill(Path(cell), with: .color(Color(white: shade).opacity(0.92)))
                    x += block
                    col += 1
                }
                y += block
                row += 1
            }
        case .stepBadge:
            let badgeRect = CGRect(x: p2.x - 13, y: p2.y - 13, width: 26, height: 26)
            ctx.fill(Path(ellipseIn: badgeRect), with: .color(color))
            ctx.draw(Text("\(item.stepNumber)").font(.system(size: 12.5, weight: .bold)).foregroundStyle(.white), at: p2)
        }
    }

    private var topHintCapsule: some View {
        HStack(spacing: 12) {
            Label("拖拽框选 / 单击吸附窗口 · 选中后可直接即时标注、自动打码、长截图或录屏", systemImage: "viewfinder")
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

        return VStack(spacing: 6) {
            // Row 1: Inline On-Selection Annotation Strip
            GlassEffectContainer(spacing: 5) {
                HStack(spacing: 5) {
                    ForEach(InlineCaptureTool.allCases) { tool in
                        Button {
                            inlineTool = tool
                        } label: {
                            Image(systemName: tool.icon)
                                .frame(width: 20, height: 18)
                        }
                        .buttonStyle(.glass)
                        .tint(inlineTool == tool ? .accentColor : nil)
                        .help(tool.rawValue)
                    }

                    Divider().frame(height: 14)

                    HStack(spacing: 4) {
                        ForEach(quickColors, id: \.self) { nsColor in
                            Button {
                                inlineColor = nsColor
                            } label: {
                                Circle()
                                    .fill(Color(nsColor: nsColor))
                                    .frame(width: 13, height: 13)
                                    .overlay(
                                        Circle().stroke(Color.white, lineWidth: inlineColor == nsColor ? 2 : 0.6)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 4)

                    Button {
                        runInlineAutoRedact(rect: rect)
                    } label: {
                        Label(isRedacting ? "识别中..." : "自动打码", systemImage: "shield.lefthalf.filled")
                    }
                    .buttonStyle(.glass)
                    .disabled(isRedacting)
                    .help("Vision OCR 自动识别手机号/邮箱/API Key 并打码")

                    Button {
                        _ = inlineStrokes.popLast()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.glass)
                    .disabled(inlineStrokes.isEmpty)
                    .help("撤销上一笔即时标注")
                }
                .controlSize(.small)
            }

            // Row 2: Main 1Capture Action Bar
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        if let cg = renderFinalSelection(rect: rect) { onOutcome(.annotate(cg)) }
                    } label: {
                        Label("美化工作台", systemImage: "sparkles.rectangle.stack")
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
                        if let cg = renderFinalSelection(rect: rect) { onOutcome(.ocr(cg)) }
                    } label: {
                        Label("OCR", systemImage: "text.viewfinder")
                    }

                    Button {
                        if let cg = renderFinalSelection(rect: rect) { onOutcome(.removeBackground(cg)) }
                    } label: {
                        Label("抠图", systemImage: "person.and.background.dotted")
                    }

                    Button {
                        if let cg = renderFinalSelection(rect: rect) { onOutcome(.pin(cg)) }
                    } label: {
                        Label("贴图", systemImage: "pin.fill")
                    }

                    Button {
                        if let cg = renderFinalSelection(rect: rect) { onOutcome(.save(cg)) }
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .help("保存 PNG")

                    Button {
                        if let cg = renderFinalSelection(rect: rect) { onOutcome(.copy(cg)) }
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
    }

    private func runInlineAutoRedact(rect: CGRect) {
        guard let cropped = cropSnapshot(rect: rect) else { return }
        isRedacting = true
        Task { @MainActor in
            let matches = await SensitiveInfoRedactor.detectSensitiveBoxes(in: cropped)
            isRedacting = false
            if matches.isEmpty {
                inlineStatusHint = "未发现敏感信息"
            } else {
                for m in matches {
                    let r = m.normalizedTopLeftRect
                    inlineStrokes.append(
                        InlineAnnotationStroke(
                            tool: .mosaic,
                            start: CGPoint(x: r.minX, y: r.minY),
                            end: CGPoint(x: r.maxX, y: r.maxY),
                            points: [],
                            color: .black,
                            lineWidth: 1,
                            stepNumber: 0
                        )
                    )
                }
                inlineStatusHint = "已自动打码 \(matches.count) 处敏感信息"
            }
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

    private func renderFinalSelection(rect: CGRect) -> CGImage? {
        guard let base = cropSnapshot(rect: rect) else { return nil }
        guard !inlineStrokes.isEmpty else { return base }

        let w = base.width
        let h = base.height
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return base
        }

        ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Flip to top-left coordinates to match SwiftUI Canvas
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)

        let cw = CGFloat(w)
        let ch = CGFloat(h)
        for item in inlineStrokes {
            let p1 = CGPoint(x: item.start.x * cw, y: item.start.y * ch)
            let p2 = CGPoint(x: item.end.x * cw, y: item.end.y * ch)
            let r = CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
            let lw = item.lineWidth * scaleFactor

            ctx.setStrokeColor(item.color.cgColor)
            ctx.setFillColor(item.color.cgColor)
            ctx.setLineWidth(lw)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            switch item.tool {
            case .none:
                break
            case .rectangle:
                ctx.stroke(r)
            case .ellipse:
                ctx.strokeEllipse(in: r)
            case .arrow:
                ctx.move(to: p1)
                ctx.addLine(to: p2)
                let angle = atan2(p2.y - p1.y, p2.x - p1.x)
                let head: CGFloat = 14 * scaleFactor
                ctx.move(to: p2)
                ctx.addLine(to: CGPoint(x: p2.x - head * cos(angle - .pi / 6), y: p2.y - head * sin(angle - .pi / 6)))
                ctx.move(to: p2)
                ctx.addLine(to: CGPoint(x: p2.x - head * cos(angle + .pi / 6), y: p2.y - head * sin(angle + .pi / 6)))
                ctx.strokePath()
            case .pen:
                if item.points.count >= 2 {
                    ctx.move(to: CGPoint(x: item.points[0].x * cw, y: item.points[0].y * ch))
                    for pt in item.points.dropFirst() {
                        ctx.addLine(to: CGPoint(x: pt.x * cw, y: pt.y * ch))
                    }
                    ctx.strokePath()
                }
            case .mosaic:
                let block: CGFloat = max(8 * scaleFactor, 8)
                var y = r.minY
                var row = 0
                while y < r.maxY {
                    var x = r.minX
                    var col = 0
                    while x < r.maxX {
                        let cell = CGRect(x: x, y: y, width: min(block, r.maxX - x), height: min(block, r.maxY - y))
                        let shade: CGFloat = ((row + col) % 2 == 0) ? 0.22 : 0.42
                        ctx.setFillColor(CGColor(gray: shade, alpha: 0.94))
                        ctx.fill(cell)
                        x += block
                        col += 1
                    }
                    y += block
                    row += 1
                }
            case .stepBadge:
                let rad: CGFloat = 13 * scaleFactor
                ctx.fillEllipse(in: CGRect(x: p2.x - rad, y: p2.y - rad, width: rad * 2, height: rad * 2))
            }
        }

        return ctx.makeImage() ?? base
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
