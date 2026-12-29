import AppKit
import AVFoundation
import AVKit
import ImageIO
import Observation
@preconcurrency import Speech
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 1. 3-2-1 Liquid Glass Countdown Overlay

@MainActor
public final class RecordingCountdownOverlay {
    private var panel: LiquidGlassPanel?

    public func run(seconds: Int) async {
        guard seconds > 0 else { return }
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 150, height: 150)
        let rect = NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)

        for remaining in stride(from: seconds, through: 1, by: -1) {
            if let panel {
                panel.updateContent {
                    CountdownDigitView(digit: remaining)
                }
            } else {
                let p = LiquidGlassPanel(
                    contentRect: rect,
                    cornerRadius: 36,
                    glassStyle: .regular,
                    activatesApp: false,
                    level: .screenSaver
                ) {
                    CountdownDigitView(digit: remaining)
                }
                p.ignoresMouseEvents = true
                panel = p
                p.orderFrontRegardless()
            }
            NSSound(named: "Tink")?.play()
            try? await Task.sleep(for: .seconds(1))
        }

        panel?.close()
        panel = nil
    }
}

private struct CountdownDigitView: View {
    let digit: Int

    var body: some View {
        VStack(spacing: 4) {
            Text("\(digit)")
                .font(.system(size: 72, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.cyan)
            Text("准备录屏")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 2. Mouse Click Ripple & Cursor Halo Overlay (Captured Live in Video)

@MainActor
@Observable
public final class MouseVisualFeedbackState {
    public struct Ripple: Identifiable {
        public let id = UUID()
        public let location: CGPoint
        public let color: Color
        public var progress: CGFloat = 0
    }

    public var ripples: [Ripple] = []
    public var cursorLocation: CGPoint = .zero
    public var showHalo: Bool = false
}

public struct RecordedClickEvent: Sendable {
    public let timestamp: TimeInterval
    public let normalizedPoint: CGPoint

    public init(timestamp: TimeInterval, normalizedPoint: CGPoint) {
        self.timestamp = timestamp
        self.normalizedPoint = normalizedPoint
    }
}

@MainActor
public final class MouseClickFeedbackOverlay {
    private var panel: NSPanel?
    private let state = MouseVisualFeedbackState()
    private var clickMonitor: Any?
    private var moveMonitor: Any?
    private var startTime: Date?
    private var activeCropRect: CGRect?
    private var screenBounds: CGRect = .zero
    public private(set) var recordedClicks: [RecordedClickEvent] = []

    public func start(showClicks: Bool, showHalo: Bool, cropRect: CGRect? = nil) {
        stop()
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        self.startTime = Date()
        self.activeCropRect = cropRect
        self.screenBounds = screen.frame
        self.recordedClicks = []
        state.showHalo = showHalo

        if showClicks || showHalo {
            let win = NSPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            win.isOpaque = false
            win.backgroundColor = .clear
            win.level = .screenSaver
            win.ignoresMouseEvents = true
            win.hasShadow = false
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            win.contentView = NSHostingView(rootView: MouseFeedbackCanvasView(state: state, screenHeight: screen.frame.height))
            panel = win
            win.orderFrontRegardless()
        }

        // Always monitor clicks during recording for Auto-Zoom timeline even if visual ripples are disabled
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                guard let self else { return }
                let loc = NSEvent.mouseLocation
                let localPt = CGPoint(x: loc.x - screen.frame.origin.x, y: screen.frame.maxY - loc.y)
                if showClicks {
                    let color: Color = (event.type == .rightMouseDown) ? .orange : .cyan
                    self.spawnRipple(at: localPt, color: color)
                }
                if let t0 = self.startTime {
                    let refRect = self.activeCropRect ?? CGRect(origin: .zero, size: screen.frame.size)
                    let nx = min(max((localPt.x - refRect.origin.x) / max(refRect.width, 1), 0), 1)
                    let ny = min(max((localPt.y - refRect.origin.y) / max(refRect.height, 1), 0), 1)
                    let ts = Date().timeIntervalSince(t0)
                    self.recordedClicks.append(RecordedClickEvent(timestamp: ts, normalizedPoint: CGPoint(x: nx, y: ny)))
                }
            }
        }

        if showHalo {
            moveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let loc = NSEvent.mouseLocation
                    self.state.cursorLocation = CGPoint(x: loc.x - screen.frame.origin.x, y: screen.frame.maxY - loc.y)
                }
            }
        }
    }

    private func spawnRipple(at point: CGPoint, color: Color) {
        let ripple = MouseVisualFeedbackState.Ripple(location: point, color: color)
        state.ripples.append(ripple)
        let id = ripple.id
        Task { @MainActor [weak self] in
            for step in 1...12 {
                try? await Task.sleep(for: .milliseconds(25))
                if let idx = self?.state.ripples.firstIndex(where: { $0.id == id }) {
                    self?.state.ripples[idx].progress = CGFloat(step) / 12.0
                }
            }
            self?.state.ripples.removeAll { $0.id == id }
        }
    }

    public func stopAndReturnClicks() -> [RecordedClickEvent] {
        let captured = recordedClicks
        stop()
        return captured
    }

    public func stop() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor); self.clickMonitor = nil }
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor); self.moveMonitor = nil }
        panel?.close()
        panel = nil
        state.ripples.removeAll()
        startTime = nil
    }
}

private struct MouseFeedbackCanvasView: View {
    let state: MouseVisualFeedbackState
    let screenHeight: CGFloat

    var body: some View {
        Canvas { ctx, _ in
            if state.showHalo && state.cursorLocation != .zero {
                let r: CGFloat = 24
                let haloRect = CGRect(x: state.cursorLocation.x - r, y: state.cursorLocation.y - r, width: r * 2, height: r * 2)
                ctx.fill(Path(ellipseIn: haloRect), with: .color(.yellow.opacity(0.24)))
                ctx.stroke(Path(ellipseIn: haloRect), with: .color(.yellow.opacity(0.75)), lineWidth: 2)
            }

            for ripple in state.ripples {
                let radius = 10 + ripple.progress * 28
                let alpha = max(1.0 - ripple.progress, 0)
                let rect = CGRect(x: ripple.location.x - radius, y: ripple.location.y - radius, width: radius * 2, height: radius * 2)
                ctx.stroke(Path(ellipseIn: rect), with: .color(ripple.color.opacity(alpha)), lineWidth: 3.0 * (1.0 - ripple.progress * 0.5))
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - 3. Live Video Annotation Drawing Overlay (Persistent Pen + 3-Second Ephemeral Laser Mode)

@MainActor
@Observable
public final class LiveVideoAnnotationStore {
    public struct Stroke: Identifiable {
        public let id = UUID()
        public var points: [CGPoint]
        public var color: Color
        public var lineWidth: CGFloat
        public var opacity: Double = 1.0
    }

    public var strokes: [Stroke] = []
    public var activeColor: Color = .red
    public var lineWidth: CGFloat = 5

    public func appendStroke(_ stroke: Stroke, laserFade: Bool) {
        strokes.append(stroke)
        guard laserFade else { return }
        let id = stroke.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            for step in 1...14 {
                try? await Task.sleep(for: .milliseconds(100))
                if let idx = self?.strokes.firstIndex(where: { $0.id == id }) {
                    self?.strokes[idx].opacity = max(1.0 - Double(step) / 14.0, 0)
                }
            }
            self?.strokes.removeAll { $0.id == id }
        }
    }
}

@MainActor
public final class LiveVideoAnnotationOverlay {
    private var panel: NSPanel?
    public let store = LiveVideoAnnotationStore()
    public private(set) var isDrawingModeActive: Bool = false

    public func toggleDrawingMode() {
        if isDrawingModeActive {
            setInteractive(false)
        } else {
            ensureWindowVisible()
            setInteractive(true)
        }
    }

    public func clearAllStrokes() {
        store.strokes.removeAll()
    }

    public func teardown() {
        isDrawingModeActive = false
        store.strokes.removeAll()
        panel?.close()
        panel = nil
    }

    private func ensureWindowVisible() {
        guard panel == nil, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let win = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.level = .floating
        win.hasShadow = false
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.contentView = NSHostingView(rootView: LiveDrawingCanvasView(store: store))
        panel = win
        win.orderFrontRegardless()
    }

    private func setInteractive(_ interactive: Bool) {
        isDrawingModeActive = interactive
        panel?.ignoresMouseEvents = !interactive
    }
}

private struct LiveDrawingCanvasView: View {
    let store: LiveVideoAnnotationStore
    @State private var currentStroke: LiveVideoAnnotationStore.Stroke?

    var body: some View {
        Canvas { ctx, _ in
            for stroke in store.strokes + (currentStroke.map { [$0] } ?? []) {
                guard stroke.points.count >= 2 else { continue }
                var path = Path()
                path.move(to: stroke.points[0])
                for pt in stroke.points.dropFirst() {
                    path.addLine(to: pt)
                }
                ctx.stroke(
                    path,
                    with: .color(stroke.color.opacity(stroke.opacity)),
                    style: StrokeStyle(lineWidth: stroke.lineWidth, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if currentStroke == nil {
                        currentStroke = LiveVideoAnnotationStore.Stroke(
                            points: [value.startLocation, value.location],
                            color: store.activeColor,
                            lineWidth: store.lineWidth
                        )
                    } else {
                        currentStroke?.points.append(value.location)
                    }
                }
                .onEnded { _ in
                    if let finalized = currentStroke {
                        store.appendStroke(finalized, laserFade: PrismSettings.shared.liveDrawingLaserMode)
                    }
                    currentStroke = nil
                }
        )
        .ignoresSafeArea()
    }
}

// MARK: - 4. Post-Recording Preview, Trim & MP4/GIF Export Studio

@MainActor
public final class RecordingTrimStudioCoordinator {
    public static let shared = RecordingTrimStudioCoordinator()

    private var openWindows: [NSWindow] = []

    private init() {}

    public func openStudio(for videoURL: URL, clickEvents: [RecordedClickEvent] = []) {
        let view = RecordingTrimStudioView(videoURL: videoURL, clickEvents: clickEvents)
        let vc = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: vc)
        win.title = "Prism 录屏剪辑、Auto-Zoom 与 GIF 导出 — \(videoURL.lastPathComponent)"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        win.setContentSize(NSSize(width: 920, height: 640))
        win.center()
        win.setFrameAutosaveName("PrismRecordingTrimStudioWindow")
        openWindows.append(win)
        DockPolicyCoordinator.shared.registerRegularWindow(win)
    }
}

private struct RecordingTrimStudioView: View {
    let videoURL: URL
    let clickEvents: [RecordedClickEvent]

    @State private var player: AVPlayer
    @State private var totalSeconds: Double = 10
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 10
    @State private var gifFPS: Double = 12
    @State private var enableAutoZoom: Bool
    @State private var zoomScale: Double = PrismSettings.shared.autoZoomScale
    @State private var audioTrackCount: Int = 0
    @State private var track0Gain: Double = 1.0
    @State private var track1Gain: Double = 1.0
    @State private var isExporting: Bool = false
    @State private var statusMessage: String?

    init(videoURL: URL, clickEvents: [RecordedClickEvent]) {
        self.videoURL = videoURL
        self.clickEvents = clickEvents
        _player = State(initialValue: AVPlayer(url: videoURL))
        _enableAutoZoom = State(initialValue: PrismSettings.shared.enableAutoZoomOnRecordingClick && !clickEvents.isEmpty)
    }

    var body: some View {
        VStack(spacing: 14) {
            VideoPlayerViewBridge(player: player)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 10) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("入点裁剪: \(String(format: "%.1fs", trimStart))").font(.caption.monospacedDigit())
                        Slider(value: $trimStart, in: 0...max(trimEnd - 0.5, 0.5))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("出点裁剪: \(String(format: "%.1fs", trimEnd)) / \(String(format: "%.1fs", totalSeconds))").font(.caption.monospacedDigit())
                        Slider(value: $trimEnd, in: min(trimStart + 0.5, totalSeconds)...max(totalSeconds, 1))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("GIF 帧率: \(Int(gifFPS)) FPS").font(.caption.monospacedDigit())
                        Slider(value: $gifFPS, in: 8...24, step: 2)
                            .frame(width: 110)
                    }
                }

                HStack(spacing: 14) {
                    Toggle("点击自动平滑缩放 (已记录 \(clickEvents.count) 次点击)", isOn: $enableAutoZoom)
                        .font(.caption.weight(.medium))
                        .disabled(clickEvents.isEmpty)

                    if enableAutoZoom {
                        HStack(spacing: 6) {
                            Text("倍率 \(String(format: "%.2fx", zoomScale))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Slider(value: $zoomScale, in: 1.25...2.2, step: 0.05)
                                .frame(width: 96)
                        }
                    }

                    if audioTrackCount >= 1 {
                        HStack(spacing: 5) {
                            Image(systemName: "speaker.wave.2.fill").font(.caption)
                            Text("音轨1 \(Int(track0Gain * 100))%").font(.caption2.monospacedDigit())
                            Slider(value: $track0Gain, in: 0...1.5).frame(width: 80)
                        }
                    }
                    if audioTrackCount >= 2 {
                        HStack(spacing: 5) {
                            Image(systemName: "mic.fill").font(.caption)
                            Text("麦克风 \(Int(track1Gain * 100))%").font(.caption2.monospacedDigit())
                            Slider(value: $track1Gain, in: 0...1.5).frame(width: 80)
                        }
                    }

                    Spacer()
                }

                HStack(spacing: 10) {
                    Button("在访达中显示原视频") {
                        NSWorkspace.shared.activateFileViewerSelecting([videoURL])
                    }
                    .buttonStyle(.glass)

                    Button {
                        exportOfflineSRTSubtitles()
                    } label: {
                        Label("离线生成 .srt 字幕", systemImage: "captions.bubble")
                    }
                    .buttonStyle(.glass)
                    .disabled(isExporting || audioTrackCount == 0)

                    Spacer()

                    if isExporting {
                        ProgressView().controlSize(.small)
                    }

                    if let statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Button("导出裁剪后 GIF") {
                        exportTrimmedGIF()
                    }
                    .buttonStyle(.glass)
                    .disabled(isExporting)

                    Button(enableAutoZoom ? "导出 Auto-Zoom MP4" : "导出裁剪后 MP4") {
                        exportTrimmedMP4()
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(isExporting)
                }
            }
            .padding(14)
            .prismGlassCard(cornerRadius: 16)
        }
        .padding(16)
        .task {
            let asset = AVURLAsset(url: videoURL)
            if let duration = try? await asset.load(.duration) {
                let secs = max(CMTimeGetSeconds(duration), 1.0)
                totalSeconds = secs
                trimEnd = secs
            }
            if let aTracks = try? await asset.loadTracks(withMediaType: .audio) {
                audioTrackCount = aTracks.count
            }
        }
    }

    private func exportTrimmedMP4() {
        let save = NSSavePanel()
        save.allowedContentTypes = [.mpeg4Movie]
        let suffix = enableAutoZoom ? "-AutoZoom.mp4" : "-Trimmed.mp4"
        save.nameFieldStringValue = "\(videoURL.deletingPathExtension().lastPathComponent)\(suffix)"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        isExporting = true
        statusMessage = enableAutoZoom ? "正在渲染点击平滑缩放 (Auto-Zoom) MP4..." : "正在导出 MP4..."
        let start = CMTime(seconds: trimStart, preferredTimescale: 600)
        let end = CMTime(seconds: trimEnd, preferredTimescale: 600)
        let range = CMTimeRange(start: start, duration: CMTimeSubtract(end, start))
        let useZoom = enableAutoZoom && !clickEvents.isEmpty
        let customAudioGain = abs(track0Gain - 1.0) > 0.01 || abs(track1Gain - 1.0) > 0.01
        let scaleFactor = CGFloat(zoomScale)
        let clicks = clickEvents
        let tStart = trimStart
        let tEnd = trimEnd
        let g0 = Float(min(max(track0Gain, 0), 1.5))
        let g1 = Float(min(max(track1Gain, 0), 1.5))

        Task { @MainActor in
            defer { isExporting = false }
            try? FileManager.default.removeItem(at: outURL)
            let asset = AVURLAsset(url: videoURL)

            let preset = (useZoom || customAudioGain) ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
                statusMessage = "无法创建导出会话"
                return
            }
            session.timeRange = range

            if customAudioGain, let aTracks = try? await asset.loadTracks(withMediaType: .audio), !aTracks.isEmpty {
                let mix = AVMutableAudioMix()
                var paramsList: [AVAudioMixInputParameters] = []
                for (idx, tr) in aTracks.enumerated() {
                    let p = AVMutableAudioMixInputParameters(track: tr)
                    p.setVolume(idx == 0 ? g0 : g1, at: .zero)
                    paramsList.append(p)
                }
                mix.inputParameters = paramsList
                session.audioMix = mix
            }

            if useZoom, let videoTrack = try? await asset.loadTracks(withMediaType: .video).first {
                let naturalSize = (try? await videoTrack.load(.naturalSize)) ?? CGSize(width: 1920, height: 1080)
                let composition = buildAutoZoomVideoComposition(
                    track: videoTrack,
                    naturalSize: naturalSize,
                    duration: end,
                    trimStart: tStart,
                    trimEnd: tEnd,
                    clicks: clicks,
                    zoomScale: scaleFactor
                )
                session.videoComposition = composition
            }

            do {
                try await session.export(to: outURL, as: .mp4)
                statusMessage = "已导出 \(outURL.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([outURL])
            } catch {
                statusMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    private func exportOfflineSRTSubtitles() {
        let save = NSSavePanel()
        save.nameFieldStringValue = "\(videoURL.deletingPathExtension().lastPathComponent).srt"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        isExporting = true
        statusMessage = "正在调用本机 Speech 离线识别语音并生成 .srt 字幕..."
        let srcURL = videoURL

        Task { @MainActor in
            defer { isExporting = false }
            let authorized = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                SFSpeechRecognizer.requestAuthorization { status in
                    cont.resume(returning: status == .authorized)
                }
            }
            guard authorized else {
                statusMessage = "未授予语音识别权限，请在系统设置开启后重试"
                return
            }

            do {
                let srtContent = try await Self.transcribeURLToSRT(url: srcURL)
                guard !srtContent.isEmpty else {
                    statusMessage = "视频音轨中未识别到清晰人声"
                    return
                }
                try srtContent.write(to: outURL, atomically: true, encoding: .utf8)
                statusMessage = "已生成字幕 \(outURL.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([outURL])
            } catch {
                statusMessage = "语音转字幕失败：\(error.localizedDescription)"
            }
        }
    }

    private nonisolated static func transcribeURLToSRT(url: URL) async throws -> String {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else {
            throw NSError(domain: "PrismSpeech", code: 1, userInfo: [NSLocalizedDescriptionKey: "本机语音识别引擎当前不可用"])
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        request.shouldReportPartialResults = false

        return try await withCheckedThrowingContinuation { cont in
            final class ResumeGuard: @unchecked Sendable {
                private let lock = NSLock()
                private var resumed = false
                func tryConsume() -> Bool {
                    lock.withLock {
                        if resumed { return false }
                        resumed = true
                        return true
                    }
                }
            }
            let once = ResumeGuard()
            _ = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    if once.tryConsume() { cont.resume(throwing: error) }
                    return
                }
                guard let result, result.isFinal else { return }
                guard once.tryConsume() else { return }

                let segments = result.bestTranscription.segments
                var cues: [(start: TimeInterval, end: TimeInterval, text: String)] = []
                var curStart: TimeInterval = 0
                var curEnd: TimeInterval = 0
                var curText = ""

                for seg in segments {
                    let segEnd = seg.timestamp + max(seg.duration, 0.25)
                    if curText.isEmpty {
                        curStart = seg.timestamp
                        curEnd = segEnd
                        curText = seg.substring
                    } else if (segEnd - curStart <= 4.2) && (curText.count + seg.substring.count <= 24) {
                        let sep = (curText.last?.isASCII == true && seg.substring.first?.isASCII == true) ? " " : ""
                        curText += sep + seg.substring
                        curEnd = segEnd
                    } else {
                        cues.append((curStart, max(curEnd, curStart + 0.6), curText))
                        curStart = seg.timestamp
                        curEnd = segEnd
                        curText = seg.substring
                    }
                }
                if !curText.isEmpty {
                    cues.append((curStart, max(curEnd, curStart + 0.8), curText))
                }

                let formatted = cues.enumerated().map { idx, cue in
                    "\(idx + 1)\n\(formatSRTTimestamp(cue.start)) --> \(formatSRTTimestamp(cue.end))\n\(cue.text)\n"
                }.joined(separator: "\n")
                cont.resume(returning: formatted)
            }
        }
    }

    private nonisolated static func formatSRTTimestamp(_ seconds: TimeInterval) -> String {
        let totalMS = max(Int((seconds * 1000).rounded()), 0)
        let hrs = totalMS / 3_600_000
        let mins = (totalMS % 3_600_000) / 60_000
        let secs = (totalMS % 60_000) / 1000
        let ms = totalMS % 1000
        return String(format: "%02d:%02d:%02d,%03d", hrs, mins, secs, ms)
    }

    private func buildAutoZoomVideoComposition(
        track: AVAssetTrack,
        naturalSize: CGSize,
        duration: CMTime,
        trimStart: Double,
        trimEnd: Double,
        clicks: [RecordedClickEvent],
        zoomScale: CGFloat
    ) -> AVVideoComposition {
        var layerConfig = AVVideoCompositionLayerInstruction.Configuration(assetTrack: track)
        let identity = CGAffineTransform.identity

        // Filter clicks spaced at least 1.8s apart so zoom animations never overlap
        var filtered: [RecordedClickEvent] = []
        for c in clicks where c.timestamp >= trimStart + 0.15 && c.timestamp <= trimEnd - 0.5 {
            if let last = filtered.last, c.timestamp - last.timestamp < 1.8 {
                continue
            }
            filtered.append(c)
        }

        let rampIn: Double = 0.28
        let hold: Double = 0.85
        let rampOut: Double = 0.35
        let easeSteps = 10

        for click in filtered {
            let t0 = max(click.timestamp - 0.05, trimStart)
            let tInEnd = t0 + rampIn
            let tHoldEnd = min(tInEnd + hold, trimEnd - rampOut)
            let tOutEnd = min(tHoldEnd + rampOut, trimEnd)
            guard tHoldEnd > tInEnd && tOutEnd > tHoldEnd else { continue }

            let focusX = click.normalizedPoint.x * naturalSize.width
            let focusY = click.normalizedPoint.y * naturalSize.height
            let rawTx = naturalSize.width / 2 - focusX * zoomScale
            let rawTy = naturalSize.height / 2 - focusY * zoomScale
            // Clamp translation so zoomed frame never exposes black borders
            let minTx = naturalSize.width * (1 - zoomScale)
            let minTy = naturalSize.height * (1 - zoomScale)
            let clampedTx = min(max(rawTx, minTx), 0)
            let clampedTy = min(max(rawTy, minTy), 0)

            // Smooth cosine ease-in keyframes
            for step in 0...easeSteps {
                let u = Double(step) / Double(easeSteps)
                let ease = 0.5 * (1.0 - cos(Double.pi * u))
                let s = 1.0 + (Double(zoomScale) - 1.0) * ease
                let tx = Double(clampedTx) * ease
                let ty = Double(clampedTy) * ease
                let xf = CGAffineTransform(translationX: tx, y: ty).scaledBy(x: s, y: s)
                let time = CMTime(seconds: t0 + rampIn * u, preferredTimescale: 600)
                layerConfig.setTransform(xf, at: time)
            }

            // Smooth cosine ease-out keyframes back to 1.0x identity
            for step in 1...easeSteps {
                let u = Double(step) / Double(easeSteps)
                let ease = 0.5 * (1.0 + cos(Double.pi * u))
                let s = 1.0 + (Double(zoomScale) - 1.0) * ease
                let tx = Double(clampedTx) * ease
                let ty = Double(clampedTy) * ease
                let xf = (step == easeSteps)
                    ? identity
                    : CGAffineTransform(translationX: tx, y: ty).scaledBy(x: s, y: s)
                let time = CMTime(seconds: tHoldEnd + rampOut * u, preferredTimescale: 600)
                layerConfig.setTransform(xf, at: time)
            }
        }

        let layerInst = AVVideoCompositionLayerInstruction(configuration: layerConfig)
        var instConfig = AVVideoCompositionInstruction.Configuration()
        instConfig.timeRange = CMTimeRange(start: .zero, duration: duration)
        instConfig.layerInstructions = [layerInst]
        let instruction = AVVideoCompositionInstruction(configuration: instConfig)

        var config = AVVideoComposition.Configuration()
        config.renderSize = naturalSize
        config.frameDuration = CMTime(value: 1, timescale: 60)
        config.instructions = [instruction]
        return AVVideoComposition(configuration: config)
    }

    private func exportTrimmedGIF() {
        let save = NSSavePanel()
        save.allowedContentTypes = [.gif]
        save.nameFieldStringValue = "\(videoURL.deletingPathExtension().lastPathComponent).gif"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        isExporting = true
        statusMessage = "正在逐帧生成高压缩 GIF..."
        let startSec = trimStart
        let endSec = trimEnd
        let fps = gifFPS

        Task { @MainActor in
            defer { isExporting = false }
            let asset = AVURLAsset(url: videoURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 960, height: 960)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero

            let step = 1.0 / fps
            var times: [CMTime] = []
            var t = startSec
            while t <= endSec && times.count < 360 {
                times.append(CMTime(seconds: t, preferredTimescale: 600))
                t += step
            }

            var frames: [CGImage] = []
            for cmTime in times {
                if let (cg, _) = try? await generator.image(at: cmTime) {
                    frames.append(cg)
                }
            }

            guard !frames.isEmpty,
                  let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else {
                statusMessage = "生成 GIF 失败"
                return
            }
            let fileProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
            let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: step]] as CFDictionary
            CGImageDestinationSetProperties(dest, fileProps)
            for f in frames {
                CGImageDestinationAddImage(dest, f, frameProps)
            }
            CGImageDestinationFinalize(dest)
            statusMessage = "已导出 GIF（\(frames.count) 帧）"
            NSWorkspace.shared.activateFileViewerSelecting([outURL])
        }
    }
}

private struct VideoPlayerViewBridge: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
