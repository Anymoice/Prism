import AppKit
import AVFoundation
import CoreGraphics
import ImageIO
import Observation
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

/// High-definition macOS 26+ Screen Recorder powered by `ScreenCaptureKit` (`SCStream`) + `AVAssetWriter`.
/// Supports driverless system audio capture, microphone track, invisible Liquid Glass HUD capsule,
/// circular Camera PiP overlay, Keystroke HUD capsule, and MP4 / Animated GIF export.
@MainActor
@Observable
public final class ScreenRecorderEngine: NSObject {
    public static let shared = ScreenRecorderEngine()

    public enum OutputFormat: String, CaseIterable, Sendable {
        case mp4 = "MP4 (HEVC 60fps)"
        case gif = "GIF 动图"
    }

    public private(set) var isRecording: Bool = false
    public private(set) var isPaused: Bool = false
    public private(set) var elapsedSeconds: Int = 0
    public var selectedFormat: OutputFormat = .mp4
    public var showCameraOverlay: Bool = false {
        didSet { syncCameraOverlay() }
    }
    public var isLiveDrawingActive: Bool {
        liveAnnotationOverlay.isDrawingModeActive
    }

    private var scStream: SCStream?
    private var streamDelegateProxy: StreamSampleForwarder?
    private var hudPanel: LiquidGlassPanel?
    private var cameraPanel: NSPanel?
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
                cropRect: cropRect
            )
            if showCameraOverlay {
                syncCameraOverlay()
            }
            if settings.showKeystrokeHUDDuringRecording {
                installKeystrokeHUDIfPermitted()
            }

            let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = shareable.displays.first else { return }

            let hudWindowNumber = hudPanel?.windowNumber
            let excludedWindows = shareable.windows.filter { win in
                if let hudWindowNumber, Int(win.windowID) == hudWindowNumber {
                    return true
                }
                return false
            }

            let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
            let config = SCStreamConfiguration()
            let scale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2.0

            if let cropRect {
                config.sourceRect = cropRect
                config.width = max(Int(cropRect.width * scale) & ~1, 2)
                config.height = max(Int(cropRect.height * scale) & ~1, 2)
            } else {
                config.width = max(Int(CGFloat(display.width) * scale) & ~1, 2)
                config.height = max(Int(CGFloat(display.height) * scale) & ~1, 2)
            }

            let fps = selectedFormat == .gif ? 15 : max(settings.recorderFPS, 30)
            config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
            config.showsCursor = true
            config.capturesAudio = (selectedFormat == .mp4) && settings.recordSystemAudio
            config.sampleRate = 48_000
            config.channelCount = 2
            if #available(macOS 26.0, *) {
                config.captureMicrophone = (selectedFormat == .mp4) && settings.recordMicrophone
            }

            let forwarder = try StreamSampleForwarder(
                outputURL: outURL,
                width: config.width,
                height: config.height,
                isGIF: selectedFormat == .gif,
                useH264: settings.recorderCodec == .h264,
                capturesAudio: config.capturesAudio,
                capturesMicrophone: (selectedFormat == .mp4) && settings.recordMicrophone
            )
            self.streamDelegateProxy = forwarder

            let stream = SCStream(filter: filter, configuration: config, delegate: nil)
            let queue = DispatchQueue(label: "com.anymoice.prism.recorder.writer", qos: .userInitiated)
            try stream.addStreamOutput(forwarder, type: .screen, sampleHandlerQueue: queue)
            if config.capturesAudio {
                try? stream.addStreamOutput(forwarder, type: .audio, sampleHandlerQueue: queue)
            }
            if #available(macOS 26.0, *), config.captureMicrophone {
                try? stream.addStreamOutput(forwarder, type: .microphone, sampleHandlerQueue: queue)
            }

            try await stream.startCapture()
            self.scStream = stream
            self.isRecording = true
            self.isPaused = false
            self.elapsedSeconds = 0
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
            }
        }
    }

    // MARK: - Invisible Liquid Glass Recorder Capsule HUD

    private func presentRecorderHUD() {
        hudPanel?.close()
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = NSRect(x: screen.midX - 185, y: screen.maxY - 64, width: 370, height: 48)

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

    // MARK: - Circular Liquid Glass Camera PiP Overlay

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
        session.sessionPreset = .medium
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let diameter: CGFloat = 156
        let rect = NSRect(x: screen.minX + 28, y: screen.minY + 28, width: diameter, height: diameter)

        let panel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let glassRing = NSGlassEffectView(frame: NSRect(origin: .zero, size: rect.size))
        glassRing.cornerRadius = diameter / 2
        glassRing.style = .clear

        let previewContainer = NSView(frame: NSRect(origin: .zero, size: rect.size).insetBy(dx: 5, dy: 5))
        previewContainer.wantsLayer = true
        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.frame = previewContainer.bounds
        previewLayer.cornerRadius = (diameter - 10) / 2
        previewLayer.masksToBounds = true
        previewContainer.layer?.addSublayer(previewLayer)

        glassRing.contentView = previewContainer
        panel.contentView = glassRing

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

// MARK: - Background AVAssetWriter & GIF Stream Sample Forwarder

private final class StreamSampleForwarder: NSObject, SCStreamOutput, @unchecked Sendable {
    private let outputURL: URL
    private let isGIF: Bool
    private let lock = NSLock()
    private var paused: Bool = false

    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var systemAudioInput: AVAssetWriterInput?
    private var micAudioInput: AVAssetWriterInput?
    private var sessionStarted = false

    private var gifFrames: [CGImage] = []
    private let ciContext = CIContext()

    init(
        outputURL: URL,
        width: Int,
        height: Int,
        isGIF: Bool,
        useH264: Bool = false,
        capturesAudio: Bool,
        capturesMicrophone: Bool
    ) throws {
        self.outputURL = outputURL
        self.isGIF = isGIF
        super.init()

        if !isGIF {
            let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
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
        lock.lock()
        paused = value
        lock.unlock()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        lock.lock()
        let currentlyPaused = paused
        lock.unlock()
        if currentlyPaused { return }

        if isGIF {
            guard type == .screen,
                  gifFrames.count < 450,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let ci = CIImage(cvPixelBuffer: pixelBuffer).transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
            if let cg = ciContext.createCGImage(ci, from: ci.extent) {
                lock.lock()
                gifFrames.append(cg)
                lock.unlock()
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
        } else if #available(macOS 26.0, *), type == .microphone, sessionStarted {
            if let micAudioInput, micAudioInput.isReadyForMoreMediaData {
                micAudioInput.append(sampleBuffer)
            }
        }
    }

    private func drainGIFFrames() -> [CGImage] {
        lock.withLock {
            let frames = gifFrames
            gifFrames.removeAll()
            return frames
        }
    }

    func finishWriting() async {
        if isGIF {
            let frames = drainGIFFrames()
            guard !frames.isEmpty,
                  let dest = CGImageDestinationCreateWithURL(
                      outputURL as CFURL,
                      UTType.gif.identifier as CFString,
                      frames.count,
                      nil
                  ) else { return }
            let fileProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
            let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.07]] as CFDictionary
            CGImageDestinationSetProperties(dest, fileProps)
            for frame in frames {
                CGImageDestinationAddImage(dest, frame, frameProps)
            }
            CGImageDestinationFinalize(dest)
            return
        }

        guard let writer = assetWriter, sessionStarted else { return }
        videoInput?.markAsFinished()
        systemAudioInput?.markAsFinished()
        micAudioInput?.markAsFinished()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                cont.resume()
            }
        }
    }
}

// MARK: - Recorder HUD Views

private struct RecorderHUDCapsuleView: View {
    private let recorder = ScreenRecorderEngine.shared
    @State private var drawingActive = false

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(recorder.isPaused ? Color.orange : Color.red)
                    .frame(width: 9, height: 9)

                Text(formattedDuration(recorder.elapsedSeconds))
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))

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
                .help("摄像头画中画")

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
