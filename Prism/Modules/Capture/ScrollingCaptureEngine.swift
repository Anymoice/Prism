import AppKit
import CoreGraphics
import Observation
import ScreenCaptureKit
import SwiftUI

/// 1Capture-parity Vertical & Horizontal Scrolling Screenshot Engine.
/// Captures frames from `ScreenCaptureKit` inside the selected screen region while auto-scrolling
/// (via `CGEvent` scroll wheel) or following manual user scrolling, then stitches frames seamlessly
/// by matching pixel-strip overlaps.
@MainActor
@Observable
public final class ScrollingCaptureEngine {
    public static let shared = ScrollingCaptureEngine()

    public enum Direction: String, CaseIterable, Identifiable, Sendable {
        case vertical = "垂直长截图"
        case horizontal = "水平长截图"

        public var id: String { rawValue }
    }

    public private(set) var isCapturing: Bool = false
    public var direction: Direction = .vertical
    public var autoScrollEnabled: Bool = true
    public private(set) var frameCount: Int = 0
    public private(set) var stitchedPreview: NSImage?
    public private(set) var stitchedPixelSize: CGSize = .zero

    private var stitchedCGImage: CGImage?
    private var captureTask: Task<Void, Never>?
    private var hudPanel: LiquidGlassPanel?
    private var frameBorderPanel: NSPanel?
    private var targetRegionInScreenPoints: CGRect = .zero
    private var onCompleteCallback: ((CGImage?) -> Void)?

    private init() {}

    public func start(
        regionInScreenPoints: CGRect,
        direction: Direction = .vertical,
        onComplete: @escaping (CGImage?) -> Void
    ) {
        stopAndCancel()
        self.direction = direction
        self.targetRegionInScreenPoints = regionInScreenPoints
        self.onCompleteCallback = onComplete
        self.stitchedCGImage = nil
        self.stitchedPreview = nil
        self.stitchedPixelSize = .zero
        self.frameCount = 0
        self.isCapturing = true

        presentRegionBorderOverlay(region: regionInScreenPoints)
        presentScrollingHUD(near: regionInScreenPoints)

        captureTask = Task { @MainActor [weak self] in
            await self?.runCaptureLoop()
        }
    }

    public func finishAndDeliver() {
        captureTask?.cancel()
        captureTask = nil
        isCapturing = false
        let finalImage = stitchedCGImage
        let callback = onCompleteCallback
        cleanupUI()
        callback?(finalImage)
    }

    public func stopAndCancel() {
        captureTask?.cancel()
        captureTask = nil
        isCapturing = false
        stitchedCGImage = nil
        cleanupUI()
        onCompleteCallback = nil
    }

    private func cleanupUI() {
        hudPanel?.close()
        hudPanel = nil
        frameBorderPanel?.close()
        frameBorderPanel = nil
    }

    // MARK: - Scrolling Capture Loop

    private func runCaptureLoop() async {
        let targetCenter = CGPoint(x: targetRegionInScreenPoints.midX, y: targetRegionInScreenPoints.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(targetCenter) })
                ?? NSScreen.screens.first(where: { $0.frame.intersects(targetRegionInScreenPoints) })
                ?? NSScreen.main
                ?? NSScreen.screens.first else {
            finishAndDeliver()
            return
        }
        let scale = screen.backingScaleFactor

        // Convert AppKit bottom-left screen rect into CoreGraphics top-left display-local rect
        let cgRegion = CGRect(
            x: targetRegionInScreenPoints.origin.x - screen.frame.origin.x,
            y: screen.frame.maxY - targetRegionInScreenPoints.maxY,
            width: targetRegionInScreenPoints.width,
            height: targetRegionInScreenPoints.height
        )
        // Global CG cursor target for wheel events on primary or secondary monitor
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let globalCGCenter = CGPoint(
            x: targetRegionInScreenPoints.midX,
            y: primaryHeight - targetRegionInScreenPoints.midY
        )

        var unchangedStreak = 0
        let maxFrames = 60
        var previousRawFrame: CGImage?

        while !Task.isCancelled && isCapturing && frameCount < maxFrames {
            if let rawFrame = await captureSingleRegionFrame(cgRegion: cgRegion, screen: screen, scale: scale) {
                var effectiveNext = rawFrame
                if direction == .vertical, let prev = previousRawFrame {
                    let stickyTop = Self.detectStickyHeaderHeight(prev: prev, next: rawFrame)
                    if stickyTop >= 8 && stickyTop < rawFrame.height / 2,
                       let stripped = rawFrame.cropping(to: CGRect(x: 0, y: stickyTop, width: rawFrame.width, height: rawFrame.height - stickyTop)) {
                        effectiveNext = stripped
                    }
                }
                previousRawFrame = rawFrame

                if let current = stitchedCGImage {
                    if let merged = Self.stitch(base: current, next: effectiveNext, direction: direction) {
                        stitchedCGImage = merged
                        frameCount += 1
                        unchangedStreak = 0
                        updatePreview(merged, scale: scale)
                    } else {
                        unchangedStreak += 1
                    }
                } else {
                    stitchedCGImage = rawFrame
                    frameCount = 1
                    updatePreview(rawFrame, scale: scale)
                }
            }

            if autoScrollEnabled {
                if unchangedStreak >= 3 {
                    break
                }
                sendScrollPulse(atGlobalPoint: globalCGCenter)
            }

            try? await Task.sleep(for: .milliseconds(320))
        }

        if isCapturing && !Task.isCancelled && autoScrollEnabled {
            finishAndDeliver()
        }
    }

    private func updatePreview(_ cg: CGImage, scale: CGFloat) {
        stitchedPixelSize = CGSize(width: cg.width, height: cg.height)
        stitchedPreview = NSImage(
            cgImage: cg,
            size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale)
        )
    }

    private func captureSingleRegionFrame(cgRegion: CGRect, screen: NSScreen, scale: CGFloat) async -> CGImage? {
        do {
            let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let screenID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            guard let display = shareable.displays.first(where: { $0.displayID == screenID }) ?? shareable.displays.first else {
                return nil
            }
            let excluded = shareable.windows.filter {
                $0.owningApplication?.bundleIdentifier == Bundle.main.bundleIdentifier
            }
            let filter = SCContentFilter(display: display, excludingWindows: excluded)
            let config = SCStreamConfiguration()
            config.sourceRect = cgRegion
            config.width = max(Int(cgRegion.width * scale), 2)
            config.height = max(Int(cgRegion.height * scale), 2)
            config.showsCursor = false
            config.capturesAudio = false

            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            return nil
        }
    }

    private func sendScrollPulse(atGlobalPoint center: CGPoint) {
        CGWarpMouseCursorPosition(center)
        let scrollAmount: Int32 = -6
        let event: CGEvent?
        if direction == .vertical {
            event = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .line,
                wheelCount: 1,
                wheel1: scrollAmount,
                wheel2: 0,
                wheel3: 0
            )
        } else {
            event = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .line,
                wheelCount: 2,
                wheel1: 0,
                wheel2: scrollAmount,
                wheel3: 0
            )
        }
        event?.location = center
        event?.post(tap: .cghidEventTap)
    }

    // MARK: - Pixel Strip Overlap Stitching (Vertical & Horizontal)

    public static func stitch(base: CGImage, next: CGImage, direction: Direction) -> CGImage? {
        switch direction {
        case .vertical:
            guard base.width == next.width else { return nil }
            let overlap = findVerticalOverlap(top: base, bottom: next)
            let appendHeight = next.height - overlap
            guard appendHeight > 12 else { return nil } // No meaningful new content

            let totalHeight = base.height + appendHeight
            guard let ctx = makeRGBAContext(width: base.width, height: totalHeight) else { return nil }
            // CoreGraphics origin is bottom-left: draw `next` at bottom (0), then `base` on top (appendHeight)
            ctx.draw(next, in: CGRect(x: 0, y: 0, width: next.width, height: next.height))
            ctx.draw(base, in: CGRect(x: 0, y: appendHeight, width: base.width, height: base.height))
            return ctx.makeImage()

        case .horizontal:
            guard base.height == next.height else { return nil }
            let overlap = findHorizontalOverlap(left: base, right: next)
            let appendWidth = next.width - overlap
            guard appendWidth > 12 else { return nil }

            let totalWidth = base.width + appendWidth
            guard let ctx = makeRGBAContext(width: totalWidth, height: base.height) else { return nil }
            ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
            if let slice = next.cropping(to: CGRect(x: overlap, y: 0, width: appendWidth, height: next.height)) {
                ctx.draw(slice, in: CGRect(x: base.width, y: 0, width: appendWidth, height: next.height))
            }
            return ctx.makeImage()
        }
    }

    private static func findVerticalOverlap(top: CGImage, bottom: CGImage) -> Int {
        let probeHeight = min(40, top.height / 3, bottom.height / 3)
        guard probeHeight >= 8 else { return 0 }
        let sampleWidth = min(top.width, 160)

        guard let topBytes = sampleStripBytes(image: top, cropY: top.height - probeHeight, cropH: probeHeight, sampleW: sampleWidth),
              let botBytes = sampleStripBytes(image: bottom, cropY: 0, cropH: bottom.height, sampleW: sampleWidth) else {
            return 0
        }

        let maxSearchY = bottom.height - probeHeight
        var bestY = 0
        var bestSAD = Int.max
        let rowStride = sampleWidth * 4

        for y in stride(from: 0, through: maxSearchY, by: 2) {
            var sad = 0
            for row in stride(from: 0, to: probeHeight, by: 2) {
                let topRowOffset = row * rowStride
                let botRowOffset = (y + row) * rowStride
                for x in stride(from: 0, to: rowStride, by: 8) {
                    sad += abs(Int(topBytes[topRowOffset + x]) - Int(botBytes[botRowOffset + x]))
                }
                if sad >= bestSAD { break }
            }
            if sad < bestSAD {
                bestSAD = sad
                bestY = y
            }
        }

        let samplesChecked = (probeHeight / 2) * (rowStride / 8)
        let avgDiff = samplesChecked > 0 ? (bestSAD / samplesChecked) : 255
        if avgDiff < 18 {
            return bestY + probeHeight
        }
        return 0
    }

    private static func findHorizontalOverlap(left: CGImage, right: CGImage) -> Int {
        let probeWidth = min(40, left.width / 3, right.width / 3)
        guard probeWidth >= 8 else { return 0 }
        let sampleHeight = min(left.height, 160)

        guard let leftCrop = left.cropping(to: CGRect(x: left.width - probeWidth, y: 0, width: probeWidth, height: left.height)),
              let leftBytes = resizeToBytes(image: leftCrop, width: probeWidth, height: sampleHeight),
              let rightBytes = resizeToBytes(image: right, width: right.width, height: sampleHeight) else {
            return 0
        }

        let maxSearchX = right.width - probeWidth
        var bestX = 0
        var bestSAD = Int.max

        for x in stride(from: 0, through: maxSearchX, by: 2) {
            var sad = 0
            for y in stride(from: 0, to: sampleHeight, by: 3) {
                for col in stride(from: 0, to: probeWidth, by: 3) {
                    let lIdx = (y * probeWidth + col) * 4
                    let rIdx = (y * right.width + (x + col)) * 4
                    sad += abs(Int(leftBytes[lIdx]) - Int(rightBytes[rIdx]))
                }
                if sad >= bestSAD { break }
            }
            if sad < bestSAD {
                bestSAD = sad
                bestX = x
            }
        }

        let samplesChecked = (sampleHeight / 3) * (probeWidth / 3)
        let avgDiff = samplesChecked > 0 ? (bestSAD / samplesChecked) : 255
        if avgDiff < 18 {
            return bestX + probeWidth
        }
        return 0
    }

    /// Detects stationary sticky navbars/headers at the top of `next` compared against `prev` (unit-testable).
    public static func detectStickyHeaderHeight(prev: CGImage, next: CGImage) -> Int {
        guard prev.width == next.width, prev.height == next.height else { return 0 }
        let maxCheckH = min(prev.height / 3, 180)
        guard maxCheckH >= 12 else { return 0 }
        let sampleW = min(max(prev.width / 2, 16), 140)
        guard let prevBytes = sampleStripBytes(image: prev, cropY: 0, cropH: maxCheckH, sampleW: sampleW),
              let nextBytes = sampleStripBytes(image: next, cropY: 0, cropH: maxCheckH, sampleW: sampleW) else {
            return 0
        }

        let rowStride = sampleW * 4
        var stickyRows = 0
        for row in 0..<maxCheckH {
            var diffSum = 0
            var count = 0
            let base = row * rowStride
            for x in stride(from: 0, to: rowStride, by: 4) {
                diffSum += abs(Int(prevBytes[base + x]) - Int(nextBytes[base + x]))
                diffSum += abs(Int(prevBytes[base + x + 1]) - Int(nextBytes[base + x + 1]))
                diffSum += abs(Int(prevBytes[base + x + 2]) - Int(nextBytes[base + x + 2]))
                count += 3
            }
            let avg = count > 0 ? (diffSum / count) : 255
            if avg <= 4 {
                stickyRows = row + 1
            } else if row > 8 {
                break
            }
        }
        return stickyRows
    }

    private static func sampleStripBytes(image: CGImage, cropY: Int, cropH: Int, sampleW: Int) -> [UInt8]? {
        // Exclude left 6% border and right 12% scrollbar margin so moving scrollbars never skew SAD overlap matching
        let insetLeft = image.width > 80 ? Int(Double(image.width) * 0.06) : 0
        let interiorW = image.width > 80 ? max(Int(Double(image.width) * 0.82), 16) : image.width
        guard let cropped = image.cropping(to: CGRect(x: insetLeft, y: cropY, width: interiorW, height: cropH)) else { return nil }
        return resizeToBytes(image: cropped, width: sampleW, height: cropH)
    }

    private static func resizeToBytes(image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes
    }

    private static func makeRGBAContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    // MARK: - Live Border & Liquid Glass HUD

    private func presentRegionBorderOverlay(region: CGRect) {
        let panel = NSPanel(
            contentRect: region.insetBy(dx: -3, dy: -3),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .screenSaver
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(
            rootView: RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Color.cyan, style: StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
        )
        frameBorderPanel = panel
        panel.orderFrontRegardless()
    }

    private func presentScrollingHUD(near region: CGRect) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let hudSize = NSSize(width: 240, height: 320)
        let xPos = (region.maxX + hudSize.width + 16 < screen.maxX)
            ? region.maxX + 12
            : max(screen.minX + 14, region.minX - hudSize.width - 12)
        let yPos = min(max(region.midY - hudSize.height / 2, screen.minY + 14), screen.maxY - hudSize.height - 14)

        let panel = LiquidGlassPanel(
            contentRect: NSRect(x: xPos, y: yPos, width: hudSize.width, height: hudSize.height),
            cornerRadius: 18,
            glassStyle: .regular,
            activatesApp: false,
            level: .statusBar
        ) {
            ScrollingCaptureHUDView()
        }
        hudPanel = panel
        panel.orderFrontRegardless()
    }
}

private struct ScrollingCaptureHUDView: View {
    @Bindable private var engine = ScrollingCaptureEngine.shared

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label("滚动长截图", systemImage: "scroll.fill")
                    .font(.subheadline.bold())
                Spacer()
                Text("\(engine.frameCount) 帧")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Picker("", selection: $engine.direction) {
                ForEach(ScrollingCaptureEngine.Direction.allCases) { dir in
                    Text(dir.rawValue).tag(dir)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)

            Toggle("自动平滑滚动（或手动滚轮）", isOn: $engine.autoScrollEnabled)
                .font(.caption)
                .toggleStyle(.switch)
                .controlSize(.mini)

            Group {
                if let preview = engine.stitchedPreview {
                    Image(nsImage: preview)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    ProgressView("正在捕获首帧...")
                        .font(.caption)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 150)

            Text("\(Int(engine.stitchedPixelSize.width)) × \(Int(engine.stitchedPixelSize.height)) px")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button("取消") {
                        engine.stopAndCancel()
                    }
                    .buttonStyle(.glass)

                    Button("完成拼接") {
                        engine.finishAndDeliver()
                    }
                    .buttonStyle(.glassProminent)
                }
                .controlSize(.small)
            }
        }
        .padding(12)
    }
}
