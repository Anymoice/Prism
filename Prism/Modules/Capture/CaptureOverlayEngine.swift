import AppKit
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

/// 1Capture-Parity Complete Inline Capture Toolset (15 tools directly usable on the capture overlay).
public enum CaptureInlineTool: String, CaseIterable, Identifiable, Sendable {
    case select = "选择/移动 (V)"
    case rectangle = "矩形 (R)"
    case ellipse = "椭圆 (E)"
    case arrow = "箭头 (A)"
    case line = "直线 (L)"
    case pen = "画笔 (P)"
    case highlighter = "荧光笔 (H)"
    case text = "文字 (T)"
    case remark = "批注气泡 (B)"
    case counter = "序号标注 (N)"
    case mosaic = "马赛克/模糊 (M)"
    case spotlight = "聚光灯 (S)"
    case zoomLoupe = "局部放大 (Z)"
    case sticker = "表情贴纸 (K)"
    case smartErase = "智能消除 (X)"
    case ruler = "像素标尺 (U)"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .select: return "cursorarrow"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .text: return "textformat"
        case .remark: return "text.bubble.fill"
        case .counter: return "1.circle.fill"
        case .mosaic: return "checkerboard.rectangle"
        case .spotlight: return "flashlight.on.fill"
        case .zoomLoupe: return "plus.magnifyingglass"
        case .sticker: return "face.smiling"
        case .smartErase: return "eraser.fill"
        case .ruler: return "ruler"
        }
    }
}

public enum CaptureShapeStyle: String, CaseIterable, Identifiable, Sendable {
    case solid = "实线"
    case dashed = "虚线"
    case filled = "填充"

    public var id: String { rawValue }
}

public enum CaptureMosaicStyle: String, CaseIterable, Identifiable, Sendable {
    case pixel = "像素马赛克"
    case colorful = "炫彩马赛克"
    case gaussian = "高斯模糊"

    public var id: String { rawValue }
}

public enum CaptureArrowStyle: String, CaseIterable, Identifiable, Sendable {
    case standard = "经典箭头"
    case outlined = "描边箭头"
    case doubleEnded = "双向箭头"

    public var id: String { rawValue }
}

public enum CaptureAspectRatioPreset: String, CaseIterable, Identifiable, Sendable {
    case free = "自由比例"
    case square = "1:1"
    case ratio4x3 = "4:3"
    case ratio16x9 = "16:9"
    case ratio9x16 = "9:16"

    public var id: String { rawValue }

    public var ratio: CGFloat? {
        switch self {
        case .free: return nil
        case .square: return 1.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio16x9: return 16.0 / 9.0
        case .ratio9x16: return 9.0 / 16.0
        }
    }
}

public enum CaptureExportFormat: String, CaseIterable, Identifiable, Sendable {
    case png = "PNG"
    case jpeg = "JPEG"
    case heic = "HEIC"
    case webp = "WebP"

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .webp: return "webp"
        }
    }

    public var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .webp: return .webP
        }
    }
}

/// Complete inline annotation element drawn directly inside the 1Capture overlay.
public struct CaptureInlineElement: Identifiable, Sendable {
    public let id: UUID
    public var tool: CaptureInlineTool
    /// Normalized 0...1 relative to the locked selection rectangle.
    public var start: CGPoint
    public var end: CGPoint
    public var points: [CGPoint]
    public var colorRGBA: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat)
    public var lineWidth: CGFloat
    public var shapeStyle: CaptureShapeStyle
    public var mosaicStyle: CaptureMosaicStyle
    public var arrowStyle: CaptureArrowStyle
    public var stepNumber: Int
    public var textValue: String
    public var emojiValue: String

    public init(
        id: UUID = UUID(),
        tool: CaptureInlineTool,
        start: CGPoint,
        end: CGPoint,
        points: [CGPoint] = [],
        color: NSColor,
        lineWidth: CGFloat,
        shapeStyle: CaptureShapeStyle = .solid,
        mosaicStyle: CaptureMosaicStyle = .pixel,
        arrowStyle: CaptureArrowStyle = .standard,
        stepNumber: Int = 1,
        textValue: String = "",
        emojiValue: String = "👍"
    ) {
        self.id = id
        self.tool = tool
        self.start = start
        self.end = end
        self.points = points
        let rgb = color.usingColorSpace(.sRGB) ?? .systemRed
        self.colorRGBA = (rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent)
        self.lineWidth = lineWidth
        self.shapeStyle = shapeStyle
        self.mosaicStyle = mosaicStyle
        self.arrowStyle = arrowStyle
        self.stepNumber = stepNumber
        self.textValue = textValue
        self.emojiValue = emojiValue
    }

    public var swiftUIColor: Color {
        Color(red: colorRGBA.r, green: colorRGBA.g, blue: colorRGBA.b, opacity: colorRGBA.a)
    }

    public var cgColor: CGColor {
        CGColor(srgbRed: colorRGBA.r, green: colorRGBA.g, blue: colorRGBA.b, alpha: colorRGBA.a)
    }

    public func shifted(dx: CGFloat, dy: CGFloat, newID: Bool = false) -> CaptureInlineElement {
        var copy = CaptureInlineElement(
            id: newID ? UUID() : self.id,
            tool: tool,
            start: CGPoint(x: start.x + dx, y: start.y + dy),
            end: CGPoint(x: end.x + dx, y: end.y + dy),
            points: points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) },
            color: NSColor(srgbRed: colorRGBA.r, green: colorRGBA.g, blue: colorRGBA.b, alpha: colorRGBA.a),
            lineWidth: lineWidth,
            shapeStyle: shapeStyle,
            mosaicStyle: mosaicStyle,
            arrowStyle: arrowStyle,
            stepNumber: stepNumber,
            textValue: textValue,
            emojiValue: emojiValue
        )
        copy.colorRGBA = self.colorRGBA
        return copy
    }
}

/// High-DPI SwiftUI Canvas & CoreGraphics final image compositor for 1Capture inline annotations.
public enum CaptureInlineRenderer {
    public static let availableStickers: [String] = ["👍", "🔥", "✅", "❌", "⚠️", "👀", "💡", "🎯", "❤️", "🚀"]

    // MARK: - Live SwiftUI Canvas Drawing

    public static func drawLive(
        elements: [CaptureInlineElement],
        selectedID: UUID?,
        in ctx: inout GraphicsContext,
        size: CGSize,
        baseSnapshot: CGImage?
    ) {
        // 1. Spotlight dimming pass
        let spotlights = elements.filter { $0.tool == .spotlight }
        if !spotlights.isEmpty {
            var full = Path(CGRect(origin: .zero, size: size))
            for spot in spotlights {
                let r = rect(from: spot.start, to: spot.end, in: size)
                full.addRoundedRect(in: r, cornerSize: CGSize(width: 8, height: 8))
            }
            ctx.fill(full, with: .color(.black.opacity(0.54)), style: FillStyle(eoFill: true))
        }

        // 2. All annotation elements
        for item in elements {
            drawSingleLive(item, in: &ctx, size: size, baseSnapshot: baseSnapshot)
            if item.id == selectedID {
                let b = boundingRect(for: item, in: size).insetBy(dx: -6, dy: -6)
                ctx.stroke(
                    Path(roundedRect: b, cornerRadius: 6),
                    with: .color(.cyan),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                )
            }
        }
    }

    private static func drawSingleLive(
        _ item: CaptureInlineElement,
        in ctx: inout GraphicsContext,
        size: CGSize,
        baseSnapshot: CGImage?
    ) {
        let p1 = CGPoint(x: item.start.x * size.width, y: item.start.y * size.height)
        let p2 = CGPoint(x: item.end.x * size.width, y: item.end.y * size.height)
        let r = rect(from: item.start, to: item.end, in: size)
        let color = item.swiftUIColor

        switch item.tool {
        case .select, .spotlight:
            break

        case .rectangle:
            let path = Path(roundedRect: r, cornerRadius: 4)
            switch item.shapeStyle {
            case .solid:
                ctx.stroke(path, with: .color(color), lineWidth: item.lineWidth)
            case .dashed:
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: item.lineWidth, dash: [8, 5]))
            case .filled:
                ctx.fill(path, with: .color(color.opacity(0.32)))
                ctx.stroke(path, with: .color(color), lineWidth: item.lineWidth)
            }

        case .ellipse:
            let path = Path(ellipseIn: r)
            switch item.shapeStyle {
            case .solid:
                ctx.stroke(path, with: .color(color), lineWidth: item.lineWidth)
            case .dashed:
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: item.lineWidth, dash: [8, 5]))
            case .filled:
                ctx.fill(path, with: .color(color.opacity(0.32)))
                ctx.stroke(path, with: .color(color), lineWidth: item.lineWidth)
            }

        case .line:
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            let style = item.shapeStyle == .dashed
                ? StrokeStyle(lineWidth: item.lineWidth, lineCap: .round, dash: [8, 5])
                : StrokeStyle(lineWidth: item.lineWidth, lineCap: .round)
            ctx.stroke(path, with: .color(color), style: style)

        case .arrow:
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            let angle = atan2(p2.y - p1.y, p2.x - p1.x)
            let head = max(14, item.lineWidth * 3.4)
            path.move(to: p2)
            path.addLine(to: CGPoint(x: p2.x - head * cos(angle - .pi / 6), y: p2.y - head * sin(angle - .pi / 6)))
            path.move(to: p2)
            path.addLine(to: CGPoint(x: p2.x - head * cos(angle + .pi / 6), y: p2.y - head * sin(angle + .pi / 6)))
            if item.arrowStyle == .doubleEnded {
                path.move(to: p1)
                path.addLine(to: CGPoint(x: p1.x + head * cos(angle - .pi / 6), y: p1.y + head * sin(angle - .pi / 6)))
                path.move(to: p1)
                path.addLine(to: CGPoint(x: p1.x + head * cos(angle + .pi / 6), y: p1.y + head * sin(angle + .pi / 6)))
            }
            if item.arrowStyle == .outlined {
                ctx.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: item.lineWidth + 3, lineCap: .round, lineJoin: .round))
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: item.lineWidth, lineCap: .round, lineJoin: .round))

        case .pen:
            guard item.points.count >= 2 else { return }
            var path = Path()
            path.move(to: CGPoint(x: item.points[0].x * size.width, y: item.points[0].y * size.height))
            for pt in item.points.dropFirst() {
                path.addLine(to: CGPoint(x: pt.x * size.width, y: pt.y * size.height))
            }
            ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: item.lineWidth, lineCap: .round, lineJoin: .round))

        case .highlighter:
            let barHeight = max(item.lineWidth * 4.2, 16)
            let barRect = CGRect(x: min(p1.x, p2.x), y: p1.y - barHeight / 2, width: max(abs(p2.x - p1.x), 8), height: barHeight)
            ctx.fill(Path(roundedRect: barRect, cornerRadius: 4), with: .color(color.opacity(0.38)))

        case .text:
            let label = item.textValue.isEmpty ? "标注文字" : item.textValue
            let fontSize = max(13, item.lineWidth * 3.6)
            ctx.draw(
                Text(label)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundStyle(color),
                at: p2,
                anchor: .leading
            )

        case .remark:
            var arrowPath = Path()
            arrowPath.move(to: p2)
            arrowPath.addLine(to: p1)
            let angle = atan2(p1.y - p2.y, p1.x - p2.x)
            let head: CGFloat = 13
            arrowPath.move(to: p1)
            arrowPath.addLine(to: CGPoint(x: p1.x + head * cos(angle + .pi * 0.82), y: p1.y + head * sin(angle + .pi * 0.82)))
            arrowPath.move(to: p1)
            arrowPath.addLine(to: CGPoint(x: p1.x + head * cos(angle - .pi * 0.82), y: p1.y + head * sin(angle - .pi * 0.82)))
            ctx.stroke(arrowPath, with: .color(color), style: StrokeStyle(lineWidth: max(item.lineWidth - 1, 2.5), lineCap: .round))

            let label = item.textValue.isEmpty ? "这里需要修改" : item.textValue
            let boxW = max(CGFloat(label.count) * 13 + 24, 78)
            let boxRect = CGRect(x: p2.x - boxW / 2, y: p2.y - 15, width: boxW, height: 30)
            let bubble = Path(roundedRect: boxRect, cornerRadius: 10)
            ctx.fill(bubble, with: .color(color))
            ctx.stroke(bubble, with: .color(.white.opacity(0.7)), lineWidth: 1)
            ctx.draw(
                Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white),
                at: CGPoint(x: boxRect.midX, y: boxRect.midY)
            )

        case .counter:
            // 1Capture pointer counter: if dragged far enough, draw pointer line from badge (p2) to target (p1)
            if hypot(p2.x - p1.x, p2.y - p1.y) > 18 {
                var line = Path()
                line.move(to: p2)
                line.addLine(to: p1)
                ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                ctx.fill(Path(ellipseIn: CGRect(x: p1.x - 4, y: p1.y - 4, width: 8, height: 8)), with: .color(color))
            }
            let badgeRect = CGRect(x: p2.x - 14, y: p2.y - 14, width: 28, height: 28)
            ctx.fill(Path(ellipseIn: badgeRect), with: .color(color))
            ctx.stroke(Path(ellipseIn: badgeRect), with: .color(.white), lineWidth: 1.8)
            ctx.draw(
                Text("\(item.stepNumber)").font(.system(size: 13, weight: .bold)).foregroundStyle(.white),
                at: p2
            )

        case .mosaic:
            let block: CGFloat = 9
            var y = r.minY
            var row = 0
            while y < r.maxY {
                var x = r.minX
                var col = 0
                while x < r.maxX {
                    let cell = CGRect(x: x, y: y, width: min(block, r.maxX - x), height: min(block, r.maxY - y))
                    let fill: Color
                    switch item.mosaicStyle {
                    case .pixel:
                        let shade = ((row + col) % 2 == 0) ? 0.22 : 0.42
                        fill = Color(white: shade).opacity(0.94)
                    case .colorful:
                        let hue = Double((row * 17 + col * 31) % 360) / 360.0
                        fill = Color(hue: hue, saturation: 0.55, brightness: 0.78).opacity(0.92)
                    case .gaussian:
                        fill = Color(white: 0.55).opacity(0.75)
                    }
                    ctx.fill(Path(cell), with: .color(fill))
                    x += block
                    col += 1
                }
                y += block
                row += 1
            }

        case .zoomLoupe:
            let radius = max(hypot(p2.x - p1.x, p2.y - p1.y), 38)
            let loupeRect = CGRect(x: p1.x - radius, y: p1.y - radius, width: radius * 2, height: radius * 2)
            if let baseSnapshot {
                let srcW = CGFloat(baseSnapshot.width)
                let srcH = CGFloat(baseSnapshot.height)
                let cropFrac = (radius / max(size.width, 1)) / 2.2
                let cx = item.start.x * srcW
                let cy = item.start.y * srcH
                let cropR = cropFrac * srcW
                let cropRect = CGRect(x: cx - cropR, y: cy - cropR, width: cropR * 2, height: cropR * 2)
                    .intersection(CGRect(x: 0, y: 0, width: srcW, height: srcH))
                if let sub = baseSnapshot.cropping(to: cropRect) {
                    ctx.drawLayer { layerCtx in
                        layerCtx.clip(to: Path(ellipseIn: loupeRect))
                        layerCtx.draw(Image(decorative: sub, scale: 1.0), in: loupeRect)
                    }
                }
            }
            ctx.stroke(Path(ellipseIn: loupeRect), with: .color(.white), lineWidth: 3)
            ctx.stroke(Path(ellipseIn: loupeRect.insetBy(dx: -1.5, dy: -1.5)), with: .color(color), lineWidth: 1.5)

        case .sticker:
            let fontSize = max(28, item.lineWidth * 8)
            ctx.draw(Text(item.emojiValue).font(.system(size: fontSize)), at: p2)

        case .smartErase:
            ctx.fill(Path(roundedRect: r, cornerRadius: 5), with: .color(Color.white.opacity(0.88)))

        case .ruler:
            let dx = abs(p2.x - p1.x)
            let dy = abs(p2.y - p1.y)
            let dist = hypot(dx, dy)
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            let angle = atan2(p2.y - p1.y, p2.x - p1.x) + .pi / 2
            let cap: CGFloat = 7
            path.move(to: CGPoint(x: p1.x - cap * cos(angle), y: p1.y - cap * sin(angle)))
            path.addLine(to: CGPoint(x: p1.x + cap * cos(angle), y: p1.y + cap * sin(angle)))
            path.move(to: CGPoint(x: p2.x - cap * cos(angle), y: p2.y - cap * sin(angle)))
            path.addLine(to: CGPoint(x: p2.x + cap * cos(angle), y: p2.y + cap * sin(angle)))
            ctx.stroke(path, with: .color(.cyan), style: StrokeStyle(lineWidth: 2, lineCap: .round))

            let label = "\(Int(round(dx)))×\(Int(round(dy))) · \(Int(round(dist)))px"
            let mid = CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2 - 14)
            let pill = CGRect(x: mid.x - 58, y: mid.y - 10, width: 116, height: 20)
            ctx.fill(Path(roundedRect: pill, cornerRadius: 6), with: .color(Color(white: 0.1).opacity(0.9)))
            ctx.stroke(Path(roundedRect: pill, cornerRadius: 6), with: .color(.cyan.opacity(0.8)), lineWidth: 1)
            ctx.draw(Text(label).font(.system(size: 10.5, weight: .bold, design: .monospaced)).foregroundStyle(.cyan), at: mid)
        }
    }

    // MARK: - Hit Testing & Bounding Box

    public static func rect(from s: CGPoint, to e: CGPoint, in size: CGSize) -> CGRect {
        let p1 = CGPoint(x: s.x * size.width, y: s.y * size.height)
        let p2 = CGPoint(x: e.x * size.width, y: e.y * size.height)
        return CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
    }

    public static func boundingRect(for item: CaptureInlineElement, in size: CGSize) -> CGRect {
        if item.tool == .pen && !item.points.isEmpty {
            let xs = item.points.map { $0.x * size.width }
            let ys = item.points.map { $0.y * size.height }
            let minX = xs.min() ?? 0, maxX = xs.max() ?? 0
            let minY = ys.min() ?? 0, maxY = ys.max() ?? 0
            return CGRect(x: minX, y: minY, width: max(maxX - minX, 24), height: max(maxY - minY, 24))
        }
        let r = rect(from: item.start, to: item.end, in: size)
        if r.width < 28 || r.height < 28 {
            let c = CGPoint(x: item.end.x * size.width, y: item.end.y * size.height)
            return CGRect(x: c.x - 20, y: c.y - 20, width: 40, height: 40)
        }
        return r
    }

    public static func hitTest(point: CGPoint, in elements: [CaptureInlineElement], size: CGSize) -> CaptureInlineElement? {
        for item in elements.reversed() {
            if boundingRect(for: item, in: size).insetBy(dx: -10, dy: -10).contains(point) {
                return item
            }
        }
        return nil
    }

    // MARK: - High-DPI Final Image Rendering (SwiftUI ImageRenderer + Pixel Effects + Quick Beautify)

    @MainActor
    public static func renderFinalCGImage(
        base: CGImage,
        elements: [CaptureInlineElement],
        scaleFactor: CGFloat,
        addOnePixelBorder: Bool = PrismSettings.shared.screenshotOnePixelBorder,
        inlineBackdrop: BackdropPreset = .none
    ) -> CGImage {
        let processedBase = applyPixelEffects(to: base, elements: elements)
        let ptSize = CGSize(
            width: CGFloat(processedBase.width) / scaleFactor,
            height: CGFloat(processedBase.height) / scaleFactor
        )

        let coreImage = ZStack {
            Image(decorative: processedBase, scale: scaleFactor)
                .resizable()
                .frame(width: ptSize.width, height: ptSize.height)

            Canvas { ctx, size in
                let vectorOnly = elements.filter { $0.tool != .mosaic && $0.tool != .smartErase }
                drawLive(elements: vectorOnly, selectedID: nil, in: &ctx, size: size, baseSnapshot: processedBase)
            }
            .frame(width: ptSize.width, height: ptSize.height)

            if addOnePixelBorder {
                Rectangle()
                    .strokeBorder(Color.black.opacity(0.24), lineWidth: 1)
                    .frame(width: ptSize.width, height: ptSize.height)
            }
        }
        .frame(width: ptSize.width, height: ptSize.height)

        let hasBackdrop = inlineBackdrop != .none
        let padding: CGFloat = hasBackdrop ? 36 : 0
        let finalView = ZStack {
            if hasBackdrop {
                LinearGradient(
                    colors: inlineBackdrop.colors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            coreImage
                .clipShape(RoundedRectangle(cornerRadius: hasBackdrop ? 12 : 0, style: .continuous))
                .shadow(color: .black.opacity(hasBackdrop ? 0.32 : 0), radius: 18, y: 10)
        }
        .frame(width: ptSize.width + padding * 2, height: ptSize.height + padding * 2)

        let renderer = ImageRenderer(content: finalView)
        renderer.scale = scaleFactor
        return renderer.cgImage ?? processedBase
    }

    private static func applyPixelEffects(to base: CGImage, elements: [CaptureInlineElement]) -> CGImage {
        let pixelItems = elements.filter { $0.tool == .mosaic || $0.tool == .smartErase }
        guard !pixelItems.isEmpty else { return base }

        var working = base
        for item in pixelItems {
            let normRect = CGRect(
                x: min(item.start.x, item.end.x),
                y: min(item.start.y, item.end.y),
                width: abs(item.end.x - item.start.x),
                height: abs(item.end.y - item.start.y)
            )
            guard normRect.width > 0.004, normRect.height > 0.004 else { continue }
            let kind: CaptureImageProcessor.RegionEffect
            if item.tool == .smartErase {
                kind = .smartErase
            } else {
                switch item.mosaicStyle {
                case .pixel: kind = .mosaic
                case .colorful: kind = .colorfulBlur
                case .gaussian: kind = .gaussianBlur
                }
            }
            working = CaptureImageProcessor.applyRegionEffect(kind, to: working, normalizedTopLeftRect: normRect)
        }
        return working
    }

    // MARK: - Multi-Format Encoding (PNG / JPEG / WebP)

    public static func encode(_ cgImage: CGImage, format: CaptureExportFormat) -> Data? {
        switch format {
        case .png:
            return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
        case .jpeg:
            return NSBitmapImageRep(cgImage: cgImage).representation(using: .jpeg, properties: [.compressionFactor: 0.90])
        case .heic:
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else {
                return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
            }
            CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
            }
            return data as Data
        case .webp:
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.webP.identifier as CFString, 1, nil) else {
                return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
            }
            CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
            }
            return data as Data
        }
    }
}
