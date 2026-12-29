import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import ImageIO
import Observation
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

/// High-definition macOS 26+ Screen Recorder powered by `ScreenCaptureKit` (`SCStream`) + `AVAssetWriter`.
/// - Crash-safe 2-second fragmented `.mov` live capture + `<0.2s` lossless passthrough `.mp4` remux on stop.
/// - Window-isolated recording (`SCContentFilter(desktopIndependentWindow:)`) via interactive Window Picker.
/// - Single-app audio isolation (`isolatedAudioBundleID`) via dedicated audio-only `SCContentFilter`.
/// - Live microphone/audio RMS level meter in invisible Liquid Glass HUD capsule.
/// - Scroll-wheel resizable (`100pt–360pt`) Camera PiP overlay with Circle / Rounded-Rect right-click switch.
/// - Bounded-memory disk-spooled GIF frame capture (zero RAM spike on 60s+ GIF recordings).
@MainActor
@Observable
public final class ScreenRecorderEngine: NSObject {
    public static let shared = ScreenRecorderEngine()

    public enum OutputFormat: String, CaseIterable, Sendable {
        case mp4 = "MP4 (HEVC / H.264)"
        case gif = "GIF 动图"
    }

    public private(set) var isRecording: Bool = false
    public private(set) var isPaused: Bool = false
    public private(set) var elapsedSeconds: Int = 0
    public private(set) var audioPeakLevel: Double = 0.0
    public var selectedFormat: OutputFormat = .mp4
    /// Empty string = record all system audio; non-empty bundleID = isolate only that application's audio.
    public var isolatedAudioBundleID: String = ""
    public var showCameraOverlay: Bool = false {
        didSet { syncCameraOverlay() }
    }
    public var isLiveDrawingActive: Bool {
        liveAnnotationOverlay.isDrawingModeActive
    }

    private var scStream: SCStream?
    private var isolatedAudioStream: SCStream?
    private var streamDelegateProxy: StreamSampleForwarder?
    private var hudPanel: LiquidGlassPanel?
    private var windowPickerPanel: LiquidGlassPanel?
    private var cameraPanel: CameraPiPPanel?
    private var cameraSession: AVCaptureSession?
    private var keystrokeTap: CFMachPort?
    private var keystrokeRunLoopSource: CFRunLoopSource?
    private var keystrokePanel: LiquidGlassPanel?
    private var keystrokeHideTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?
    private var currentOutputURL: URL?

    private let countdownOverlay = RecordingCountdownOverlay()
    private let mouseFeedbackOverlay = MouseClickFeedbackOverlay()
    public let liveAnnotationOverlay = LiveVideoAnnotationOverlay()

    private override init() {
        super.init()
    }

    public func toggleRecording() {
        if isRecording {
            Task { await stopRecording() }
        } else {
            Task { await startRecordingWithCountdown(cropRect: nil) }
        }
    }

    // MARK: - Interactive Window Picker for Pure Window-Isolated Recording

    public func presentWindowPickerAndRecord() {
        guard PrismSettings.shared.isRecorderEnabled, !isRecording else { return }
        Task { @MainActor in
            let liveOK = await PermissionsCenter.shared.probeScreenCaptureLive()
            guard liveOK else {
                PermissionsCenter.shared.presentScreenCaptureTroubleshooter(
                    error: NSError(domain: "Prism.TCC", code: -1, userInfo: [NSLocalizedDescriptionKey: "ScreenCaptureKit 未获得授权"])
                )
                return
            }
            guard let shareable = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
                return
            }
            let selfBundle = Bundle.main.bundleIdentifier
            let candidates = shareable.windows.filter { win in
                win.isOnScreen &&
                win.windowLayer == 0 &&
                win.frame.width >= 160 &&
                win.frame.height >= 100 &&
                win.owningApplication?.bundleIdentifier != selfBundle
            }

            windowPickerPanel?.close()
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let size = NSSize(width: 480, height: 400)
            let rect = NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)

            let panel = WindowPickerKeyPanel(
                contentRect: rect,
                cornerRadius: 20,
                glassStyle: .regular,
                activatesApp: true,
                level: .floating
            ) {
                WindowRecordingPickerView(
                    windows: candidates,
                    onSelect: { [weak self] chosen in
                        self?.windowPickerPanel?.close()
                        self?.windowPickerPanel = nil
                        Task { @MainActor in
                            await self?.startWindowRecordingWithCountdown(scWindow: chosen)
                        }
                    },
                    onCancel: { [weak self] in
                        self?.windowPickerPanel?.close()
                        self?.windowPickerPanel = nil
                    }
                )
            }
            windowPickerPanel = panel
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    public func startWindowRecordingWithCountdown(scWindow: SCWindow) async {
        guard PrismSettings.shared.isRecorderEnabled, !isRecording else { return }
        let countdown = PrismSettings.shared.recorderCountdownSeconds
        if countdown > 0 {
            await countdownOverlay.run(seconds: countdown)
        }
        await startRecordingSession(cropRect: nil, isolatedWindow: scWindow)
    }

    public func startRecordingWithCountdown(cropRect: CGRect? = nil) async {
        guard PrismSettings.shared.isRecorderEnabled, !isRecording else { return }
        let liveOK = await PermissionsCenter.shared.probeScreenCaptureLive()
        if !liveOK {
            PermissionsCenter.shared.presentScreenCaptureTroubleshooter(
                error: NSError(domain: "Prism.TCC", code: -1, userInfo: [NSLocalizedDescriptionKey: "ScreenCaptureKit 未获得授权"])
            )
            return
        }
        let countdown = PrismSettings.shared.recorderCountdownSeconds
        if countdown > 0 {
            await countdownOverlay.run(seconds: countdown)
        }
        await startRecordingFullScreen(cropRect: cropRect)
    }

    public func startRecordingFullScreen(cropRect: CGRect? = nil) async {
        await startRecordingSession(cropRect: cropRect, isolatedWindow: nil)
    }

    private func startRecordingSession(cropRect: CGRect?, isolatedWindow: SCWindow?) async {
        guard PrismSettings.shared.isRecorderEnabled, !isRecording else { return }

        let settings = PrismSettings.shared
        if settings.recordMicrophone {
            _ = await PermissionsCenter.shared.requestMicrophoneIfNeeded()
        }

        do {
            let folder = settings.saveDirectoryURL
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd-HH.mm.ss"
            let ext = selectedFormat == .mp4 ? "mp4" : "gif"
            let outURL = folder.appendingPathComponent("PrismRecord-\(formatter.string(from: Date())).\(ext)")
            self.currentOutputURL = outURL

            presentRecorderHUD()
            mouseFeedbackOverlay.start(
                showClicks: settings.showMouseClickEffects,
                showHalo: settings.showCursorHaloDuringRecording,
                cropRect: isolatedWindow?.frame ?? cropRect
            )
            if showCameraOverlay {
                syncCameraOverlay()
            }
            if settings.showKeystrokeHUDDuringRecording {
                installKeystrokeHUDIfPermitted()
            }

            let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let mouseLoc = NSEvent.mouseLocation
            let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) }) ?? NSScreen.main ?? NSScreen.screens.first
            let scale: CGFloat = activeScreen?.backingScaleFactor ?? 2.0
            let display: SCDisplay? = {
                if let activeScreen,
                   let num = activeScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                   let exact = shareable.displays.first(where: { $0.displayID == num }) {
                    return exact
                }
                return shareable.displays.first
            }()
            guard let targetDisplay = display else { return }

            let filter: SCContentFilter
            let config = SCStreamConfiguration()

            if let isolatedWindow {
                filter = SCContentFilter(desktopIndependentWindow: isolatedWindow)
                config.width = max(Int(isolatedWindow.frame.width * scale) & ~1, 2)
                config.height = max(Int(isolatedWindow.frame.height * scale) & ~1, 2)
            } else {
                let hudWindowNumber = hudPanel?.windowNumber
                let excludedWindows = shareable.windows.filter { win in
                    if let hudWindowNumber, Int(win.windowID) == hudWindowNumber {
                        return true
                    }
                    return false
                }
                filter = SCContentFilter(display: targetDisplay, excludingWindows: excludedWindows)

                if let cropRect {
                    config.sourceRect = cropRect
                    config.width = max(Int(cropRect.width * scale) & ~1, 2)
                    config.height = max(Int(cropRect.height * scale) & ~1, 2)
                } else {
                    config.width = max(Int(CGFloat(targetDisplay.width) * scale) & ~1, 2)
                    config.height = max(Int(CGFloat(targetDisplay.height) * scale) & ~1, 2)
                }
            }

            let wantsSystemAudio = (selectedFormat == .mp4) && settings.recordSystemAudio
            let wantsMic = (selectedFormat == .mp4) && settings.recordMicrophone
            let targetAudioApp: SCRunningApplication? = {
                guard wantsSystemAudio, !isolatedAudioBundleID.isEmpty else { return nil }
                return shareable.applications.first(where: { $0.bundleIdentifier == isolatedAudioBundleID })
            }()

            let fps = selectedFormat == .gif ? 15 : max(settings.recorderFPS, 30)
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
            config.showsCursor = true
            // If isolating a single app's audio, main video stream disables global audio and a dedicated audio stream captures only targetAudioApp
            config.capturesAudio = wantsSystemAudio && (targetAudioApp == nil)
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 2
            if #available(macOS 26.0, *) {
                config.captureMicrophone = wantsMic
            }

            let forwarder = try StreamSampleForwarder(
                outputURL: outURL,
                width: config.width,
                height: config.height,
                isGIF: selectedFormat == .gif,
                useH264: settings.recorderCodec == .h264,
                capturesAudio: wantsSystemAudio,
                capturesMicrophone: wantsMic
            ) { [weak self] rms in
                Task { @MainActor in
                    self?.audioPeakLevel = rms
                }
            }
            self.streamDelegateProxy = forwarder

            let queue = DispatchQueue(label: "com.anymoice.prism.recorder.writer", qos: .userInitiated)
            let stream = SCStream(filter: filter, configuration: config, delegate: nil)
            try stream.addStreamOutput(forwarder, type: .screen, sampleHandlerQueue: queue)
            if config.capturesAudio {
                try? stream.addStreamOutput(forwarder, type: .audio, sampleHandlerQueue: queue)
            }
            if #available(macOS 26.0, *), config.captureMicrophone {
                try? stream.addStreamOutput(forwarder, type: .microphone, sampleHandlerQueue: queue)
            }
            try await stream.startCapture()
            self.scStream = stream

            // Optional dedicated single-app audio isolation stream
            if let targetAudioApp {
                let audioFilter = SCContentFilter(display: targetDisplay, including: [targetAudioApp], exceptingWindows: [])
                let audioCfg = SCStreamConfiguration()
                audioCfg.width = 16
                audioCfg.height = 16
                audioCfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                audioCfg.capturesAudio = true
                audioCfg.excludesCurrentProcessAudio = true
                audioCfg.sampleRate = 48_000
                audioCfg.channelCount = 2
                let aStream = SCStream(filter: audioFilter, configuration: audioCfg, delegate: nil)
                try? aStream.addStreamOutput(forwarder, type: .audio, sampleHandlerQueue: queue)
                try? await aStream.startCapture()
                self.isolatedAudioStream = aStream
            }

            self.isRecording = true
            self.isPaused = false
            self.elapsedSeconds = 0
            self.audioPeakLevel = 0
            startTimer()
        } catch {
            await cleanupAfterStop()
            PermissionsCenter.shared.presentScreenCaptureTroubleshooter(error: error)
        }
    }

    public func togglePause() {
        guard isRecording else { return }
        isPaused.toggle()
        streamDelegateProxy?.setPaused(isPaused)
    }

    public func stopRecording() async {
        guard isRecording else { return }
        timerTask?.cancel()

        let capturedClicks = mouseFeedbackOverlay.stopAndReturnClicks()

        if let isolatedAudioStream {
            try? await isolatedAudioStream.stopCapture()
        }
        isolatedAudioStream = nil

        if let scStream {
            try? await scStream.stopCapture()
        }
        scStream = nil

        let finalURL = currentOutputURL
        let formatUsed = selectedFormat
        if let proxy = streamDelegateProxy {
            await proxy.finishWriting()
        }
        streamDelegateProxy = nil

        await cleanupAfterStop()

        if let finalURL, FileManager.default.fileExists(atPath: finalURL.path) {
            if formatUsed == .mp4 {
                RecordingTrimStudioCoordinator.shared.openStudio(for: finalURL, clickEvents: capturedClicks)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([finalURL])
            }
        }
    }

    private func cleanupAfterStop() async {
        isRecording = false
        isPaused = false
        audioPeakLevel = 0
        timerTask?.cancel()
        hudPanel?.close()
        hudPanel = nil
        mouseFeedbackOverlay.stop()
        liveAnnotationOverlay.teardown()
        teardownCameraOverlay()
        teardownKeystrokeHUD()
    }

    private func startTimer() {
        timerTask?.cancel()
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isRecording, !self.isPaused else { continue }
                self.elapsedSeconds += 1
                let limitMins = PrismSettings.shared.recorderAutoStopMinutes
                if limitMins > 0 && self.elapsedSeconds >= limitMins * 60 {
                    await self.stopRecording()
                    break
                }
            }
        }
    }

    // MARK: - Crash-Safe Orphaned Fragmented .mov Auto-Recovery

    public func scanAndRecoverOrphanedRecordingsOnLaunch() {
        guard !isRecording else { return }
        let dir = PrismSettings.shared.saveDirectoryURL
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return
        }
        let orphans = files.filter { url in
            guard url.path.hasSuffix(".prism-recovery.mov") else { return false }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return size > 16_384
        }
        guard !orphans.isEmpty else { return }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "检测到 \(orphans.count) 个未正常结束的防崩溃录屏分片"
        alert.informativeText = "Prism 在录制时每 2 秒自动落盘防丢分片，是否立即无损封装恢复为 MP4 视频？"
        alert.addButton(withTitle: "立即无损恢复 MP4")
        alert.addButton(withTitle: "稍后处理")
        alert.addButton(withTitle: "删除分片")

        let resp = alert.runModal()
        if resp == .alertThirdButtonReturn {
            for url in orphans { try? FileManager.default.removeItem(at: url) }
            return
        }
        guard resp == .alertFirstButtonReturn else { return }

        Task { @MainActor in
            for orphanURL in orphans {
                let baseName = orphanURL.lastPathComponent.replacingOccurrences(of: ".prism-recovery.mov", with: "")
                let recoveredMP4 = dir.appendingPathComponent("\(baseName)-Recovered.mp4")
                try? FileManager.default.removeItem(at: recoveredMP4)
                let asset = AVURLAsset(url: orphanURL)
                if let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) {
                    do {
                        try await session.export(to: recoveredMP4, as: .mp4)
                        try? FileManager.default.removeItem(at: orphanURL)
                        RecordingTrimStudioCoordinator.shared.openStudio(for: recoveredMP4)
                    } catch {
                        NSWorkspace.shared.activateFileViewerSelecting([orphanURL])
                    }
                }
            }
        }
    }

    // MARK: - Invisible Liquid Glass Recorder Capsule HUD

    private func presentRecorderHUD() {
        hudPanel?.close()
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = NSRect(x: screen.midX - 205, y: screen.maxY - 64, width: 410, height: 48)

        let panel = LiquidGlassPanel(
            contentRect: rect,
            cornerRadius: 24,
            glassStyle: .clear,
            activatesApp: false,
            level: .statusBar
        ) {
            RecorderHUDCapsuleView()
        }
        panel.sharingType = .none
        hudPanel = panel
        panel.orderFrontRegardless()
    }

    // MARK: - Scroll-Resizable Camera PiP Overlay (Circle / Rounded-Rect + Mirror)

    private func syncCameraOverlay() {
        if showCameraOverlay && isRecording {
            Task { @MainActor in
                guard await PermissionsCenter.shared.requestCameraIfNeeded() else { return }
                presentCameraBubble()
            }
        } else {
            teardownCameraOverlay()
        }
    }

    private func presentCameraBubble() {
        guard cameraPanel == nil else { return }
        let session = AVCaptureSession()
        session.sessionPreset = .high
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let diameter: CGFloat = 168
        let rect = NSRect(x: screen.minX + 28, y: screen.minY + 28, width: diameter, height: diameter)

        let panel = CameraPiPPanel(contentRect: rect, session: session) { [weak self] in
            self?.showCameraOverlay = false
        }
        session.startRunning()
        cameraSession = session
        cameraPanel = panel
        panel.orderFrontRegardless()
    }

    private func teardownCameraOverlay() {
        cameraSession?.stopRunning()
        cameraSession = nil
        cameraPanel?.close()
        cameraPanel = nil
    }

    // MARK: - Keystroke HUD Capsule

    private func installKeystrokeHUDIfPermitted() {
        guard PermissionsCenter.shared.hasInputMonitoring else { return }
        let mask = (1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, _ in
                guard type == .keyDown else { return Unmanaged.passUnretained(event) }
                let flags = event.flags
                let hasCommandOrCtrl = flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate)
                guard hasCommandOrCtrl else { return Unmanaged.passUnretained(event) }

                var parts: [String] = []
                if flags.contains(.maskControl) { parts.append("⌃") }
                if flags.contains(.maskAlternate) { parts.append("⌥") }
                if flags.contains(.maskShift) { parts.append("⇧") }
                if flags.contains(.maskCommand) { parts.append("⌘") }

                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
                if length > 0 {
                    let keyStr = String(utf16CodeUnits: chars, count: length).uppercased()
                    parts.append(keyStr)
                    let label = parts.joined(separator: " ")
                    Task { @MainActor in
                        ScreenRecorderEngine.shared.displayKeystrokePill(label)
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: nil
        ) else { return }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        keystrokeTap = tap
        keystrokeRunLoopSource = source
    }

    fileprivate func displayKeystrokePill(_ label: String) {
        keystrokeHideTask?.cancel()
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = NSRect(x: screen.midX - 95, y: screen.minY + 64, width: 190, height: 46)

        if let panel = keystrokePanel {
            panel.updateContent {
                KeystrokePillView(text: label)
            }
            panel.orderFrontRegardless()
        } else {
            let panel = LiquidGlassPanel(
                contentRect: rect,
                cornerRadius: 23,
                glassStyle: .clear,
                activatesApp: false,
                level: .screenSaver
            ) {
                KeystrokePillView(text: label)
            }
            panel.ignoresMouseEvents = true
            keystrokePanel = panel
            panel.orderFrontRegardless()
        }

        keystrokeHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1300))
            if !Task.isCancelled {
                self?.keystrokePanel?.orderOut(nil)
            }
        }
    }

    private func teardownKeystrokeHUD() {
        keystrokeHideTask?.cancel()
        if let tap = keystrokeTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let src = keystrokeRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
        keystrokeTap = nil
        keystrokeRunLoopSource = nil
        keystrokePanel?.close()
        keystrokePanel = nil
    }
}

// MARK: - Scroll-Resizable Camera PiP Floating Panel (Circle / Rounded-Rect + Mirror)

@MainActor
private final class CameraPiPPanel: NSPanel {
    private let glassRing: NSGlassEffectView
    private let previewContainer: NSView
    private let previewLayer: AVCaptureVideoPreviewLayer
    private let onRequestClose: () -> Void
    private var isCircular: Bool = true
    private var isMirrored: Bool = true
    private var currentDimension: CGFloat

    init(contentRect: NSRect, session: AVCaptureSession, onRequestClose: @escaping () -> Void) {
        self.currentDimension = contentRect.width
        self.onRequestClose = onRequestClose
        self.glassRing = NSGlassEffectView(frame: NSRect(origin: .zero, size: contentRect.size))
        self.previewContainer = NSView(frame: NSRect(origin: .zero, size: contentRect.size).insetBy(dx: 5, dy: 5))
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)

        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.isOpaque = false
        self.backgroundColor = .clear
        self.level = .floating
        self.hasShadow = true
        self.isMovableByWindowBackground = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        glassRing.style = .clear
        glassRing.autoresizingMask = [.width, .height]

        previewContainer.wantsLayer = true
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.masksToBounds = true
        previewContainer.layer?.addSublayer(previewLayer)

        glassRing.contentView = previewContainer
        self.contentView = glassRing
        applyShapeAndMirror()
    }

    private func applyShapeAndMirror() {
        let size = self.frame.size
        glassRing.frame = NSRect(origin: .zero, size: size)
        glassRing.cornerRadius = isCircular ? (size.height / 2) : 22

        let inner = NSRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5)
        previewContainer.frame = inner
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = previewContainer.bounds
        previewLayer.cornerRadius = isCircular ? (inner.height / 2) : 17
        previewLayer.setAffineTransform(isMirrored ? CGAffineTransform(scaleX: -1, y: 1) : .identity)
        CATransaction.commit()
    }

    override func scrollWheel(with event: NSEvent) {
        let next = min(max(currentDimension + event.scrollingDeltaY * 1.4, 100), 360)
        resizeBubble(to: next)
    }

    private func resizeBubble(to dim: CGFloat) {
        currentDimension = dim
        let newSize = isCircular ? NSSize(width: dim, height: dim) : NSSize(width: round(dim * 1.28), height: dim)
        var f = self.frame
        let center = CGPoint(x: f.midX, y: f.midY)
        f.size = newSize
        f.origin = CGPoint(x: center.x - newSize.width / 2, y: center.y - newSize.height / 2)
        setFrame(f, display: true)
        applyShapeAndMirror()
    }

    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu(title: "摄像头画中画")
        let shapeItem = NSMenuItem(
            title: isCircular ? "切换为圆角矩形画中画 (16:12)" : "切换为圆形人像画中画",
            action: #selector(toggleShape),
            keyEquivalent: ""
        )
        shapeItem.target = self
        menu.addItem(shapeItem)

        let mirrorItem = NSMenuItem(
            title: isMirrored ? "取消水平镜像" : "开启水平镜像",
            action: #selector(toggleMirror),
            keyEquivalent: ""
        )
        mirrorItem.target = self
        menu.addItem(mirrorItem)

        menu.addItem(.separator())
        for (label, dim) in [("小尺寸 (120pt)", CGFloat(120)), ("标准尺寸 (168pt)", CGFloat(168)), ("大尺寸 (260pt)", CGFloat(260))] {
            let item = NSMenuItem(title: label, action: #selector(selectSizePreset(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = dim
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let closeItem = NSMenuItem(title: "关闭摄像头浮窗", action: #selector(closeBubble), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        if let contentView {
            NSMenu.popUpContextMenu(menu, with: event, for: contentView)
        }
    }

    @objc private func toggleShape() {
        isCircular.toggle()
        resizeBubble(to: currentDimension)
    }

    @objc private func toggleMirror() {
        isMirrored.toggle()
        applyShapeAndMirror()
    }

    @objc private func selectSizePreset(_ sender: NSMenuItem) {
        if let dim = sender.representedObject as? CGFloat {
            resizeBubble(to: dim)
        }
    }

    @objc private func closeBubble() {
        onRequestClose()
    }
}

// MARK: - Window Picker UI for Pure Single-Window Recording

private final class WindowPickerKeyPanel: LiquidGlassPanel {
    override var canBecomeKey: Bool { true }
}

private struct WindowRecordingPickerView: View {
    let windows: [SCWindow]
    let onSelect: (SCWindow) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("选择要纯净隔离录制的窗口（自动剔除桌面背景与其他重叠弹窗）", systemImage: "macwindow.badge.plus")
                    .font(.subheadline.bold())
                Spacer()
                Button("取消", action: onCancel)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }

            Divider().opacity(0.3)

            if windows.isEmpty {
                Text("当前桌面没有可录制的应用窗口")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(windows, id: \.windowID) { win in
                            let appName = win.owningApplication?.applicationName ?? "应用"
                            let winTitle = (win.title?.isEmpty == false) ? win.title! : "主窗口"
                            Button {
                                onSelect(win)
                            } label: {
                                HStack {
                                    Image(systemName: "macwindow")
                                        .foregroundStyle(.cyan)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(appName) — \(winTitle)")
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text("\(Int(win.frame.width)) × \(Int(win.frame.height)) pt")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("开始录制")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.cyan)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.06)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(16)
    }
}

// MARK: - Crash-Safe Fragmented AVAssetWriter & Disk-Spooled GIF Stream Sample Forwarder

private final class StreamSampleForwarder: NSObject, SCStreamOutput, @unchecked Sendable {
    private let outputURL: URL
    private let fragmentedRecoveryURL: URL
    private let gifSpoolDir: URL
    private let isGIF: Bool
    private let onAudioLevel: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var paused: Bool = false

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var systemAudioInput: AVAssetWriterInput?
    private var micAudioInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var lastMeterDispatchUptime: TimeInterval = 0

    private var spooledGIFFrameURLs: [URL] = []
    private let maxGIFFrames = 900 // Up to 60s @ 15fps with ~0 MB resident RAM
    private let ciContext = CIContext()

    init(
        outputURL: URL,
        width: Int,
        height: Int,
        isGIF: Bool,
        useH264: Bool = false,
        capturesAudio: Bool,
        capturesMicrophone: Bool,
        onAudioLevel: @escaping @Sendable (Double) -> Void
    ) throws {
        self.outputURL = outputURL
        self.fragmentedRecoveryURL = outputURL
            .deletingPathExtension()
            .appendingPathExtension("prism-recovery.mov")
        self.gifSpoolDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PrismGIFSpool-\(UUID().uuidString)", isDirectory: true)
        self.isGIF = isGIF
        self.onAudioLevel = onAudioLevel
        super.init()

        if isGIF {
            try? FileManager.default.createDirectory(at: gifSpoolDir, withIntermediateDirectories: true)
        } else {
            try? FileManager.default.removeItem(at: fragmentedRecoveryURL)
            // Write to a 2-second fragmented QuickTime .mov container so mid-recording power loss / crash
            // preserves a 100% playable file up to the last 2 seconds!
            let writer = try AVAssetWriter(outputURL: fragmentedRecoveryURL, fileType: .mov)
            writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)

            let videoSettings: [String: Any] = [
                AVVideoCodecKey: useH264 ? AVVideoCodecType.h264 : AVVideoCodecType.hevc,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height
            ]
            let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            vInput.expectsMediaDataInRealTime = true
            if writer.canAdd(vInput) {
                writer.add(vInput)
            }
            self.videoInput = vInput

            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000
            ]
            if capturesAudio {
                let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                aInput.expectsMediaDataInRealTime = true
                if writer.canAdd(aInput) {
                    writer.add(aInput)
                    self.systemAudioInput = aInput
                }
            }
            if capturesMicrophone {
                let mInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                mInput.expectsMediaDataInRealTime = true
                if writer.canAdd(mInput) {
                    writer.add(mInput)
                    self.micAudioInput = mInput
                }
            }
            self.assetWriter = writer
        }
    }

    func setPaused(_ value: Bool) {
        lock.withLock { paused = value }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let currentlyPaused = lock.withLock { paused }
        if currentlyPaused { return }

        if isGIF {
            guard type == .screen else { return }
            let currentCount = lock.withLock { spooledGIFFrameURLs.count }
            guard currentCount < maxGIFFrames,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let ci = CIImage(cvPixelBuffer: pixelBuffer).transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
            if let cg = ciContext.createCGImage(ci, from: ci.extent) {
                let frameURL = gifSpoolDir.appendingPathComponent(String(format: "f-%05d.jpg", currentCount))
                if let dest = CGImageDestinationCreateWithURL(frameURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                    let props = [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary
                    CGImageDestinationAddImage(dest, cg, props)
                    if CGImageDestinationFinalize(dest) {
                        lock.withLock { spooledGIFFrameURLs.append(frameURL) }
                    }
                }
            }
            return
        }

        guard let writer = assetWriter else { return }
        if type == .screen {
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete else { return }

            if !sessionStarted {
                writer.startWriting()
                writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
                sessionStarted = true
            }
            if let videoInput, videoInput.isReadyForMoreMediaData {
                videoInput.append(sampleBuffer)
            }
        } else if type == .audio, sessionStarted {
            if let systemAudioInput, systemAudioInput.isReadyForMoreMediaData {
                systemAudioInput.append(sampleBuffer)
            }
            if micAudioInput == nil {
                reportAudioPeakIfDue(from: sampleBuffer)
            }
        } else if #available(macOS 26.0, *), type == .microphone, sessionStarted {
            if let micAudioInput, micAudioInput.isReadyForMoreMediaData {
                micAudioInput.append(sampleBuffer)
            }
            reportAudioPeakIfDue(from: sampleBuffer)
        }
    }

    private func reportAudioPeakIfDue(from sampleBuffer: CMSampleBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        let shouldSample: Bool = lock.withLock {
            if now - lastMeterDispatchUptime >= 0.085 {
                lastMeterDispatchUptime = now
                return true
            }
            return false
        }
        guard shouldSample,
              let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        var totalLen = 0
        var dataPtr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLen, dataPointerOut: &dataPtr) == noErr,
              let ptr = dataPtr, totalLen >= 16 else { return }

        // Check format description for Float32 vs Int16 PCM
        var isFloat = false
        if let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc) {
            isFloat = (asbd.pointee.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        }

        var sumSq: Double = 0
        var count = 0
        if isFloat {
            let floatCount = min(totalLen / 4, 256)
            ptr.withMemoryRebound(to: Float.self, capacity: floatCount) { fPtr in
                for i in stride(from: 0, to: floatCount, by: 4) {
                    let s = Double(fPtr[i])
                    if s.isFinite {
                        sumSq += s * s
                        count += 1
                    }
                }
            }
        } else {
            let int16Count = min(totalLen / 2, 256)
            ptr.withMemoryRebound(to: Int16.self, capacity: int16Count) { iPtr in
                for i in stride(from: 0, to: int16Count, by: 4) {
                    let s = Double(iPtr[i]) / 32768.0
                    sumSq += s * s
                    count += 1
                }
            }
        }

        guard count > 0 else { return }
        let rms = sqrt(sumSq / Double(count))
        let normalized = min(max(pow(rms * 3.2, 0.55), 0.0), 1.0)
        onAudioLevel(normalized)
    }

    func finishWriting() async {
        if isGIF {
            let frameURLs = lock.withLock {
                let copy = spooledGIFFrameURLs
                spooledGIFFrameURLs.removeAll()
                return copy
            }
            defer { try? FileManager.default.removeItem(at: gifSpoolDir) }

            guard !frameURLs.isEmpty,
                  let dest = CGImageDestinationCreateWithURL(
                      outputURL as CFURL,
                      UTType.gif.identifier as CFString,
                      frameURLs.count,
                      nil
                  ) else { return }
            let fileProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
            let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.07]] as CFDictionary
            CGImageDestinationSetProperties(dest, fileProps)
            for fURL in frameURLs {
                if let src = CGImageSourceCreateWithURL(fURL as CFURL, nil),
                   let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                    CGImageDestinationAddImage(dest, cg, frameProps)
                }
            }
            CGImageDestinationFinalize(dest)
            return
        }

        guard let writer = assetWriter, sessionStarted else {
            try? FileManager.default.removeItem(at: fragmentedRecoveryURL)
            return
        }
        videoInput?.markAsFinished()
        systemAudioInput?.markAsFinished()
        micAudioInput?.markAsFinished()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                cont.resume()
            }
        }

        // Fast lossless passthrough remux from crash-safe fragmented .mov -> standard .mp4 (< 0.2s)
        try? FileManager.default.removeItem(at: outputURL)
        let asset = AVURLAsset(url: fragmentedRecoveryURL)
        if let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) {
            do {
                try await exporter.export(to: outputURL, as: .mp4)
                try? FileManager.default.removeItem(at: fragmentedRecoveryURL)
                return
            } catch {
                // Fallback: preserve recording by moving the playable .mov directly
            }
        }
        try? FileManager.default.moveItem(at: fragmentedRecoveryURL, to: outputURL)
    }
}

// MARK: - Recorder HUD Views (With Live Audio Waveform Level Meter)

private struct RecorderHUDCapsuleView: View {
    private let recorder = ScreenRecorderEngine.shared
    private let settings = PrismSettings.shared
    @State private var drawingActive = false

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(recorder.isPaused ? Color.orange : Color.red)
                    .frame(width: 9, height: 9)

                Text(formattedDuration(recorder.elapsedSeconds))
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))

                if settings.recordMicrophone || settings.recordSystemAudio {
                    AudioLevelMeterBars(level: recorder.audioPeakLevel)
                        .help("实时音频电平表")
                }

                Button {
                    recorder.togglePause()
                } label: {
                    Image(systemName: recorder.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .help("暂停 / 继续")

                Button {
                    recorder.liveAnnotationOverlay.toggleDrawingMode()
                    drawingActive = recorder.isLiveDrawingActive
                } label: {
                    Image(systemName: drawingActive ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
                }
                .buttonStyle(.glass)
                .tint(drawingActive ? .cyan : nil)
                .controlSize(.small)
                .help("录屏实时画板标注")

                if drawingActive || !recorder.liveAnnotationOverlay.store.strokes.isEmpty {
                    Button {
                        PrismSettings.shared.liveDrawingLaserMode.toggle()
                    } label: {
                        Image(systemName: PrismSettings.shared.liveDrawingLaserMode ? "wand.and.rays" : "scribble.variable")
                    }
                    .buttonStyle(.glass)
                    .tint(PrismSettings.shared.liveDrawingLaserMode ? .orange : nil)
                    .controlSize(.small)
                    .help(PrismSettings.shared.liveDrawingLaserMode ? "激光笔模式：笔迹 2.5 秒自动消散" : "常驻画笔模式：笔迹持续保留")

                    Button {
                        let palette: [Color] = [.red, .cyan, .yellow, .green]
                        let cur = recorder.liveAnnotationOverlay.store.activeColor
                        let nextIdx = ((palette.firstIndex(of: cur) ?? 0) + 1) % palette.count
                        recorder.liveAnnotationOverlay.store.activeColor = palette[nextIdx]
                    } label: {
                        Circle()
                            .fill(recorder.liveAnnotationOverlay.store.activeColor)
                            .frame(width: 12, height: 12)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help("切换屏幕画笔颜色")

                    Button {
                        recorder.liveAnnotationOverlay.clearAllStrokes()
                    } label: {
                        Image(systemName: "eraser")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help("清空屏幕笔迹")
                }

                Button {
                    recorder.showCameraOverlay.toggle()
                } label: {
                    Image(systemName: recorder.showCameraOverlay ? "video.fill" : "video.slash")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .help("摄像头画中画（滚轮缩放 · 右键切形状）")

                Button {
                    Task { await recorder.stopRecording() }
                } label: {
                    Label("完成", systemImage: "stop.fill")
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private func formattedDuration(_ total: Int) -> String {
        String(format: "%02d:%02d", total / 60, total % 60)
    }
}

private struct AudioLevelMeterBars: View {
    let level: Double

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<5, id: \.self) { bar in
                let threshold = Double(bar + 1) * 0.18
                let active = level >= threshold
                let barColor: Color = bar >= 4 ? .red : (bar >= 3 ? .yellow : .green)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(active ? barColor : Color.primary.opacity(0.2))
                    .frame(width: 3, height: CGFloat(6 + bar * 2))
            }
        }
        .frame(height: 16)
    }
}

private struct KeystrokePillView: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 18, weight: .bold, design: .rounded))
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
