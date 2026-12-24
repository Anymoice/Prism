import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Non-destructive vector & privacy-mosaic screenshot annotation editor with Beautify backdrop mode.
@MainActor
public final class AnnotationEditorCoordinator {
    public static let shared = AnnotationEditorCoordinator()

    private var openWindows: [NSWindow] = []

    private init() {}

    public func openEditor(for cgImage: CGImage) {
        let view = AnnotationEditorView(baseCGImage: cgImage)
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Prism 截图编辑与美化"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.setContentSize(NSSize(width: 960, height: 680))
        window.center()
        openWindows.append(window)
        DockPolicyCoordinator.shared.registerRegularWindow(window)
    }
}

public struct AnnotationItem: Identifiable, Sendable {
    public enum Tool: String, CaseIterable, Identifiable, Sendable {
        case arrow = "箭头"
        case rectangle = "矩形"
        case ellipse = "椭圆"
        case highlighter = "荧光笔"
        case stepBadge = "序号"
        case text = "文字"
        case mosaic = "马赛克"

        public var id: String { rawValue }

        public var icon: String {
            switch self {
            case .arrow: return "arrow.up.right"
            case .rectangle: return "rectangle"
            case .ellipse: return "circle"
            case .highlighter: return "highlighter"
            case .stepBadge: return "1.circle.fill"
            case .text: return "textformat"
            case .mosaic: return "checkerboard.rectangle"
            }
        }
    }

    public let id = UUID()
    public var tool: Tool
    public var start: CGPoint
    public var end: CGPoint
    public var color: Color
    public var lineWidth: CGFloat
    public var stepNumber: Int
    public var textValue: String
}

public struct AnnotationEditorView: View {
    public let baseCGImage: CGImage

    @State private var selectedTool: AnnotationItem.Tool = .arrow
    @State private var strokeColor: Color = .red
    @State private var strokeWidth: CGFloat = 4
    @State private var items: [AnnotationItem] = []
    @State private var redoStack: [AnnotationItem] = []
    @State private var activeDraft: AnnotationItem?
    @State private var nextStepNumber: Int = 1
    @State private var pendingText: String = "标注说明"
    @State private var beautifyBackdrop: Bool = false
    @State private var backdropPadding: CGFloat = 36
    @State private var statusBanner: String?

    public var body: some View {
        ZStack(alignment: .top) {
            GeometryReader { geo in
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)
                        .ignoresSafeArea()

                    annotatedCanvas
                        .frame(
                            maxWidth: max(geo.size.width - 48, 200),
                            maxHeight: max(geo.size.height - 110, 200)
                        )
                        .position(x: geo.size.width / 2, y: geo.size.height / 2 + 24)
                }
            }

            floatingGlassToolbar
                .padding(.top, 12)
        }
    }

    private var floatingGlassToolbar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(AnnotationItem.Tool.allCases) { tool in
                    Button {
                        selectedTool = tool
                    } label: {
                        Label(tool.rawValue, systemImage: tool.icon)
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.glass)
                    .tint(selectedTool == tool ? .accentColor : nil)
                    .help(tool.rawValue)
                }

                ColorPicker("", selection: $strokeColor)
                    .labelsHidden()
                    .frame(width: 28)

                if selectedTool == .text {
                    TextField("文字内容", text: $pendingText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                }

                Toggle(isOn: $beautifyBackdrop) {
                    Label("渐变美化", systemImage: "sparkles.rectangle.stack")
                }
                .toggleStyle(.button)
                .buttonStyle(.glass)

                Button {
                    if let last = items.popLast() {
                        redoStack.append(last)
                    }
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.glass)
                .disabled(items.isEmpty)

                Button {
                    if let restored = redoStack.popLast() {
                        items.append(restored)
                    }
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                }
                .buttonStyle(.glass)
                .disabled(redoStack.isEmpty)

                Button("贴图") {
                    if let rendered = renderFinalNSImage() {
                        PinnedImageManager.shared.pin(image: rendered)
                        statusBanner = "已置顶贴图"
                    }
                }
                .buttonStyle(.glass)

                Button("复制") {
                    if let rendered = renderFinalNSImage() {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([rendered])
                        statusBanner = "已复制到剪贴板"
                    }
                }
                .buttonStyle(.glass)

                Button("保存 PNG") {
                    saveRenderedPNG()
                }
                .buttonStyle(.glassProminent)

                if let statusBanner {
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private var annotatedCanvas: some View {
        let processedBase = applyMosaicsIfNeeded()
        let nsImage = NSImage(
            cgImage: processedBase,
            size: NSSize(width: processedBase.width, height: processedBase.height)
        )

        return ZStack {
            if beautifyBackdrop {
                LinearGradient(
                    colors: [Color.cyan.opacity(0.75), Color.indigo.opacity(0.85), Color.purple.opacity(0.75)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }

            GeometryReader { proxy in
                ZStack {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: beautifyBackdrop ? 14 : 0, style: .continuous))
                        .shadow(color: .black.opacity(beautifyBackdrop ? 0.32 : 0), radius: 18, y: 10)

                    Canvas { context, size in
                        for item in items + (activeDraft.map { [$0] } ?? []) {
                            draw(item: item, in: &context, canvasSize: size)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let normStart = normalize(value.startLocation, in: proxy.size)
                                let normEnd = normalize(value.location, in: proxy.size)
                                if activeDraft == nil {
                                    activeDraft = AnnotationItem(
                                        tool: selectedTool,
                                        start: normStart,
                                        end: normEnd,
                                        color: strokeColor,
                                        lineWidth: strokeWidth,
                                        stepNumber: nextStepNumber,
                                        textValue: pendingText
                                    )
                                } else {
                                    activeDraft?.end = normEnd
                                }
                            }
                            .onEnded { _ in
                                if let finalized = activeDraft {
                                    items.append(finalized)
                                    redoStack.removeAll()
                                    if finalized.tool == .stepBadge {
                                        nextStepNumber += 1
                                    }
                                }
                                activeDraft = nil
                            }
                    )
                }
            }
            .aspectRatio(
                CGFloat(processedBase.width) / CGFloat(max(processedBase.height, 1)),
                contentMode: .fit
            )
            .padding(beautifyBackdrop ? backdropPadding : 0)
        }
    }

    private func normalize(_ pt: CGPoint, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(
            x: min(max(pt.x / size.width, 0), 1),
            y: min(max(pt.y / size.height, 0), 1)
        )
    }

    private func denormalize(_ pt: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: pt.x * size.width, y: pt.y * size.height)
    }

    private func draw(item: AnnotationItem, in context: inout GraphicsContext, canvasSize: CGSize) {
        let p1 = denormalize(item.start, in: canvasSize)
        let p2 = denormalize(item.end, in: canvasSize)
        let rect = CGRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )

        switch item.tool {
        case .rectangle:
            let path = Path(roundedRect: rect, cornerRadius: 4)
            context.stroke(path, with: .color(item.color), lineWidth: item.lineWidth)
        case .ellipse:
            let path = Path(ellipseIn: rect)
            context.stroke(path, with: .color(item.color), lineWidth: item.lineWidth)
        case .highlighter:
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            context.stroke(path, with: .color(item.color.opacity(0.38)), style: StrokeStyle(lineWidth: 18, lineCap: .round))
        case .arrow:
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            let angle = atan2(p2.y - p1.y, p2.x - p1.x)
            let headLength: CGFloat = 16
            let angle1 = angle + .pi * 0.82
            let angle2 = angle - .pi * 0.82
            path.move(to: p2)
            path.addLine(to: CGPoint(x: p2.x + headLength * cos(angle1), y: p2.y + headLength * sin(angle1)))
            path.move(to: p2)
            path.addLine(to: CGPoint(x: p2.x + headLength * cos(angle2), y: p2.y + headLength * sin(angle2)))
            context.stroke(path, with: .color(item.color), style: StrokeStyle(lineWidth: item.lineWidth, lineCap: .round))
        case .stepBadge:
            let badgeRect = CGRect(x: p1.x - 14, y: p1.y - 14, width: 28, height: 28)
            context.fill(Path(ellipseIn: badgeRect), with: .color(item.color))
            context.draw(
                Text("\(item.stepNumber)").font(.system(size: 14, weight: .bold)).foregroundStyle(.white),
                at: p1
            )
        case .text:
            context.draw(
                Text(item.textValue).font(.system(size: 18, weight: .semibold)).foregroundStyle(item.color),
                at: p1,
                anchor: .topLeading
            )
        case .mosaic:
            let dash = StrokeStyle(lineWidth: 1.5, dash: [4, 4])
            context.stroke(Path(rect), with: .color(.white.opacity(0.7)), style: dash)
        }
    }

    private func applyMosaicsIfNeeded() -> CGImage {
        let mosaicItems = items.filter { $0.tool == .mosaic }
        guard !mosaicItems.isEmpty else { return baseCGImage }

        let ciContext = CIContext()
        let baseCI = CIImage(cgImage: baseCGImage)
        let extent = baseCI.extent

        let pixellate = CIFilter.pixellate()
        pixellate.inputImage = baseCI
        pixellate.scale = max(Float(extent.width) / 45.0, 14.0)
        guard let pixelatedImage = pixellate.outputImage?.cropped(to: extent) else {
            return baseCGImage
        }

        var composite = baseCI
        for item in mosaicItems {
            let minX = min(item.start.x, item.end.x) * extent.width
            let maxX = max(item.start.x, item.end.x) * extent.width
            // Core Image Y-axis starts from bottom
            let minY = (1.0 - max(item.start.y, item.end.y)) * extent.height
            let maxY = (1.0 - min(item.start.y, item.end.y)) * extent.height
            let cropRect = CGRect(x: minX, y: minY, width: max(maxX - minX, 2), height: max(maxY - minY, 2))
            let patch = pixelatedImage.cropped(to: cropRect)
            composite = patch.composited(over: composite)
        }

        return ciContext.createCGImage(composite, from: extent) ?? baseCGImage
    }

    @MainActor
    private func renderFinalNSImage() -> NSImage? {
        let exportWidth = CGFloat(baseCGImage.width) + (beautifyBackdrop ? backdropPadding * 2 : 0)
        let exportHeight = CGFloat(baseCGImage.height) + (beautifyBackdrop ? backdropPadding * 2 : 0)
        let renderer = ImageRenderer(
            content: annotatedCanvas.frame(width: exportWidth, height: exportHeight)
        )
        renderer.scale = 1.0
        return renderer.nsImage
    }

    @MainActor
    private func saveRenderedPNG() {
        guard let image = renderFinalNSImage(),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:]) else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Prism-\(Int(Date().timeIntervalSince1970)).png"
        if panel.runModal() == .OK, let url = panel.url {
            try? pngData.write(to: url, options: .atomic)
            statusBanner = "已保存至 \(url.lastPathComponent)"
        }
    }
}
