import AppKit
import CoreImage
import SwiftUI

/// Full 1Capture-Parity Screenshot Annotation & Beautify Studio Editor.
/// Supports: Remark (Arrow + Callout Note), Arrow, Rectangle, Ellipse, Freehand Pen,
/// Highlighter, Step Counter, Text, Pixel Mosaic, Colorful Blur, Gaussian Blur,
/// Spotlight, Zoom In Loupe, Smart Erase, Vision Remove Background, Watermark,
/// Beautify Gradient/Padding/Shadow/1px Border, and Copy-and-Retain.
@MainActor
public final class AnnotationEditorCoordinator {
    public static let shared = AnnotationEditorCoordinator()

    private var openWindows: [NSWindow] = []

    private init() {}

    public func openEditor(for cgImage: CGImage) {
        let view = AnnotationEditorView(baseCGImage: cgImage)
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "Prism 标注与美化工作台"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.setContentSize(NSSize(width: 1120, height: 740))
        window.center()
        window.setFrameAutosaveName("PrismAnnotationEditorWindow")
        openWindows.append(window)
        DockPolicyCoordinator.shared.registerRegularWindow(window)
    }
}

public struct AnnotationItem: Identifiable, Sendable {
    public enum Tool: String, CaseIterable, Identifiable, Sendable {
        case select = "选择/移动"
        case remark = "批注气泡"
        case arrow = "箭头"
        case curvedArrow = "曲线箭头"
        case rectangle = "矩形"
        case ellipse = "椭圆"
        case pen = "画笔"
        case highlighter = "荧光笔"
        case stepBadge = "序号"
        case text = "文字"
        case mosaic = "马赛克"
        case colorfulBlur = "炫彩模糊"
        case gaussianBlur = "高斯模糊"
        case spotlight = "聚光灯"
        case zoomLoupe = "局部放大"
        case smartErase = "智能消除"

        public var id: String { rawValue }

        public var icon: String {
            switch self {
            case .select: return "cursorarrow"
            case .remark: return "text.bubble.fill"
            case .arrow: return "arrow.up.right"
            case .curvedArrow: return "scribble"
            case .rectangle: return "rectangle"
            case .ellipse: return "circle"
            case .pen: return "pencil.tip"
            case .highlighter: return "highlighter"
            case .stepBadge: return "1.circle.fill"
            case .text: return "textformat"
            case .mosaic: return "checkerboard.rectangle"
            case .colorfulBlur: return "aqi.medium"
            case .gaussianBlur: return "drop.halffull"
            case .spotlight: return "flashlight.on.fill"
            case .zoomLoupe: return "plus.magnifyingglass"
            case .smartErase: return "eraser.fill"
            }
        }
    }

    public let id = UUID()
    public var tool: Tool
    public var start: CGPoint
    public var end: CGPoint
    public var points: [CGPoint]
    public var color: Color
    public var lineWidth: CGFloat
    public var stepNumber: Int
    public var textValue: String
}

public enum BackdropPreset: String, CaseIterable, Identifiable, Sendable {
    case none = "无背景"
    case tahoeGlass = "Tahoe 极光"
    case sunset = "落日余晖"
    case ocean = "深海蓝"
    case forest = "森林翠"
    case graphite = "暗夜石墨"
    case pureWhite = "极简纯白"

    public var id: String { rawValue }

    public var colors: [Color] {
        switch self {
        case .none: return [.clear]
        case .tahoeGlass: return [Color(red: 0.14, green: 0.65, blue: 0.96), Color(red: 0.42, green: 0.35, blue: 0.94), Color(red: 0.85, green: 0.34, blue: 0.72)]
        case .sunset: return [Color(red: 0.98, green: 0.44, blue: 0.32), Color(red: 0.96, green: 0.68, blue: 0.28)]
        case .ocean: return [Color(red: 0.05, green: 0.24, blue: 0.48), Color(red: 0.08, green: 0.56, blue: 0.72)]
        case .forest: return [Color(red: 0.08, green: 0.48, blue: 0.38), Color(red: 0.26, green: 0.76, blue: 0.54)]
        case .graphite: return [Color(red: 0.16, green: 0.17, blue: 0.20), Color(red: 0.08, green: 0.09, blue: 0.11)]
        case .pureWhite: return [Color(white: 0.96), Color(white: 0.92)]
        }
    }
}

public struct AnnotationEditorView: View {
    @State private var currentBaseCGImage: CGImage
    private let originalCGImage: CGImage

    @State private var selectedTool: AnnotationItem.Tool = .remark
    @State private var strokeColor: Color = .red
    @State private var strokeWidth: CGFloat = 4
    @State private var items: [AnnotationItem] = []
    @State private var redoStack: [AnnotationItem] = []
    @State private var activeDraft: AnnotationItem?
    @State private var selectedItemID: UUID?
    @State private var dragMoveOriginItem: AnnotationItem?
    @State private var draggingHandleIsStart: Bool?
    @State private var nextStepNumber: Int = 1
    @State private var pendingText: String = "这里需要修改"

    // Beautify Styling, macOS Window Chrome Shell & Watermark
    @State private var showStyleInspector: Bool = false
    @State private var backdropPreset: BackdropPreset = .none
    @State private var backdropPadding: CGFloat = 42
    @State private var cornerRadius: CGFloat = 14
    @State private var enableShadow: Bool = true
    @State private var enableOnePixelBorder: Bool = PrismSettings.shared.screenshotOnePixelBorder
    @State private var enableMacWindowChrome: Bool = false
    @State private var windowChromeTitle: String = "Prism Studio"
    @State private var enableWatermark: Bool = false
    @State private var watermarkText: String = PrismSettings.shared.defaultWatermarkText
    @State private var watermarkOpacity: Double = 0.45

    @State private var isProcessingVision: Bool = false
    @State private var statusBanner: String?

    public init(baseCGImage: CGImage) {
        self.originalCGImage = baseCGImage
        _currentBaseCGImage = State(initialValue: baseCGImage)
    }

    public var body: some View {
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                GeometryReader { geo in
                    ZStack {
                        Color(nsColor: .underPageBackgroundColor)
                            .ignoresSafeArea()

                        annotatedCanvas
                            .frame(
                                maxWidth: max(geo.size.width - 48, 220),
                                maxHeight: max(geo.size.height - 120, 220)
                            )
                            .position(x: geo.size.width / 2, y: geo.size.height / 2 + 28)
                            .contextMenu {
                                Button("复制并保留编辑状态") {
                                    if let img = renderFinalNSImage() {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.writeObjects([img])
                                        statusBanner = "已复制（保留当前编辑状态）"
                                    }
                                }
                                Button("保存为 PNG...") { saveRenderedPNG() }
                                Button("置顶贴图到桌面") {
                                    if let img = renderFinalNSImage() {
                                        PinnedImageManager.shared.pin(image: img)
                                        statusBanner = "已置顶贴图"
                                    }
                                }
                                Divider()
                                Button("敏感信息一键自动打码") { runAutoRedact() }
                                Button("Vision 一键去背景") { runRemoveBackground() }
                                Button(showStyleInspector ? "隐藏美化与水印面板" : "显示美化与水印面板") {
                                    withAnimation(.spring(duration: 0.22)) { showStyleInspector.toggle() }
                                }
                                Divider()
                                if selectedItemID != nil {
                                    Button("删除选中图层") {
                                        items.removeAll { $0.id == selectedItemID }
                                        selectedItemID = nil
                                        statusBanner = "已删除选中图层"
                                    }
                                }
                                Button("撤销上一笔") {
                                    if let last = items.popLast() { redoStack.append(last) }
                                }
                                .disabled(items.isEmpty)
                                Button("重做") {
                                    if let restored = redoStack.popLast() { items.append(restored) }
                                }
                                .disabled(redoStack.isEmpty)
                            }
                    }
                }

                if showStyleInspector {
                    styleInspectorPanel
                        .frame(width: 268)
                        .padding(.top, 64)
                        .padding(.trailing, 14)
                        .padding(.bottom, 14)
                }
            }

            floatingGlassToolbar
                .padding(.top, 10)
                .padding(.horizontal, 14)
        }
    }

    // MARK: - Top Floating Liquid Glass Toolbar

    private var floatingGlassToolbar: some View {
        VStack(spacing: 6) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(AnnotationItem.Tool.allCases) { tool in
                        Button {
                            selectedTool = tool
                        } label: {
                            Image(systemName: tool.icon)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.glass)
                        .tint(selectedTool == tool ? .accentColor : nil)
                        .help(tool.rawValue)
                    }

                    ColorPicker("", selection: $strokeColor)
                        .labelsHidden()
                        .frame(width: 26)

                    Button {
                        if let last = items.popLast() { redoStack.append(last) }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.glass)
                    .disabled(items.isEmpty)
                    .help("撤销")

                    Button {
                        if let restored = redoStack.popLast() { items.append(restored) }
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .buttonStyle(.glass)
                    .disabled(redoStack.isEmpty)
                    .help("重做")
                }
            }

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if let selID = selectedItemID,
                       let selIdx = items.firstIndex(where: { $0.id == selID }) {
                        if items[selIdx].tool == .text || items[selIdx].tool == .remark {
                            TextField("编辑选中文字...", text: $items[selIdx].textValue)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 150)
                        }
                        Button {
                            var copy = items[selIdx]
                            let shiftedStart = CGPoint(x: min(copy.start.x + 0.03, 0.96), y: min(copy.start.y + 0.03, 0.96))
                            let shiftedEnd = CGPoint(x: min(copy.end.x + 0.03, 0.96), y: min(copy.end.y + 0.03, 0.96))
                            copy = AnnotationItem(
                                tool: copy.tool,
                                start: shiftedStart,
                                end: shiftedEnd,
                                points: copy.points.map { CGPoint(x: min($0.x + 0.03, 0.98), y: min($0.y + 0.03, 0.98)) },
                                color: copy.color,
                                lineWidth: copy.lineWidth,
                                stepNumber: copy.tool == .stepBadge ? nextStepNumber : copy.stepNumber,
                                textValue: copy.textValue
                            )
                            if copy.tool == .stepBadge { nextStepNumber += 1 }
                            items.append(copy)
                            selectedItemID = copy.id
                            statusBanner = "已复制选中图层"
                        } label: {
                            Label("复制图层", systemImage: "plus.square.on.square")
                        }
                        .buttonStyle(.glass)
                        .keyboardShortcut("d", modifiers: [.command])

                        Button {
                            items.removeAll { $0.id == selectedItemID }
                            selectedItemID = nil
                            statusBanner = "已删除选中图层"
                        } label: {
                            Label("删除选中", systemImage: "trash")
                        }
                        .buttonStyle(.glass)
                        .tint(.red)
                        .keyboardShortcut(.delete, modifiers: [])
                    } else if selectedTool == .text || selectedTool == .remark {
                        HStack(spacing: 6) {
                            Text(selectedTool == .remark ? "批注内容:" : "文字:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("输入标注文字...", text: $pendingText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 150)
                        }
                    }

                    Button {
                        runAutoRedact()
                    } label: {
                        Label("自动打码", systemImage: "shield.lefthalf.filled")
                    }
                    .buttonStyle(.glass)
                    .disabled(isProcessingVision)
                    .help("自动识别手机号/邮箱/API Key/IP 并添加马赛克图层")

                    Button {
                        CaptureTableExtractorCoordinator.shared.extractAndPresent(cgImage: currentBaseCGImage)
                    } label: {
                        Label("表格转MD", systemImage: "tablecells")
                    }
                    .buttonStyle(.glass)
                    .help("离线提取图片表格为 Markdown / CSV 及端侧 AI 要点摘要")

                    Button {
                        runRemoveBackground()
                    } label: {
                        Label(isProcessingVision ? "处理中..." : "一键去背景", systemImage: "person.and.background.dotted")
                    }
                    .buttonStyle(.glass)
                    .disabled(isProcessingVision)

                    Button {
                        withAnimation(.spring(duration: 0.22)) {
                            showStyleInspector.toggle()
                        }
                    } label: {
                        Label("美化与套壳", systemImage: "sparkles.rectangle.stack")
                    }
                    .buttonStyle(.glass)
                    .tint(showStyleInspector ? .accentColor : nil)

                    Button("贴图") {
                        if let img = renderFinalNSImage() {
                            PinnedImageManager.shared.pin(image: img)
                            statusBanner = "已置顶贴图"
                        }
                    }
                    .buttonStyle(.glass)

                    Button("复制并保留") {
                        if let img = renderFinalNSImage() {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([img])
                            statusBanner = "已复制（保留当前编辑状态）"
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
                            .lineLimit(1)
                    }
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: - Right Beautify, macOS Window Chrome Shell & Watermark Styling Inspector

    private var styleInspectorPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("美化衬底与设备套壳")
                    .font(.subheadline.bold())

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 70))], spacing: 8) {
                    ForEach(BackdropPreset.allCases) { preset in
                        Button {
                            backdropPreset = preset
                        } label: {
                            VStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(
                                        preset == .none
                                            ? AnyShapeStyle(Color.secondary.opacity(0.18))
                                            : AnyShapeStyle(LinearGradient(colors: preset.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                                    )
                                    .frame(height: 28)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(backdropPreset == preset ? Color.accentColor : Color.clear, lineWidth: 2)
                                    )
                                Text(preset.rawValue)
                                    .font(.caption2)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                if backdropPreset != .none {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("内边距: \(Int(backdropPadding)) px").font(.caption)
                        Slider(value: $backdropPadding, in: 16...96)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("圆角: \(Int(cornerRadius)) px").font(.caption)
                        Slider(value: $cornerRadius, in: 0...32)
                    }
                    Toggle("投影深度", isOn: $enableShadow).font(.caption)
                }

                Toggle("macOS 窗口标题栏套壳", isOn: $enableMacWindowChrome).font(.caption)
                if enableMacWindowChrome {
                    TextField("窗口标题", text: $windowChromeTitle)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                }

                Toggle("1px 精致边框", isOn: $enableOnePixelBorder).font(.caption)

                Divider()

                Text("线宽与水印")
                    .font(.subheadline.bold())

                VStack(alignment: .leading, spacing: 4) {
                    Text("画笔/箭头线宽: \(Int(strokeWidth)) px").font(.caption)
                    Slider(value: $strokeWidth, in: 2...14)
                        .onChange(of: strokeWidth) { _, newVal in
                            if let selID = selectedItemID, let idx = items.firstIndex(where: { $0.id == selID }) {
                                items[idx].lineWidth = newVal
                            }
                        }
                }

                Toggle("添加文字水印", isOn: $enableWatermark).font(.caption)
                if enableWatermark {
                    TextField("水印文字", text: $watermarkText)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    Slider(value: $watermarkOpacity, in: 0.1...0.9)
                }

                Divider()

                Button("重置底图（撤销抠图）") {
                    currentBaseCGImage = originalCGImage
                    statusBanner = "已还原原始截图底图"
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
            .padding(14)
        }
        .prismGlassCard(cornerRadius: 18)
    }

    // MARK: - Interactive Canvas

    private var annotatedCanvas: some View {
        let processedBase = applyPixelEffectsIfNeeded()
        let nsImage = NSImage(
            cgImage: processedBase,
            size: NSSize(width: processedBase.width, height: processedBase.height)
        )
        let hasBackdrop = backdropPreset != .none
        let effectiveRadius = (hasBackdrop || enableMacWindowChrome) ? max(cornerRadius, 10) : 0

        return ZStack {
            if hasBackdrop {
                LinearGradient(
                    colors: backdropPreset.colors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .clipShape(RoundedRectangle(cornerRadius: effectiveRadius + 8, style: .continuous))
            }

            VStack(spacing: 0) {
                if enableMacWindowChrome {
                    HStack(spacing: 7) {
                        Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 11, height: 11)
                        Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 11, height: 11)
                        Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 11, height: 11)
                        Spacer()
                        Text(windowChromeTitle)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                        Spacer()
                        Color.clear.frame(width: 46, height: 11)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(Color(red: 0.15, green: 0.16, blue: 0.19))
                }

                GeometryReader { proxy in
                    ZStack {
                        Image(nsImage: nsImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)

                        // Spotlight dimming mask if any spotlight annotations exist
                        let spotlights = (items + (activeDraft.map { [$0] } ?? [])).filter { $0.tool == .spotlight }
                        if !spotlights.isEmpty {
                            Canvas { ctx, size in
                                var full = Path(CGRect(origin: .zero, size: size))
                                for spot in spotlights {
                                    let rect = rectFromNormalized(spot.start, spot.end, in: size)
                                    full.addRoundedRect(in: rect, cornerSize: CGSize(width: 8, height: 8))
                                }
                                ctx.fill(full, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
                            }
                            .allowsHitTesting(false)
                        }

                        // Vector annotations + Endpoint Resize Handles + Zoom Loupes + Watermark
                        Canvas { context, size in
                            let allItems = items + (activeDraft.map { [$0] } ?? [])
                            for item in allItems {
                                draw(item: item, in: &context, canvasSize: size, sourceImage: processedBase)
                                if item.id == selectedItemID {
                                    let bounds = boundingRect(for: item, in: size).insetBy(dx: -6, dy: -6)
                                    context.stroke(
                                        Path(roundedRect: bounds, cornerRadius: 6),
                                        with: .color(.cyan),
                                        style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                                    )
                                    if item.tool != .pen && item.tool != .stepBadge && item.tool != .text {
                                        let h1 = denormalize(item.start, in: size)
                                        let h2 = denormalize(item.end, in: size)
                                        for hp in [h1, h2] {
                                            let handleRect = CGRect(x: hp.x - 5.5, y: hp.y - 5.5, width: 11, height: 11)
                                            context.fill(Path(ellipseIn: handleRect), with: .color(.white))
                                            context.stroke(Path(ellipseIn: handleRect), with: .color(.cyan), lineWidth: 2.2)
                                        }
                                    }
                                }
                            }

                            if enableWatermark && !watermarkText.isEmpty {
                                context.draw(
                                    Text(watermarkText)
                                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                                        .foregroundStyle(.white.opacity(watermarkOpacity)),
                                    at: CGPoint(x: size.width - 14, y: size.height - 14),
                                    anchor: .bottomTrailing
                                )
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    let normStart = normalize(value.startLocation, in: proxy.size)
                                    let normEnd = normalize(value.location, in: proxy.size)

                                    if selectedTool == .select {
                                        if dragMoveOriginItem == nil && draggingHandleIsStart == nil {
                                            // First check if dragging start/end resize handle of currently selected item
                                            if let selID = selectedItemID,
                                               let selItem = items.first(where: { $0.id == selID }),
                                               selItem.tool != .pen && selItem.tool != .stepBadge && selItem.tool != .text {
                                                let p1 = denormalize(selItem.start, in: proxy.size)
                                                let p2 = denormalize(selItem.end, in: proxy.size)
                                                if hypot(value.startLocation.x - p1.x, value.startLocation.y - p1.y) <= 13 {
                                                    draggingHandleIsStart = true
                                                    dragMoveOriginItem = selItem
                                                } else if hypot(value.startLocation.x - p2.x, value.startLocation.y - p2.y) <= 13 {
                                                    draggingHandleIsStart = false
                                                    dragMoveOriginItem = selItem
                                                }
                                            }
                                            if draggingHandleIsStart == nil {
                                                if let hit = hitTestItem(at: value.startLocation, in: proxy.size) {
                                                    selectedItemID = hit.id
                                                    dragMoveOriginItem = hit
                                                } else {
                                                    selectedItemID = nil
                                                }
                                            }
                                        }
                                        if let origin = dragMoveOriginItem,
                                           let idx = items.firstIndex(where: { $0.id == origin.id }) {
                                            if let isStartHandle = draggingHandleIsStart {
                                                if isStartHandle {
                                                    items[idx].start = normEnd
                                                } else {
                                                    items[idx].end = normEnd
                                                }
                                            } else {
                                                let dx = normEnd.x - normStart.x
                                                let dy = normEnd.y - normStart.y
                                                items[idx].start = CGPoint(x: origin.start.x + dx, y: origin.start.y + dy)
                                                items[idx].end = CGPoint(x: origin.end.x + dx, y: origin.end.y + dy)
                                                items[idx].points = origin.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                                            }
                                        }
                                        return
                                    }

                                    if activeDraft == nil {
                                        activeDraft = AnnotationItem(
                                            tool: selectedTool,
                                            start: normStart,
                                            end: normEnd,
                                            points: [normStart, normEnd],
                                            color: strokeColor,
                                            lineWidth: strokeWidth,
                                            stepNumber: nextStepNumber,
                                            textValue: pendingText
                                        )
                                    } else {
                                        activeDraft?.end = normEnd
                                        if selectedTool == .pen {
                                            activeDraft?.points.append(normEnd)
                                        }
                                    }
                                }
                                .onEnded { _ in
                                    if selectedTool == .select {
                                        dragMoveOriginItem = nil
                                        draggingHandleIsStart = nil
                                        return
                                    }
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
            }
            .clipShape(RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous)
                    .strokeBorder(.primary.opacity(enableOnePixelBorder ? 0.28 : 0), lineWidth: 1)
            )
            .shadow(color: .black.opacity((hasBackdrop || enableMacWindowChrome) && enableShadow ? 0.34 : 0), radius: 20, y: 12)
            .padding(hasBackdrop ? backdropPadding : 0)
        }
    }

    // MARK: - Layer Hit Testing & Auto-Redact

    private func boundingRect(for item: AnnotationItem, in size: CGSize) -> CGRect {
        if item.tool == .pen && !item.points.isEmpty {
            let xs = item.points.map { $0.x * size.width }
            let ys = item.points.map { $0.y * size.height }
            let minX = xs.min() ?? 0, maxX = xs.max() ?? 0
            let minY = ys.min() ?? 0, maxY = ys.max() ?? 0
            return CGRect(x: minX, y: minY, width: max(maxX - minX, 24), height: max(maxY - minY, 24))
        }
        let r = rectFromNormalized(item.start, item.end, in: size)
        if r.width < 24 || r.height < 24 {
            let c = denormalize(item.end, in: size)
            return CGRect(x: c.x - 18, y: c.y - 18, width: 36, height: 36)
        }
        return r
    }

    private func hitTestItem(at point: CGPoint, in size: CGSize) -> AnnotationItem? {
        for item in items.reversed() {
            if boundingRect(for: item, in: size).insetBy(dx: -10, dy: -10).contains(point) {
                return item
            }
        }
        return nil
    }

    private func runAutoRedact() {
        isProcessingVision = true
        let source = currentBaseCGImage
        Task { @MainActor in
            let matches = await SensitiveInfoRedactor.detectSensitiveBoxes(in: source)
            isProcessingVision = false
            if matches.isEmpty {
                statusBanner = "未检测到敏感信息（手机号/邮箱/API Key/IP）"
            } else {
                for m in matches {
                    let r = m.normalizedTopLeftRect
                    items.append(
                        AnnotationItem(
                            tool: .mosaic,
                            start: CGPoint(x: r.minX, y: r.minY),
                            end: CGPoint(x: r.maxX, y: r.maxY),
                            points: [],
                            color: .black,
                            lineWidth: 1,
                            stepNumber: 0,
                            textValue: m.kind
                        )
                    )
                }
                statusBanner = "已自动打码 \(matches.count) 处敏感信息（可用选择工具调整或删除）"
            }
        }
    }

    // MARK: - Drawing Primitives

    private func normalize(_ pt: CGPoint, in size: CGSize) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGPoint(x: min(max(pt.x / size.width, 0), 1), y: min(max(pt.y / size.height, 0), 1))
    }

    private func denormalize(_ pt: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: pt.x * size.width, y: pt.y * size.height)
    }

    private func rectFromNormalized(_ s: CGPoint, _ e: CGPoint, in size: CGSize) -> CGRect {
        let p1 = denormalize(s, in: size)
        let p2 = denormalize(e, in: size)
        return CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
    }

    private func draw(item: AnnotationItem, in context: inout GraphicsContext, canvasSize: CGSize, sourceImage: CGImage) {
        let p1 = denormalize(item.start, in: canvasSize)
        let p2 = denormalize(item.end, in: canvasSize)
        let rect = rectFromNormalized(item.start, item.end, in: canvasSize)

        switch item.tool {
        case .select:
            break
        case .remark:
            // 1Capture Remark: Arrow pointing to p1 + rounded callout note box anchored at p2
            var arrowPath = Path()
            arrowPath.move(to: p2)
            arrowPath.addLine(to: p1)
            let angle = atan2(p1.y - p2.y, p1.x - p2.x)
            let head: CGFloat = 14
            arrowPath.move(to: p1)
            arrowPath.addLine(to: CGPoint(x: p1.x + head * cos(angle + .pi * 0.82), y: p1.y + head * sin(angle + .pi * 0.82)))
            arrowPath.move(to: p1)
            arrowPath.addLine(to: CGPoint(x: p1.x + head * cos(angle - .pi * 0.82), y: p1.y + head * sin(angle - .pi * 0.82)))
            context.stroke(arrowPath, with: .color(item.color), style: StrokeStyle(lineWidth: max(item.lineWidth - 1, 2.5), lineCap: .round))

            let label = item.textValue.isEmpty ? "批注" : item.textValue
            let boxWidth = max(CGFloat(label.count) * 13 + 24, 72)
            let boxRect = CGRect(x: p2.x - boxWidth / 2, y: p2.y - 16, width: boxWidth, height: 32)
            let bubble = Path(roundedRect: boxRect, cornerRadius: 10)
            context.fill(bubble, with: .color(item.color))
            context.stroke(bubble, with: .color(.white.opacity(0.65)), lineWidth: 1)
            context.draw(
                Text(label).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white),
                at: CGPoint(x: boxRect.midX, y: boxRect.midY)
            )

        case .rectangle:
            context.stroke(Path(roundedRect: rect, cornerRadius: 5), with: .color(item.color), lineWidth: item.lineWidth)

        case .ellipse:
            context.stroke(Path(ellipseIn: rect), with: .color(item.color), lineWidth: item.lineWidth)

        case .pen:
            guard item.points.count >= 2 else { return }
            var path = Path()
            path.move(to: denormalize(item.points[0], in: canvasSize))
            for pt in item.points.dropFirst() {
                path.addLine(to: denormalize(pt, in: canvasSize))
            }
            context.stroke(path, with: .color(item.color), style: StrokeStyle(lineWidth: item.lineWidth, lineCap: .round, lineJoin: .round))

        case .highlighter:
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            context.stroke(path, with: .color(item.color.opacity(0.36)), style: StrokeStyle(lineWidth: 20, lineCap: .round))

        case .arrow:
            var path = Path()
            path.move(to: p1)
            path.addLine(to: p2)
            let angle = atan2(p2.y - p1.y, p2.x - p1.x)
            let headLength: CGFloat = 17
            path.move(to: p2)
            path.addLine(to: CGPoint(x: p2.x + headLength * cos(angle + .pi * 0.82), y: p2.y + headLength * sin(angle + .pi * 0.82)))
            path.move(to: p2)
            path.addLine(to: CGPoint(x: p2.x + headLength * cos(angle - .pi * 0.82), y: p2.y + headLength * sin(angle - .pi * 0.82)))
            context.stroke(path, with: .color(item.color), style: StrokeStyle(lineWidth: item.lineWidth, lineCap: .round))

        case .curvedArrow:
            let mid = CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2)
            let dx = p2.x - p1.x
            let dy = p2.y - p1.y
            let dist = max(hypot(dx, dy), 1)
            let bend = min(dist * 0.28, 80)
            let ctrl = CGPoint(x: mid.x - (dy / dist) * bend, y: mid.y + (dx / dist) * bend)
            var path = Path()
            path.move(to: p1)
            path.addQuadCurve(to: p2, control: ctrl)
            let tangentAngle = atan2(p2.y - ctrl.y, p2.x - ctrl.x)
            let headLength: CGFloat = 17
            path.move(to: p2)
            path.addLine(to: CGPoint(x: p2.x + headLength * cos(tangentAngle + .pi * 0.82), y: p2.y + headLength * sin(tangentAngle + .pi * 0.82)))
            path.move(to: p2)
            path.addLine(to: CGPoint(x: p2.x + headLength * cos(tangentAngle - .pi * 0.82), y: p2.y + headLength * sin(tangentAngle - .pi * 0.82)))
            context.stroke(path, with: .color(item.color), style: StrokeStyle(lineWidth: item.lineWidth, lineCap: .round))

        case .stepBadge:
            let badgeRect = CGRect(x: p1.x - 15, y: p1.y - 15, width: 30, height: 30)
            context.fill(Path(ellipseIn: badgeRect), with: .color(item.color))
            context.stroke(Path(ellipseIn: badgeRect), with: .color(.white), lineWidth: 2)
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

        case .zoomLoupe:
            // Circular 2.2x magnified loupe centered at p1 with radius from drag distance
            let radius = max(hypot(p2.x - p1.x, p2.y - p1.y), 38)
            let loupeRect = CGRect(x: p1.x - radius, y: p1.y - radius, width: radius * 2, height: radius * 2)
            let srcCenterX = item.start.x * CGFloat(sourceImage.width)
            let srcCenterY = item.start.y * CGFloat(sourceImage.height)
            let cropRadius = (radius / max(canvasSize.width, 1)) * CGFloat(sourceImage.width) / 2.2
            let cropRect = CGRect(
                x: max(srcCenterX - cropRadius, 0),
                y: max(srcCenterY - cropRadius, 0),
                width: min(cropRadius * 2, CGFloat(sourceImage.width)),
                height: min(cropRadius * 2, CGFloat(sourceImage.height))
            ).integral
            if let zoomedCG = sourceImage.cropping(to: cropRect) {
                let circle = Path(ellipseIn: loupeRect)
                context.drawLayer { layerCtx in
                    layerCtx.clip(to: circle)
                    layerCtx.draw(Image(decorative: zoomedCG, scale: 1.0), in: loupeRect)
                }
                context.stroke(circle, with: .color(.white), lineWidth: 3)
                context.stroke(circle, with: .color(item.color), lineWidth: 1.5)
            }

        case .spotlight:
            context.stroke(Path(roundedRect: rect, cornerRadius: 8), with: .color(.white.opacity(0.85)), lineWidth: 1.5)

        case .mosaic, .colorfulBlur, .gaussianBlur, .smartErase:
            if activeDraft?.id == item.id {
                context.stroke(Path(rect), with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            }
        }
    }

    // MARK: - CoreImage Pixel Effects (Mosaic / Colorful Blur / Gaussian Blur / Smart Erase)

    private func applyPixelEffectsIfNeeded() -> CGImage {
        let pixelItems = items.filter {
            $0.tool == .mosaic || $0.tool == .colorfulBlur || $0.tool == .gaussianBlur || $0.tool == .smartErase
        }
        guard !pixelItems.isEmpty else { return currentBaseCGImage }

        let ciContext = CIContext()
        let baseCI = CIImage(cgImage: currentBaseCGImage)
        let extent = baseCI.extent

        var mosaicCI: CIImage?
        var colorfulCI: CIImage?
        var gaussianCI: CIImage?
        var composite = baseCI

        for item in pixelItems {
            let minX = min(item.start.x, item.end.x) * extent.width
            let maxX = max(item.start.x, item.end.x) * extent.width
            let minY = (1.0 - max(item.start.y, item.end.y)) * extent.height
            let maxY = (1.0 - min(item.start.y, item.end.y)) * extent.height
            let cropRect = CGRect(x: minX, y: minY, width: max(maxX - minX, 4), height: max(maxY - minY, 4)).intersection(extent)
            guard !cropRect.isEmpty else { continue }

            switch item.tool {
            case .mosaic:
                let filtered = mosaicCI ?? CaptureImageProcessor.makeMosaicCI(from: baseCI)
                mosaicCI = filtered
                composite = filtered.cropped(to: cropRect).composited(over: composite)
            case .colorfulBlur:
                let filtered = colorfulCI ?? CaptureImageProcessor.makeColorfulBlurredCI(from: baseCI)
                colorfulCI = filtered
                composite = filtered.cropped(to: cropRect).composited(over: composite)
            case .gaussianBlur:
                let filtered = gaussianCI ?? CaptureImageProcessor.makeGaussianBlurredCI(from: baseCI)
                gaussianCI = filtered
                composite = filtered.cropped(to: cropRect).composited(over: composite)
            case .smartErase:
                composite = CaptureImageProcessor.applySmartErase(to: composite, pixelRect: cropRect, extent: extent)
            default:
                break
            }
        }

        return ciContext.createCGImage(composite, from: extent) ?? currentBaseCGImage
    }

    private func runRemoveBackground() {
        isProcessingVision = true
        statusBanner = "Apple Vision 正在智能抠图..."
        let target = currentBaseCGImage
        Task { @MainActor in
            defer { isProcessingVision = false }
            do {
                let cutout = try await CaptureImageProcessor.removeBackground(from: target)
                currentBaseCGImage = cutout
                statusBanner = "已去除背景（透明 PNG）"
            } catch {
                statusBanner = "未检测到可分离前景主体"
            }
        }
    }

    @MainActor
    private func renderFinalNSImage() -> NSImage? {
        let hasBackdrop = backdropPreset != .none
        let exportWidth = CGFloat(currentBaseCGImage.width) + (hasBackdrop ? backdropPadding * 2 : 0)
        let exportHeight = CGFloat(currentBaseCGImage.height) + (hasBackdrop ? backdropPadding * 2 : 0) + (enableMacWindowChrome ? 30 : 0)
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
