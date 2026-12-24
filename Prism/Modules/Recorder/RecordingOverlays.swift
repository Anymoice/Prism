import AppKit
import AVFoundation
import AVKit
import ImageIO
import Observation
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

@MainActor
public final class MouseClickFeedbackOverlay {
    private var panel: NSPanel?
    private let state = MouseVisualFeedbackState()
    private var clickMonitor: Any?
    private var moveMonitor: Any?

    public func start(showClicks: Bool, showHalo: Bool) {
        stop()
        guard showClicks || showHalo else { return }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        state.showHalo = showHalo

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

        if showClicks {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                Task { @MainActor in
                    guard let self else { return }
                    let loc = NSEvent.mouseLocation
                    let localPt = CGPoint(x: loc.x - screen.frame.origin.x, y: screen.frame.maxY - loc.y)
                    let color: Color = (event.type == .rightMouseDown) ? .orange : .cyan
                    self.spawnRipple(at: localPt, color: color)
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

    public func stop() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor); self.clickMonitor = nil }
        if let moveMonitor { NSEvent.removeMonitor(moveMonitor); self.moveMonitor = nil }
        panel?.close()
        panel = nil
        state.ripples.removeAll()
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

// MARK: - 3. Live Video Annotation Drawing Overlay (Draw Directly on Screen While Recording!)

@MainActor
@Observable
public final class LiveVideoAnnotationStore {
    public struct Stroke: Identifiable {
        public let id = UUID()
        public var points: [CGPoint]
        public var color: Color
        public var lineWidth: CGFloat
    }

    public var strokes: [Stroke] = []
    public var activeColor: Color = .red
    public var lineWidth: CGFloat = 5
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
                    with: .color(stroke.color),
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
                        store.strokes.append(finalized)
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

    public func openStudio(for videoURL: URL) {
        let view = RecordingTrimStudioView(videoURL: videoURL)
        let vc = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: vc)
        win.title = "Prism 录屏剪辑与 GIF 导出 — \(videoURL.lastPathComponent)"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        win.setContentSize(NSSize(width: 900, height: 620))
        win.center()
        openWindows.append(win)
        DockPolicyCoordinator.shared.registerRegularWindow(win)
    }
}

private struct RecordingTrimStudioView: View {
    let videoURL: URL

    @State private var player: AVPlayer
    @State private var totalSeconds: Double = 10
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 10
    @State private var gifFPS: Double = 12
    @State private var isExporting: Bool = false
    @State private var statusMessage: String?

    init(videoURL: URL) {
        self.videoURL = videoURL
        _player = State(initialValue: AVPlayer(url: videoURL))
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
                            .frame(width: 120)
                    }
                }

                HStack(spacing: 10) {
                    Button("在访达中显示原视频") {
                        NSWorkspace.shared.activateFileViewerSelecting([videoURL])
                    }
                    .buttonStyle(.glass)

                    Spacer()

                    if isExporting {
                        ProgressView().controlSize(.small)
                    }

                    if let statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button("导出裁剪后 GIF") {
                        exportTrimmedGIF()
                    }
                    .buttonStyle(.glass)
                    .disabled(isExporting)

                    Button("导出裁剪后 MP4") {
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
        }
    }

    private func exportTrimmedMP4() {
        let save = NSSavePanel()
        save.allowedContentTypes = [.mpeg4Movie]
        save.nameFieldStringValue = "\(videoURL.deletingPathExtension().lastPathComponent)-Trimmed.mp4"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        isExporting = true
        statusMessage = "正在硬件无损裁剪导出 MP4..."
        let start = CMTime(seconds: trimStart, preferredTimescale: 600)
        let end = CMTime(seconds: trimEnd, preferredTimescale: 600)
        let range = CMTimeRange(start: start, end: end)

        Task { @MainActor in
            defer { isExporting = false }
            try? FileManager.default.removeItem(at: outURL)
            let asset = AVURLAsset(url: videoURL)
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
                statusMessage = "无法创建导出会话"
                return
            }
            session.timeRange = range
            do {
                try await session.export(to: outURL, as: .mp4)
                statusMessage = "已导出 \(outURL.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([outURL])
            } catch {
                statusMessage = "导出失败：\(error.localizedDescription)"
            }
        }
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
