import AppKit
import AudioToolbox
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
/// - Single shortcut (`⌥A` or Double-Tap Option `⌥⌥`) opens the frozen interactive overlay with
///   5x pixel magnifier loupe, HEX/RGB picker, automatic window snapping, 8-handle resize,
///   arrow-key precision nudge, last-area recapture, and complete 15-tool inline annotation
///   with 1Capture's Two-Tier Liquid Glass Toolbar + full Right-Click Context Menus!
@MainActor
@Observable
public final class ScreenshotCoordinator {
    public static let shared = ScreenshotCoordinator()

    public enum CaptureMode: Sendable {
        case interactiveArea
        case interactiveWindow
        case interactiveOCR
        case lastArea
        case fullScreen
    }

    public private(set) var shelfItems: [ShelfCaptureItem] = []
    public private(set) var lastCapturedRect: CGRect?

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
        // Hide drag-and-drop shelf while taking screenshots (1Capture behavior)
        let hadShelfVisible = shelfPanel?.isVisible == true
        shelfPanel?.orderOut(nil)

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
                playShutterSound()
                deliverCapturedImage(fullCGImage, scale: scale, toast: "全屏截图已复制")
                return
            }

            if mode == .lastArea, let lastRect = lastCapturedRect {
                let pixelRect = CGRect(
                    x: lastRect.origin.x * scale,
                    y: lastRect.origin.y * scale,
                    width: lastRect.width * scale,
                    height: lastRect.height * scale
                ).integral
                if let cropped = fullCGImage.cropping(to: pixelRect) {
                    playShutterSound()
                    deliverCapturedImage(cropped, scale: scale, toast: "已重截上次选区")
                    return
                }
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
                directOCR: mode == .interactiveOCR,
                initialSelection: (mode == .lastArea) ? lastCapturedRect : nil
            )
        } catch {
            if hadShelfVisible { shelfPanel?.orderFrontRegardless() }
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
        directOCR: Bool,
        initialSelection: CGRect?
    ) {
        closeOverlays()

        let window = UnifiedCaptureOverlayWindow(
            screen: screen,
            snapshot: snapshot,
            windowFrames: windowFrames,
            preferWindowSnap: preferWindowSnap,
            directOCR: directOCR,
            initialSelection: initialSelection,
            lastCapturedRect: lastCapturedRect,
            onAction: { [weak self] outcome in
                switch outcome {
                case .copyAndRetain(let cg):
                    self?.copyOnlyImage(cg, scale: screen.backingScaleFactor)
                default:
                    self?.closeOverlays()
                    self?.handleOverlayOutcome(outcome, screen: screen)
                }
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
        case .copyAndRetain(let cg):
            copyOnlyImage(cg, scale: scale)
        case .copy(let cg, let rect):
            if let rect { lastCapturedRect = rect }
            playShutterSound()
            deliverCapturedImage(cg, scale: scale, toast: "已复制到剪贴板")
        case .save(let cg, let format, let rect):
            if let rect { lastCapturedRect = rect }
            playShutterSound()
            saveToConfiguredDirectory(cgImage: cg, format: format)
            deliverCapturedImage(cg, scale: scale, toast: "已保存 \(format.rawValue) 并复制")
        case .annotate(let cg, let rect):
            if let rect { lastCapturedRect = rect }
            AnnotationEditorCoordinator.shared.openEditor(for: cg)
        case .pin(let cg, let rect):
            if let rect { lastCapturedRect = rect }
            let ns = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
            PinnedImageManager.shared.pin(image: ns)
        case .ocr(let cg, let rect):
            if let rect { lastCapturedRect = rect }
            Task { @MainActor in
                if let res = try? await VisionOCRService.recognizeTextAndCodes(from: cg), !res.fullText.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(res.fullText, forType: .string)
                    if let firstCode = res.payloads.first, let url = URL(string: firstCode), url.scheme?.hasPrefix("http") == true {
                        NSWorkspace.shared.open(url)
                        deliverCapturedImage(cg, scale: scale, toast: "已识别二维码并打开链接")
                    } else {
                        deliverCapturedImage(cg, scale: scale, toast: "OCR 已复制 \(res.lineCount) 行")
                    }
                } else {
                    deliverCapturedImage(cg, scale: scale, toast: "未检测到文字或二维码")
                }
            }
        case .removeBackground(let cg, let rect):
            if let rect { lastCapturedRect = rect }
            Task { @MainActor in
                if let cutout = try? await CaptureImageProcessor.removeBackground(from: cg) {
                    playShutterSound()
                    deliverCapturedImage(cutout, scale: scale, toast: "Vision 抠图已复制")
                } else {
                    deliverCapturedImage(cg, scale: scale, toast: "未检测到前景主体")
                }
            }
        case .scrollingCapture(let screenRect, let direction):
            ScrollingCaptureEngine.shared.start(regionInScreenPoints: screenRect, direction: direction) { [weak self] stitched in
                if let stitched {
                    self?.playShutterSound()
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
        case .share(let cg, let rect):
            if let rect { lastCapturedRect = rect }
            deliverCapturedImage(cg, scale: scale, toast: "准备分享...")
            if let first = shelfItems.first, let contentView = shelfPanel?.contentView {
                let picker = NSSharingServicePicker(items: [first.tempFileURL])
                picker.show(relativeTo: contentView.bounds, of: contentView, preferredEdge: .minY)
            }
        }
    }

    private func copyOnlyImage(_ cgImage: CGImage, scale: CGFloat) {
        let nsImage = NSImage(
            cgImage: cgImage,
            size: NSSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([nsImage])
        playShutterSound()
    }

    private func playShutterSound() {
        NSSound(named: "Pop")?.play()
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
        if shelfItems.count > 8 {
            shelfItems = Array(shelfItems.prefix(8))
        }
        presentDragDropShelf()
    }

    public func removeShelfItem(_ id: UUID) {
        shelfItems.removeAll { $0.id == id }
        if shelfItems.isEmpty {
            dismissShelf()
        }
    }

    public func clearAllShelfItems() {
        shelfItems.removeAll()
        dismissShelf()
    }

    public func presentDragDropShelf() {
        dismissTask?.cancel()
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cardSize = NSSize(width: 344, height: 256)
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
                    onSave: { [weak self] item, format in
                        self?.saveToConfiguredDirectory(cgImage: item.cgImage, format: format)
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
        guard let data = CaptureInlineRenderer.encode(cgImage, format: .png) else { return nil }
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PrismCapture-\(UUID().uuidString.prefix(8)).png")
        try? data.write(to: url, options: .atomic)
        return url
    }

    public func saveToConfiguredDirectory(cgImage: CGImage, format: CaptureExportFormat = .png) {
        let folder = PrismSettings.shared.saveDirectoryURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let data = CaptureInlineRenderer.encode(cgImage, format: format) else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HH.mm.ss"
        let destination = folder.appendingPathComponent("Prism-\(formatter.string(from: Date())).\(format.fileExtension)")
        try? data.write(to: destination, options: .atomic)
    }
}

// MARK: - Unified 1Capture Overlay Outcome & Window

private enum CaptureOverlayOutcome {
    case cancelled
    case copyAndRetain(CGImage)
    case copy(CGImage, CGRect?)
    case save(CGImage, CaptureExportFormat, CGRect?)
    case annotate(CGImage, CGRect?)
    case pin(CGImage, CGRect?)
    case ocr(CGImage, CGRect?)
    case removeBackground(CGImage, CGRect?)
    case scrollingCapture(CGRect, ScrollingCaptureEngine.ScrollDirection)
    case recordRegion(CGRect, Bool)
    case share(CGImage, CGRect?)
}

/// Shared observable controller bridging keyboard events + native right-click NSMenu inside `UnifiedCaptureOverlayWindow`.
@MainActor
@Observable
private final class CaptureOverlayController {
    let snapshot: CGImage
    let screenFrame: CGRect
    let scaleFactor: CGFloat
    let windowFrames: [CGRect]
    let preferWindowSnap: Bool
    let directOCR: Bool
    let lastCapturedRect: CGRect?
    let onOutcome: (CaptureOverlayOutcome) -> Void

    var hoverPoint: CGPoint = .zero
    var dragStart: CGPoint?
    var dragCurrent: CGPoint?
    var lockedSelection: CGRect?
    var sampledHex: String = "#FFFFFF"
    var sampledRGB: String = "255, 255, 255"
    var magnifierCrop: CGImage?
    var aspectPreset: CaptureAspectRatioPreset = .free
    var showShortcutTips: Bool = true

    // 1Capture Full 15-Tool Inline State
    var activeTool: CaptureInlineTool = .select
    var strokeColor: NSColor = .systemRed
    var lineWidth: CGFloat = 3.5
    var shapeStyle: CaptureShapeStyle = .solid
    var mosaicStyle: CaptureMosaicStyle = .pixel
    var arrowStyle: CaptureArrowStyle = .standard
    var pendingText: String = "这里需要修改"
    var selectedSticker: String = "👍"

    var elements: [CaptureInlineElement] = []
    var redoStack: [CaptureInlineElement] = []
    var activeDraft: CaptureInlineElement?
    var selectedElementID: UUID?
    var nextStepNumber: Int = 1
    var isRedacting: Bool = false
    var statusHint: String?

    init(
        snapshot: CGImage,
        screenFrame: CGRect,
        scaleFactor: CGFloat,
        windowFrames: [CGRect],
        preferWindowSnap: Bool,
        directOCR: Bool,
        initialSelection: CGRect?,
        lastCapturedRect: CGRect?,
        onOutcome: @escaping (CaptureOverlayOutcome) -> Void
    ) {
        self.snapshot = snapshot
        self.screenFrame = screenFrame
        self.scaleFactor = scaleFactor
        self.windowFrames = windowFrames
        self.preferWindowSnap = preferWindowSnap
        self.directOCR = directOCR
        self.lockedSelection = initialSelection
        self.lastCapturedRect = lastCapturedRect
        self.onOutcome = onOutcome
    }

    func selectFullScreen() {
        lockedSelection = CGRect(origin: .zero, size: screenFrame.size)
        statusHint = "已选中全屏"
    }

    func restoreLastSelection() {
        if let last = lastCapturedRect {
            lockedSelection = last
            statusHint = "已恢复上次选区"
        }
    }

    func applyAspectRatio(_ preset: CaptureAspectRatioPreset) {
        aspectPreset = preset
        guard let ratio = preset.ratio, var rect = lockedSelection else { return }
        let newH = min(rect.width / ratio, screenFrame.height - rect.minY)
        let newW = newH * ratio
        rect.size = CGSize(width: max(newW, 24), height: max(newH, 24))
        lockedSelection = rect
    }

    func nudgeSelection(dx: CGFloat, dy: CGFloat, resize: Bool) {
        guard var rect = lockedSelection else { return }
        if resize {
            rect.size.width = min(max(rect.width + dx, 16), screenFrame.width - rect.minX)
            rect.size.height = min(max(rect.height + dy, 16), screenFrame.height - rect.minY)
        } else {
            rect.origin.x = min(max(rect.origin.x + dx, 0), screenFrame.width - rect.width)
            rect.origin.y = min(max(rect.origin.y + dy, 0), screenFrame.height - rect.height)
        }
        lockedSelection = rect
    }

    func undo() {
        if let last = elements.popLast() {
            redoStack.append(last)
            if selectedElementID == last.id { selectedElementID = nil }
        }
    }

    func redo() {
        if let restored = redoStack.popLast() {
            elements.append(restored)
        }
    }

    func deleteSelectedElement() {
        guard let id = selectedElementID else { return }
        elements.removeAll { $0.id == id }
        selectedElementID = nil
        statusHint = "已删除选中标注"
    }

    func duplicateSelectedElement() {
        guard let id = selectedElementID,
              let item = elements.first(where: { $0.id == id }) else { return }
        let dup = item.shifted(dx: 0.03, dy: 0.03, newID: true)
        elements.append(dup)
        selectedElementID = dup.id
        statusHint = "已复制标注对象"
    }

    func cropSnapshot(rect: CGRect) -> CGImage? {
        let pixelRect = CGRect(
            x: rect.origin.x * scaleFactor,
            y: rect.origin.y * scaleFactor,
            width: rect.width * scaleFactor,
            height: rect.height * scaleFactor
        ).integral
        return snapshot.cropping(to: pixelRect)
    }

    func renderFinalSelection() -> (CGImage, CGRect)? {
        let targetRect = lockedSelection ?? CGRect(origin: .zero, size: screenFrame.size)
        guard let base = cropSnapshot(rect: targetRect) else { return nil }
        let finalCG = CaptureInlineRenderer.renderFinalCGImage(
            base: base,
            elements: elements,
            scaleFactor: scaleFactor
        )
        return (finalCG, targetRect)
    }

    func appKitScreenRect(for rect: CGRect) -> CGRect {
        CGRect(
            x: screenFrame.origin.x + rect.origin.x,
            y: screenFrame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    func runAutoRedact() {
        guard let rect = lockedSelection, let cropped = cropSnapshot(rect: rect) else { return }
        isRedacting = true
        statusHint = "Vision OCR 正在扫描敏感信息..."
        Task { @MainActor in
            let matches = await SensitiveInfoRedactor.detectSensitiveBoxes(in: cropped)
            isRedacting = false
            if matches.isEmpty {
                statusHint = "未发现敏感信息"
            } else {
                for m in matches {
                    let r = m.normalizedTopLeftRect
                    elements.append(
                        CaptureInlineElement(
                            tool: .mosaic,
                            start: CGPoint(x: r.minX, y: r.minY),
                            end: CGPoint(x: r.maxX, y: r.maxY),
                            color: .black,
                            lineWidth: 1,
                            mosaicStyle: mosaicStyle
                        )
                    )
                }
                redoStack.removeAll()
                statusHint = "已自动打码 \(matches.count) 处敏感信息"
            }
        }
    }

    func copyAndRetain() {
        if let (cg, _) = renderFinalSelection() {
            onOutcome(.copyAndRetain(cg))
            statusHint = "已复制到剪贴板（保留当前编辑状态）"
        }
    }

    func commitCopy() {
        if let (cg, rect) = renderFinalSelection() {
            onOutcome(.copy(cg, rect))
        }
    }

    func commitSave(format: CaptureExportFormat = .png) {
        if let (cg, rect) = renderFinalSelection() {
            onOutcome(.save(cg, format, rect))
        }
    }

    func commitPin() {
        if let (cg, rect) = renderFinalSelection() {
            onOutcome(.pin(cg, rect))
        }
    }

    func commitOCR() {
        if let (cg, rect) = renderFinalSelection() {
            onOutcome(.ocr(cg, rect))
        }
    }

    func commitRemoveBackground() {
        if let (cg, rect) = renderFinalSelection() {
            onOutcome(.removeBackground(cg, rect))
        }
    }

    func commitOpenStudio() {
        if let (cg, rect) = renderFinalSelection() {
            onOutcome(.annotate(cg, rect))
        }
    }

    func commitShare() {
        if let (cg, rect) = renderFinalSelection() {
            onOutcome(.share(cg, rect))
        }
    }

    func commitScroll(direction: ScrollingCaptureEngine.ScrollDirection) {
        let rect = lockedSelection ?? CGRect(origin: .zero, size: screenFrame.size)
        onOutcome(.scrollingCapture(appKitScreenRect(for: rect), direction))
    }

    func commitRecord(asGIF: Bool) {
        let rect = lockedSelection ?? CGRect(origin: .zero, size: screenFrame.size)
        onOutcome(.recordRegion(appKitScreenRect(for: rect), asGIF))
    }
}

@MainActor
private final class UnifiedCaptureOverlayWindow: NSWindow {
    private let controller: CaptureOverlayController

    init(
        screen: NSScreen,
        snapshot: CGImage,
        windowFrames: [CGRect],
        preferWindowSnap: Bool,
        directOCR: Bool,
        initialSelection: CGRect?,
        lastCapturedRect: CGRect?,
        onAction: @escaping (CaptureOverlayOutcome) -> Void
    ) {
        self.controller = CaptureOverlayController(
            snapshot: snapshot,
            screenFrame: screen.frame,
            scaleFactor: screen.backingScaleFactor,
            windowFrames: windowFrames,
            preferWindowSnap: preferWindowSnap,
            directOCR: directOCR,
            initialSelection: initialSelection,
            lastCapturedRect: lastCapturedRect,
            onOutcome: onAction
        )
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

        let root = UnifiedCaptureOverlayView(controller: controller)
        self.contentView = NSHostingView(rootView: root)
    }

    override var canBecomeKey: Bool { true }

    /// Native macOS Right-Click Context Menu anywhere on the capture overlay!
    override func rightMouseDown(with event: NSEvent) {
        let menu = buildCaptureRightClickMenu()
        if let contentView {
            NSMenu.popUpContextMenu(menu, with: event, for: contentView)
        }
    }

    private func buildCaptureRightClickMenu() -> NSMenu {
        let menu = NSMenu(title: "Prism 截图菜单")
        let hasSel = controller.lockedSelection != nil

        if hasSel {
            menu.addItem(makeItem("复制并完成 (↩)", action: #selector(ctxCopyDone)))
            menu.addItem(makeItem("复制并保留编辑状态 (⌘C)", action: #selector(ctxCopyRetain)))

            let saveSub = NSMenu()
            saveSub.addItem(makeItem("保存为 PNG (⌘S)", action: #selector(ctxSavePNG)))
            saveSub.addItem(makeItem("保存为 JPEG", action: #selector(ctxSaveJPEG)))
            saveSub.addItem(makeItem("保存为 WebP", action: #selector(ctxSaveWebP)))
            let saveItem = NSMenuItem(title: "保存截图...", action: nil, keyEquivalent: "")
            saveItem.submenu = saveSub
            menu.addItem(saveItem)

            menu.addItem(makeItem("置顶贴图到桌面", action: #selector(ctxPin)))
            menu.addItem(makeItem("AirDrop / 系统分享...", action: #selector(ctxShare)))
            menu.addItem(.separator())

            menu.addItem(makeItem("离线 OCR 识字 / 二维码", action: #selector(ctxOCR)))
            menu.addItem(makeItem("Vision 一键抠图（去背景）", action: #selector(ctxRemoveBG)))
            menu.addItem(makeItem("敏感信息一键自动打码", action: #selector(ctxAutoRedact)))
            menu.addItem(makeItem("进入完整美化与水印工作台...", action: #selector(ctxOpenStudio)))
            menu.addItem(.separator())

            let scrollSub = NSMenu()
            scrollSub.addItem(makeItem("纵向滚动长截图", action: #selector(ctxScrollVertical)))
            scrollSub.addItem(makeItem("横向滚动长截图", action: #selector(ctxScrollHorizontal)))
            let scrollItem = NSMenuItem(title: "滚动长截图", action: nil, keyEquivalent: "")
            scrollItem.submenu = scrollSub
            menu.addItem(scrollItem)

            menu.addItem(makeItem("录制此区域为 MP4 视频", action: #selector(ctxRecordMP4)))
            menu.addItem(makeItem("录制此区域为 GIF 动图", action: #selector(ctxRecordGIF)))
            menu.addItem(.separator())

            if controller.selectedElementID != nil {
                menu.addItem(makeItem("复制选中标注对象", action: #selector(ctxDupSelected)))
                menu.addItem(makeItem("删除选中标注对象 (⌫)", action: #selector(ctxDeleteSelected)))
                menu.addItem(.separator())
            }

            menu.addItem(makeItem("撤销上一笔 (⌘Z)", action: #selector(ctxUndo)))
            menu.addItem(makeItem("重做 (⌘⇧Z)", action: #selector(ctxRedo)))
            menu.addItem(.separator())
        }

        let ratioSub = NSMenu()
        for preset in CaptureAspectRatioPreset.allCases {
            let item = NSMenuItem(title: preset.rawValue, action: #selector(ctxAspectPreset(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
            item.state = (controller.aspectPreset == preset) ? .on : .off
            ratioSub.addItem(item)
        }
        let ratioMenu = NSMenuItem(title: "选区比例锁定", action: nil, keyEquivalent: "")
        ratioMenu.submenu = ratioSub
        menu.addItem(ratioMenu)

        menu.addItem(makeItem("选中全屏进行标注 (F)", action: #selector(ctxFullScreen)))
        if controller.lastCapturedRect != nil {
            menu.addItem(makeItem("恢复上一次截图选区", action: #selector(ctxLastArea)))
        }
        menu.addItem(makeItem("复制当前像素色值 \(controller.sampledHex)", action: #selector(ctxCopyHex)))
        menu.addItem(makeItem(controller.showShortcutTips ? "隐藏左下角快捷键提示" : "显示左下角快捷键提示", action: #selector(ctxToggleTips)))
        menu.addItem(.separator())
        menu.addItem(makeItem("取消截图 (Esc)", action: #selector(ctxCancel)))

        return menu
    }

    private func makeItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func ctxCopyDone() { controller.commitCopy() }
    @objc private func ctxCopyRetain() { controller.copyAndRetain() }
    @objc private func ctxSavePNG() { controller.commitSave(format: .png) }
    @objc private func ctxSaveJPEG() { controller.commitSave(format: .jpeg) }
    @objc private func ctxSaveWebP() { controller.commitSave(format: .webp) }
    @objc private func ctxPin() { controller.commitPin() }
    @objc private func ctxShare() { controller.commitShare() }
    @objc private func ctxOCR() { controller.commitOCR() }
    @objc private func ctxRemoveBG() { controller.commitRemoveBackground() }
    @objc private func ctxAutoRedact() { controller.runAutoRedact() }
    @objc private func ctxOpenStudio() { controller.commitOpenStudio() }
    @objc private func ctxScrollVertical() { controller.commitScroll(direction: .vertical) }
    @objc private func ctxScrollHorizontal() { controller.commitScroll(direction: .horizontal) }
    @objc private func ctxRecordMP4() { controller.commitRecord(asGIF: false) }
    @objc private func ctxRecordGIF() { controller.commitRecord(asGIF: true) }
    @objc private func ctxDupSelected() { controller.duplicateSelectedElement() }
    @objc private func ctxDeleteSelected() { controller.deleteSelectedElement() }
    @objc private func ctxUndo() { controller.undo() }
    @objc private func ctxRedo() { controller.redo() }
    @objc private func ctxFullScreen() { controller.selectFullScreen() }
    @objc private func ctxLastArea() { controller.restoreLastSelection() }
    @objc private func ctxCopyHex() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(controller.sampledHex, forType: .string)
        controller.statusHint = "已复制色值 \(controller.sampledHex)"
    }
    @objc private func ctxToggleTips() { controller.showShortcutTips.toggle() }
    @objc private func ctxCancel() { controller.onOutcome(.cancelled) }
    @objc private func ctxAspectPreset(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let preset = CaptureAspectRatioPreset(rawValue: raw) {
            controller.applyAspectRatio(preset)
        }
    }

    /// 1Capture Full Keyboard Shortcuts: Esc, Return, ⌘S, ⌘C, ⌘Z/⌘⇧Z, Delete, Arrow/Shift/Option nudge, F=FullScreen, single-key tools!
    override func keyDown(with event: NSEvent) {
        // Don't hijack keystrokes if a TextField inside the toolbar has first responder focus
        if firstResponder is NSTextView {
            if event.keyCode == 53 { // Esc still cancels
                controller.onOutcome(.cancelled)
                return
            }
            super.keyDown(with: event)
            return
        }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if event.keyCode == 53 { // Esc
            controller.onOutcome(.cancelled)
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter -> Copy & Done
            controller.commitCopy()
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 { // Backspace / Delete
            controller.deleteSelectedElement()
            return
        }

        // Command shortcuts
        if flags.contains(.command) {
            if chars == "s" { controller.commitSave(format: .png); return }
            if chars == "c" { controller.copyAndRetain(); return }
            if chars == "z" {
                if flags.contains(.shift) { controller.redo() } else { controller.undo() }
                return
            }
        }

        // Arrow-key precision nudge (Shift = 10px, Option = resize)
        let step: CGFloat = flags.contains(.shift) ? 10 : 1
        let isResize = flags.contains(.option)
        switch event.keyCode {
        case 123: controller.nudgeSelection(dx: -step, dy: 0, resize: isResize); return // Left
        case 124: controller.nudgeSelection(dx: step, dy: 0, resize: isResize); return  // Right
        case 126: controller.nudgeSelection(dx: 0, dy: -step, resize: isResize); return // Up
        case 125: controller.nudgeSelection(dx: 0, dy: step, resize: isResize); return  // Down
        default: break
        }

        // Single-key 1Capture tool & mode shortcuts (no modifiers)
        if flags.isEmpty {
            switch chars {
            case "f": controller.selectFullScreen(); return
            case "v": controller.activeTool = .select; return
            case "r": controller.activeTool = .rectangle; return
            case "e": controller.activeTool = .ellipse; return
            case "a": controller.activeTool = .arrow; return
            case "l": controller.activeTool = .line; return
            case "p": controller.activeTool = .pen; return
            case "h": controller.activeTool = .highlighter; return
            case "t": controller.activeTool = .text; return
            case "b": controller.activeTool = .remark; return
            case "n": controller.activeTool = .counter; return
            case "m": controller.activeTool = .mosaic; return
            case "s": controller.activeTool = .spotlight; return
            case "z": controller.activeTool = .zoomLoupe; return
            case "k": controller.activeTool = .sticker; return
            case "x": controller.activeTool = .smartErase; return
            default: break
            }
        }

        super.keyDown(with: event)
    }
}

// MARK: - 1Capture-Parity Unified Capture Overlay View

private enum SelectionResizeHandle: Int, CaseIterable, Identifiable {
    case topLeft = 0, top, topRight, right, bottomRight, bottom, bottomLeft, left
    var id: Int { rawValue }
}

private struct UnifiedCaptureOverlayView: View {
    @Bindable var controller: CaptureOverlayController

    @State private var movingInitialRect: CGRect?
    @State private var activeResizeHandle: SelectionResizeHandle?
    @State private var dragOriginElement: CaptureInlineElement?
    @State private var isDuplicatingDrag: Bool = false

    private let quickColors: [NSColor] = [
        .systemRed, .systemOrange, .systemYellow, .systemGreen, .systemCyan, .systemBlue, .systemPurple, .white, .black
    ]

    var body: some View {
        GeometryReader { geo in
            let activeSelection = controller.lockedSelection ?? liveSelectionRect()

            ZStack(alignment: .topLeading) {
                Image(decorative: controller.snapshot, scale: controller.scaleFactor)
                    .resizable()
                    .frame(width: geo.size.width, height: geo.size.height)

                Color.black.opacity(0.38)

                if let rect = activeSelection, rect.width > 2, rect.height > 2 {
                    Image(decorative: controller.snapshot, scale: controller.scaleFactor)
                        .resizable()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .mask(
                            Rectangle()
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                        )

                    // Live 15-tool inline annotation canvas
                    if controller.lockedSelection != nil && (!controller.elements.isEmpty || controller.activeDraft != nil) {
                        let croppedForLoupe = controller.cropSnapshot(rect: rect)
                        Canvas { ctx, size in
                            let all = controller.elements + (controller.activeDraft.map { [$0] } ?? [])
                            CaptureInlineRenderer.drawLive(
                                elements: all,
                                selectedID: controller.selectedElementID,
                                in: &ctx,
                                size: size,
                                baseSnapshot: croppedForLoupe
                            )
                        }
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .allowsHitTesting(false)
                    }

                    Rectangle()
                        .strokeBorder(Color.cyan, lineWidth: 1.8)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)

                    // 8 Draggable Resize Handles when locked
                    if controller.lockedSelection != nil {
                        ForEach(SelectionResizeHandle.allCases) { handle in
                            let pt = handlePosition(handle, in: rect)
                            Circle()
                                .fill(Color.white)
                                .overlay(Circle().stroke(Color.cyan, lineWidth: 1.5))
                                .frame(width: 9, height: 9)
                                .position(pt)
                                .allowsHitTesting(false)
                        }
                    }

                    // Size, Aspect Ratio & Status Badge above selection
                    HStack(spacing: 8) {
                        Text("\(Int(rect.width)) × \(Int(rect.height))")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        Text("·  \(controller.sampledHex)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if controller.aspectPreset != .free {
                            Text(controller.aspectPreset.rawValue)
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(.cyan)
                        }
                        if let hint = controller.statusHint {
                            Text(hint)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.cyan)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .prismClearGlassCapsule()
                    .position(
                        x: min(max(rect.midX, 170), geo.size.width - 170),
                        y: max(rect.minY - 22, 28)
                    )

                    // 1Capture Exact Two-Tier Attached Floating Liquid Glass Toolbar
                    if controller.lockedSelection != nil {
                        attachedOneCaptureToolbar(for: rect, canvasSize: geo.size)
                            .position(
                                x: min(max(rect.midX, 430), geo.size.width - 430),
                                y: min(rect.maxY + 72, geo.size.height - 76)
                            )
                    }
                }

                // Live 5x Pixel Magnifier Loupe while selecting
                if controller.lockedSelection == nil {
                    pixelMagnifierLoupe
                        .position(
                            x: controller.hoverPoint.x + 86 < geo.size.width ? controller.hoverPoint.x + 86 : controller.hoverPoint.x - 86,
                            y: controller.hoverPoint.y + 86 < geo.size.height ? controller.hoverPoint.y + 86 : controller.hoverPoint.y - 86
                        )
                        .allowsHitTesting(false)
                }

                // Top Hint Capsule
                topHintCapsule
                    .position(x: geo.size.width / 2, y: 30)

                // 1Capture Signature Bottom-Left Shortcut Guide (collapsible via Right-Click)
                if controller.showShortcutTips {
                    bottomLeftShortcutGuide
                        .position(x: 158, y: geo.size.height - 62)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let pt) = phase {
                    controller.hoverPoint = pt
                    updateColorAndMagnifier(at: pt)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        handleDragChanged(value, canvasSize: geo.size)
                    }
                    .onEnded { value in
                        handleDragEnded(value, canvasSize: geo.size)
                    }
            )
        }
        .ignoresSafeArea()
    }

    // MARK: - Gesture State Machine (8-Handle Resize, Move, 15-Tool Inline Drawing, Option+Drag Duplicate)

    private func handleDragChanged(_ value: DragGesture.Value, canvasSize: CGSize) {
        if let locked = controller.lockedSelection {
            // 1. Check 8 resize handles first
            if activeResizeHandle == nil && movingInitialRect == nil && controller.activeDraft == nil && dragOriginElement == nil {
                if let hitHandle = hitTestResizeHandle(at: value.startLocation, in: locked) {
                    activeResizeHandle = hitHandle
                    movingInitialRect = locked
                }
            }

            if let handle = activeResizeHandle, let base = movingInitialRect {
                controller.lockedSelection = resizedRect(base: base, handle: handle, to: value.location, bounds: canvasSize)
                return
            }

            // 2. Active tool = .select -> hit-test existing annotation (Option+Drag duplicates!) or move selection box
            if controller.activeTool == .select {
                if dragOriginElement == nil && movingInitialRect == nil {
                    let localStart = CGPoint(x: value.startLocation.x - locked.minX, y: value.startLocation.y - locked.minY)
                    if let hit = CaptureInlineRenderer.hitTest(point: localStart, in: controller.elements, size: locked.size) {
                        controller.selectedElementID = hit.id
                        let optHeld = NSEvent.modifierFlags.contains(.option)
                        if optHeld {
                            let dup = hit.shifted(dx: 0, dy: 0, newID: true)
                            controller.elements.append(dup)
                            controller.selectedElementID = dup.id
                            dragOriginElement = dup
                            isDuplicatingDrag = true
                        } else {
                            dragOriginElement = hit
                            isDuplicatingDrag = false
                        }
                    } else if locked.contains(value.startLocation) {
                        controller.selectedElementID = nil
                        movingInitialRect = locked
                    } else {
                        // Start a brand-new selection outside
                        controller.lockedSelection = nil
                        controller.elements.removeAll()
                        controller.redoStack.removeAll()
                        controller.selectedElementID = nil
                        controller.nextStepNumber = 1
                    }
                }

                if let originElem = dragOriginElement,
                   let idx = controller.elements.firstIndex(where: { $0.id == originElem.id }) {
                    let dx = (value.location.x - value.startLocation.x) / max(locked.width, 1)
                    let dy = (value.location.y - value.startLocation.y) / max(locked.height, 1)
                    controller.elements[idx] = originElem.shifted(dx: dx, dy: dy)
                    return
                }

                if let base = movingInitialRect {
                    let dx = value.location.x - value.startLocation.x
                    let dy = value.location.y - value.startLocation.y
                    let newX = min(max(base.origin.x + dx, 0), canvasSize.width - base.width)
                    let newY = min(max(base.origin.y + dy, 0), canvasSize.height - base.height)
                    controller.lockedSelection = CGRect(x: newX, y: newY, width: base.width, height: base.height)
                    return
                }
            } else {
                // 3. Draw with active inline annotation tool
                let normStart = normalizeToRect(value.startLocation, rect: locked)
                var normEnd = normalizeToRect(value.location, rect: locked)
                // Hold Shift to constrain straight horizontal/vertical line or square
                if NSEvent.modifierFlags.contains(.shift) && (controller.activeTool == .line || controller.activeTool == .arrow) {
                    if abs(normEnd.x - normStart.x) > abs(normEnd.y - normStart.y) {
                        normEnd.y = normStart.y
                    } else {
                        normEnd.x = normStart.x
                    }
                }

                if controller.activeDraft == nil {
                    controller.activeDraft = CaptureInlineElement(
                        tool: controller.activeTool,
                        start: normStart,
                        end: normEnd,
                        points: [normStart, normEnd],
                        color: controller.strokeColor,
                        lineWidth: controller.lineWidth,
                        shapeStyle: controller.shapeStyle,
                        mosaicStyle: controller.mosaicStyle,
                        arrowStyle: controller.arrowStyle,
                        stepNumber: controller.nextStepNumber,
                        textValue: controller.pendingText,
                        emojiValue: controller.selectedSticker
                    )
                } else {
                    controller.activeDraft?.end = normEnd
                    if controller.activeTool == .pen {
                        controller.activeDraft?.points.append(normEnd)
                    }
                }
                return
            }
        }

        // Initial area selection drag
        if controller.dragStart == nil { controller.dragStart = value.startLocation }
        controller.dragCurrent = value.location
        controller.hoverPoint = value.location
        updateColorAndMagnifier(at: value.location)
    }

    private func handleDragEnded(_ value: DragGesture.Value, canvasSize: CGSize) {
        if activeResizeHandle != nil || movingInitialRect != nil || dragOriginElement != nil {
            activeResizeHandle = nil
            movingInitialRect = nil
            dragOriginElement = nil
            isDuplicatingDrag = false
            return
        }
        if let finalized = controller.activeDraft {
            controller.elements.append(finalized)
            controller.redoStack.removeAll()
            if finalized.tool == .counter {
                controller.nextStepNumber += 1
            }
            controller.activeDraft = nil
            return
        }
        if controller.lockedSelection != nil { return }

        let dist = hypot(value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)
        let resolved: CGRect?
        if dist < 5, let snapped = snappedWindowRect() {
            resolved = snapped
        } else {
            resolved = liveSelectionRect()
        }
        controller.dragStart = nil
        controller.dragCurrent = nil

        guard let rect = resolved, rect.width > 6, rect.height > 6 else {
            controller.onOutcome(.cancelled)
            return
        }

        if controller.directOCR, let cropped = controller.cropSnapshot(rect: rect) {
            controller.onOutcome(.ocr(cropped, rect))
        } else {
            controller.lockedSelection = rect
        }
    }

    // MARK: - 1Capture Two-Tier Attached Liquid Glass Toolbar

    private func attachedOneCaptureToolbar(for rect: CGRect, canvasSize: CGSize) -> some View {
        VStack(spacing: 6) {
            // Tier 1: Primary 15-Tool Strip + Undo/Redo + Auto-Redact
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    ForEach(CaptureInlineTool.allCases) { tool in
                        Button {
                            controller.activeTool = tool
                        } label: {
                            Image(systemName: tool.icon)
                                .frame(width: 20, height: 19)
                        }
                        .buttonStyle(.glass)
                        .tint(controller.activeTool == tool ? .accentColor : nil)
                        .help(tool.rawValue)
                    }

                    Divider().frame(height: 16)

                    Button {
                        controller.runAutoRedact()
                    } label: {
                        Image(systemName: "shield.lefthalf.filled")
                    }
                    .buttonStyle(.glass)
                    .disabled(controller.isRedacting)
                    .help("Vision OCR 敏感信息一键自动打码")

                    Button {
                        controller.undo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.glass)
                    .disabled(controller.elements.isEmpty)
                    .help("撤销 (⌘Z)")

                    Button {
                        controller.redo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .buttonStyle(.glass)
                    .disabled(controller.redoStack.isEmpty)
                    .help("重做 (⌘⇧Z)")
                }
                .controlSize(.small)
            }

            // Tier 2: Dynamic Secondary Tool Options Bar (1Capture signature sub-toolbar)
            secondaryOptionsBar

            // Tier 3: Main Output & Workflow Action Row
            GlassEffectContainer(spacing: 5) {
                HStack(spacing: 5) {
                    Button {
                        controller.commitOpenStudio()
                    } label: {
                        Label("美化/水印", systemImage: "sparkles.rectangle.stack")
                    }

                    Menu {
                        Button("纵向滚动长截图") { controller.commitScroll(direction: .vertical) }
                        Button("横向滚动长截图") { controller.commitScroll(direction: .horizontal) }
                    } label: {
                        Label("长截图", systemImage: "scroll.fill")
                    }
                    .menuStyle(.borderlessButton)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .prismClearGlassCapsule()

                    Button {
                        controller.commitRecord(asGIF: false)
                    } label: {
                        Label("录视频", systemImage: "record.circle")
                    }

                    Button {
                        controller.commitRecord(asGIF: true)
                    } label: {
                        Label("录 GIF", systemImage: "photo.stack")
                    }

                    Button {
                        controller.commitOCR()
                    } label: {
                        Label("OCR", systemImage: "text.viewfinder")
                    }

                    Button {
                        controller.commitRemoveBackground()
                    } label: {
                        Label("抠图", systemImage: "person.and.background.dotted")
                    }

                    Button {
                        controller.commitPin()
                    } label: {
                        Label("贴图", systemImage: "pin.fill")
                    }

                    Button {
                        controller.commitShare()
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .help("AirDrop / 系统分享")

                    Button {
                        controller.copyAndRetain()
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .help("复制并保留编辑状态 (⌘C)")

                    Menu {
                        Button("保存为 PNG (⌘S)") { controller.commitSave(format: .png) }
                        Button("保存为 JPEG") { controller.commitSave(format: .jpeg) }
                        Button("保存为 WebP") { controller.commitSave(format: .webp) }
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                    }
                    .menuStyle(.borderlessButton)
                    .prismClearGlassCapsule()
                    .help("保存为 PNG / JPEG / WebP")

                    Button {
                        controller.commitCopy()
                    } label: {
                        Label("复制", systemImage: "checkmark")
                    }
                    .buttonStyle(.glassProminent)

                    Button {
                        controller.onOutcome(.cancelled)
                    } label: {
                        Image(systemName: "xmark")
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
    }

    private var secondaryOptionsBar: some View {
        HStack(spacing: 10) {
            // Color Swatches
            HStack(spacing: 5) {
                ForEach(quickColors, id: \.self) { nsColor in
                    Button {
                        controller.strokeColor = nsColor
                    } label: {
                        Circle()
                            .fill(Color(nsColor: nsColor))
                            .frame(width: 14, height: 14)
                            .overlay(
                                Circle().stroke(Color.white, lineWidth: controller.strokeColor == nsColor ? 2.2 : 0.6)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().frame(height: 14)

            // Line Width / Size
            HStack(spacing: 4) {
                Image(systemName: "lineweight").font(.caption2).foregroundStyle(.secondary)
                Slider(value: $controller.lineWidth, in: 2...12, step: 0.5)
                    .frame(width: 72)
            }

            // Tool-specific contextual controls
            switch controller.activeTool {
            case .rectangle, .ellipse, .line:
                Picker("", selection: $controller.shapeStyle) {
                    ForEach(CaptureShapeStyle.allCases) { st in
                        Text(st.rawValue).tag(st)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)

            case .arrow:
                Picker("", selection: $controller.arrowStyle) {
                    ForEach(CaptureArrowStyle.allCases) { st in
                        Text(st.rawValue).tag(st)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 195)

            case .mosaic:
                Picker("", selection: $controller.mosaicStyle) {
                    ForEach(CaptureMosaicStyle.allCases) { st in
                        Text(st.rawValue).tag(st)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 210)

            case .text, .remark:
                TextField(controller.activeTool == .remark ? "输入批注内容..." : "输入文字...", text: $controller.pendingText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 160)

            case .sticker:
                HStack(spacing: 4) {
                    ForEach(CaptureInlineRenderer.availableStickers, id: \.self) { emoji in
                        Button(emoji) {
                            controller.selectedSticker = emoji
                        }
                        .buttonStyle(.plain)
                        .padding(2)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(controller.selectedSticker == emoji ? Color.accentColor.opacity(0.35) : .clear)
                        )
                    }
                }

            case .select:
                if controller.selectedElementID != nil {
                    Button("复制对象") { controller.duplicateSelectedElement() }
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                    Button("删除选中") { controller.deleteSelectedElement() }
                        .buttonStyle(.glass)
                        .tint(.red)
                        .controlSize(.mini)
                } else {
                    Text("拖拽选区移动 · 拖四角缩放 · 右键打开完整菜单")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

            default:
                EmptyView()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .prismClearGlassCapsule()
    }

    private var topHintCapsule: some View {
        HStack(spacing: 10) {
            Label("拖拽框选 / 单击吸附窗口 / 右键完整菜单", systemImage: "viewfinder")

            Button("色值 \(controller.sampledHex)") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(controller.sampledHex, forType: .string)
                controller.statusHint = "已复制 \(controller.sampledHex)"
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            if controller.lastCapturedRect != nil {
                Button("上次选区") {
                    controller.restoreLastSelection()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }

            Button("全屏 (F)") {
                controller.selectFullScreen()
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            Button("取消 (Esc)") {
                controller.onOutcome(.cancelled)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .prismClearGlassCapsule()
    }

    private var bottomLeftShortcutGuide: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("右键画布打开完整菜单 · F 全屏 · ↩ 复制完成 · ⌘C 复制保留")
            Text("方向键 1px 微调 · Shift+方向键 10px · ⌥+方向键 调尺寸 · ⌥+拖 复制标注")
            Text("快捷键：V 选择 · R 矩形 · E 椭圆 · A 箭头 · L 直线 · P 画笔 · H 荧光 · T 文字 · B 批注 · N 序号 · M 马赛克")
        }
        .font(.system(size: 10, design: .monospaced))
        .foregroundStyle(.white.opacity(0.88))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.black.opacity(0.55))
        )
    }

    private var pixelMagnifierLoupe: some View {
        VStack(spacing: 4) {
            ZStack {
                if let magnifierCrop = controller.magnifierCrop {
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
                Text(controller.sampledHex)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                Text("RGB \(controller.sampledRGB)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .prismGlassCard(cornerRadius: 16)
    }

    // MARK: - Geometry Helpers

    private func handlePosition(_ handle: SelectionResizeHandle, in r: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: r.minX, y: r.minY)
        case .top: return CGPoint(x: r.midX, y: r.minY)
        case .topRight: return CGPoint(x: r.maxX, y: r.minY)
        case .right: return CGPoint(x: r.maxX, y: r.midY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
        case .bottom: return CGPoint(x: r.midX, y: r.maxY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
        case .left: return CGPoint(x: r.minX, y: r.midY)
        }
    }

    private func hitTestResizeHandle(at pt: CGPoint, in r: CGRect) -> SelectionResizeHandle? {
        for h in SelectionResizeHandle.allCases {
            let hp = handlePosition(h, in: r)
            if hypot(pt.x - hp.x, pt.y - hp.y) <= 12 {
                return h
            }
        }
        return nil
    }

    private func resizedRect(base: CGRect, handle: SelectionResizeHandle, to pt: CGPoint, bounds: CGSize) -> CGRect {
        var minX = base.minX, maxX = base.maxX, minY = base.minY, maxY = base.maxY
        let clampedX = min(max(pt.x, 0), bounds.width)
        let clampedY = min(max(pt.y, 0), bounds.height)

        switch handle {
        case .topLeft: minX = min(clampedX, maxX - 20); minY = min(clampedY, maxY - 20)
        case .top: minY = min(clampedY, maxY - 20)
        case .topRight: maxX = max(clampedX, minX + 20); minY = min(clampedY, maxY - 20)
        case .right: maxX = max(clampedX, minX + 20)
        case .bottomRight: maxX = max(clampedX, minX + 20); maxY = max(clampedY, minY + 20)
        case .bottom: maxY = max(clampedY, minY + 20)
        case .bottomLeft: minX = min(clampedX, maxX - 20); maxY = max(clampedY, minY + 20)
        case .left: minX = min(clampedX, maxX - 20)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func normalizeToRect(_ pt: CGPoint, rect: CGRect) -> CGPoint {
        guard rect.width > 0, rect.height > 0 else { return .zero }
        return CGPoint(
            x: min(max((pt.x - rect.minX) / rect.width, 0), 1),
            y: min(max((pt.y - rect.minY) / rect.height, 0), 1)
        )
    }

    private func liveSelectionRect() -> CGRect? {
        if let s = controller.dragStart, let c = controller.dragCurrent, hypot(c.x - s.x, c.y - s.y) >= 4 {
            return CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(c.x - s.x), height: abs(c.y - s.y))
        }
        return snappedWindowRect()
    }

    private func snappedWindowRect() -> CGRect? {
        for frame in controller.windowFrames {
            let local = CGRect(
                x: frame.origin.x - controller.screenFrame.origin.x,
                y: frame.origin.y - controller.screenFrame.origin.y,
                width: frame.width,
                height: frame.height
            )
            if local.contains(controller.hoverPoint) {
                return local
            }
        }
        return nil
    }

    private func updateColorAndMagnifier(at point: CGPoint) {
        let snap = controller.snapshot
        let px = Int(min(max(point.x * controller.scaleFactor, 0), CGFloat(snap.width - 1)))
        let py = Int(min(max(point.y * controller.scaleFactor, 0), CGFloat(snap.height - 1)))

        let patchRadius = 11
        let patchRect = CGRect(
            x: max(px - patchRadius, 0),
            y: max(py - patchRadius, 0),
            width: min(patchRadius * 2 + 1, snap.width - max(px - patchRadius, 0)),
            height: min(patchRadius * 2 + 1, snap.height - max(py - patchRadius, 0))
        )
        controller.magnifierCrop = snap.cropping(to: patchRect)

        guard let singlePixel = snap.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else { return }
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
            controller.sampledHex = String(format: "#%02X%02X%02X", rgba[0], rgba[1], rgba[2])
            controller.sampledRGB = "\(rgba[0]), \(rgba[1]), \(rgba[2])"
        }
    }
}

// MARK: - 1Capture-Style Multi-Card Drag & Drop Shelf with Full Right-Click Context Menu

private struct DragDropShelfView: View {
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
        VStack(spacing: 10) {
            if let item = currentItem {
                let nsImage = NSImage(
                    cgImage: item.cgImage,
                    size: NSSize(width: item.cgImage.width, height: item.cgImage.height)
                )

                HStack(spacing: 6) {
                    Label(item.toastNote ?? "拖入 AI 工具 / 聊天窗 · 右键更多操作", systemImage: "hand.draw.fill")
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
                    .frame(maxHeight: 140)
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
                            Button("保存为 WebP") { onSave(item, .webp) }
                        }
                        Button("在访达中显示临时文件") {
                            NSWorkspace.shared.activateFileViewerSelecting([item.tempFileURL])
                        }
                        Divider()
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
}
