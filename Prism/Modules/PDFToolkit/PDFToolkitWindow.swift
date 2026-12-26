import AppKit
import CoreImage
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// 100% Native `PDFKit` Reader & Essential PDF Toolkit Window featuring Liquid Glass `NavigationSplitView`,
/// outline & thumbnail sidebar, standard PDF annotations, page reordering/rotation, merge/split, and compression.
@MainActor
public final class PDFToolkitCoordinator {
    public static let shared = PDFToolkitCoordinator()

    private var openWindows: [NSWindow] = []

    private init() {}

    public func openDocument(at url: URL? = nil) {
        guard PrismSettings.shared.isPDFToolkitEnabled else { return }
        let view = PDFToolkitWorkspaceView(initialURL: url)
        let controller = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: controller)
        window.title = url?.lastPathComponent ?? "Prism PDF 阅读与工具箱"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.tabbingMode = .preferred
        window.setContentSize(NSSize(width: 1080, height: 740))
        window.center()
        window.setFrameAutosaveName("PrismPDFToolkitWindow")
        openWindows.append(window)
        DockPolicyCoordinator.shared.registerRegularWindow(window)
    }
}

@MainActor
private final class PDFViewBridgeHolder {
    weak var pdfView: PDFView?
}

public struct PDFToolkitWorkspaceView: View {
    @State private var documentURL: URL?
    @State private var pdfDocument: PDFDocument?
    @State private var bridge = PDFViewBridgeHolder()
    @State private var sidebarTab: SidebarMode = .thumbnails
    @State private var displayMode: PDFDisplayMode = .singlePageContinuous
    @State private var smartDarkMode: Bool = PrismSettings.shared.pdfSmartDarkMode
    @State private var searchQuery: String = ""
    @State private var searchMatches: [PDFSelection] = []
    @State private var currentPageIndex: Int = 0
    @State private var pageCount: Int = 0
    @State private var showEncryptSheet: Bool = false
    @State private var passwordInput: String = ""
    @State private var showSplitSheet: Bool = false
    @State private var showSignatureSheet: Bool = false
    @State private var splitStartPage: Int = 1
    @State private var splitEndPage: Int = 1
    @State private var statusBanner: String?

    public enum SidebarMode: String, CaseIterable, Identifiable {
        case thumbnails = "缩略图编排"
        case outline = "目录大纲"
        case search = "全文搜索"

        public var id: String { rawValue }
    }

    public init(initialURL: URL? = nil) {
        _documentURL = State(initialValue: initialURL)
    }

    public var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            ZStack(alignment: .bottom) {
                if let doc = pdfDocument {
                    NativePDFKitContainer(
                        document: doc,
                        displayMode: displayMode,
                        smartDarkMode: smartDarkMode,
                        bridge: bridge,
                        onPageChanged: { idx in
                            currentPageIndex = idx
                        }
                    )

                    floatingAnnotationAndPageBar
                        .padding(.bottom, 14)
                } else {
                    emptyPDFDropZone
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    pickPDFFile()
                } label: {
                    Label("打开 PDF", systemImage: "doc.richtext")
                }

                Button {
                    smartDarkMode.toggle()
                    PrismSettings.shared.pdfSmartDarkMode = smartDarkMode
                } label: {
                    Label(smartDarkMode ? "退出暗黑阅读" : "智能暗黑模式", systemImage: smartDarkMode ? "sun.max.fill" : "moon.fill")
                }
                .help("智能反色护眼阅读（保持彩图色相自然）")

                Button {
                    showSignatureSheet = true
                } label: {
                    Label("手写签名", systemImage: "signature")
                }
                .disabled(pdfDocument == nil)
                .help("使用触控板/鼠标绘制矢量签名并盖章到当前页")

                Menu("阅读视图") {
                    Button("单页连续") { displayMode = .singlePageContinuous }
                    Button("单页翻页") { displayMode = .singlePage }
                    Button("双页对开连续") { displayMode = .twoUpContinuous }
                    Button("双页对开") { displayMode = .twoUp }
                }

                Menu("PDF 工具箱") {
                    Button("合并多份 PDF...") { runMergePDFsFlow() }
                    Button("多张图片合成 PDF...") { runImagesToPDFFlow() }
                    Divider()
                    Button("按页码区间拆分提取...") {
                        splitStartPage = 1
                        splitEndPage = max(pageCount, 1)
                        showSplitSheet = true
                    }
                    .disabled(pdfDocument == nil)

                    Menu("离线压缩瘦身导出") {
                        ForEach(PDFOperationsService.CompressionQuality.allCases) { q in
                            Button(q.rawValue) { runCompressFlow(quality: q) }
                        }
                    }
                    .disabled(pdfDocument == nil)

                    Button("加密并设置打开密码...") {
                        passwordInput = ""
                        showEncryptSheet = true
                    }
                    .disabled(pdfDocument == nil)

                    Button("导出所有页为 PNG 图片...") { runExportImagesFlow() }
                        .disabled(pdfDocument == nil)

                    Divider()

                    Button("扫描件离线 OCR 提取全文...") { runFullDocumentOCR() }
                        .disabled(pdfDocument == nil)

                    Button("导出双层可搜索 OCR PDF...") { runExportSearchableOCRPDF() }
                        .disabled(pdfDocument == nil)
                }

                if pdfDocument != nil {
                    Button("保存修改") {
                        saveCurrentDocument()
                    }
                }
            }
        }
        .sheet(isPresented: $showEncryptSheet) {
            encryptSheetView
        }
        .sheet(isPresented: $showSplitSheet) {
            splitSheetView
        }
        .sheet(isPresented: $showSignatureSheet) {
            SignaturePadSheet(
                onInsertSignature: { strokes, padSize, color in
                    showSignatureSheet = false
                    if let page = bridge.pdfView?.currentPage ?? pdfDocument?.page(at: currentPageIndex) {
                        PDFOperationsService.stampInkSignature(
                            strokes: strokes,
                            padSize: padSize,
                            color: color,
                            onto: page
                        )
                        bridge.pdfView?.layoutDocumentView()
                        statusBanner = "已插入矢量手写签名到第 \(currentPageIndex + 1) 页"
                    }
                },
                onCancel: {
                    showSignatureSheet = false
                }
            )
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let first = urls.first else { return false }
            if first.pathExtension.lowercased() == "pdf" {
                loadPDF(from: first)
                return true
            }
            return false
        }
        .onAppear {
            if let url = documentURL {
                loadPDF(from: url)
            }
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        VStack(spacing: 8) {
            Picker("", selection: $sidebarTab) {
                ForEach(SidebarMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 10)
            .padding(.top, 8)

            switch sidebarTab {
            case .thumbnails:
                thumbnailOrganizerList
            case .outline:
                outlineListView
            case .search:
                searchSidebarView
            }
        }
    }

    private var thumbnailOrganizerList: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if let doc = pdfDocument {
                    ForEach(0..<pageCount, id: \.self) { idx in
                        if let page = doc.page(at: idx) {
                            pageThumbnailCard(doc: doc, page: page, index: idx)
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    private func pageThumbnailCard(doc: PDFDocument, page: PDFPage, index: Int) -> some View {
        let thumb = page.thumbnail(of: NSSize(width: 140, height: 190), for: .mediaBox)
        return VStack(spacing: 6) {
            Image(nsImage: thumb)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(index == currentPageIndex ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: 2)
                )

            HStack(spacing: 6) {
                Text("第 \(index + 1) 页")
                    .font(.caption2.monospacedDigit())

                Spacer()

                Button {
                    page.rotation = (page.rotation + 90) % 360
                    bridge.pdfView?.layoutDocumentView()
                } label: {
                    Image(systemName: "rotate.right")
                }
                .buttonStyle(.plain)
                .help("旋转此页")

                if index > 0 {
                    Button {
                        doc.exchangePage(at: index, withPageAt: index - 1)
                        currentPageIndex = index - 1
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .buttonStyle(.plain)
                    .help("上移一页")
                }

                if pageCount > 1 {
                    Button {
                        doc.removePage(at: index)
                        pageCount = doc.pageCount
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .help("删除此页")
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(index == currentPageIndex ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .onTapGesture {
            currentPageIndex = index
            bridge.pdfView?.go(to: page)
        }
    }

    private var outlineListView: some View {
        List {
            if let root = pdfDocument?.outlineRoot, root.numberOfChildren > 0 {
                ForEach(0..<root.numberOfChildren, id: \.self) { idx in
                    if let child = root.child(at: idx) {
                        Button(child.label ?? "章节 \(idx + 1)") {
                            if let dest = child.destination {
                                bridge.pdfView?.go(to: dest)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text("当前文档无目录书签")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var searchSidebarView: some View {
        VStack(spacing: 8) {
            TextField("搜索文档内容...", text: $searchQuery)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10)
                .onSubmit {
                    if let doc = pdfDocument, !searchQuery.isEmpty {
                        searchMatches = doc.findString(searchQuery, withOptions: .caseInsensitive)
                    }
                }

            List(Array(searchMatches.enumerated()), id: \.offset) { _, sel in
                Button {
                    bridge.pdfView?.setCurrentSelection(sel, animate: true)
                    bridge.pdfView?.scrollSelectionToVisible(nil)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sel.string ?? "")
                            .font(.caption)
                            .lineLimit(2)
                        if let pageLabel = sel.pages.first?.label {
                            Text("第 \(pageLabel) 页")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Floating Liquid Glass Annotation & Zoom Bar

    private var floatingAnnotationAndPageBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Text("页码 \(currentPageIndex + 1) / \(max(pageCount, 1))")
                    .font(.caption.monospacedDigit())

                Divider().frame(height: 14)

                Button {
                    applyTextMarkup(type: .highlight, color: .systemYellow)
                } label: {
                    Label("高亮", systemImage: "highlighter")
                }

                Button {
                    applyTextMarkup(type: .underline, color: .systemCyan)
                } label: {
                    Label("下划线", systemImage: "underline")
                }

                Button {
                    applyTextMarkup(type: .strikeOut, color: .systemRed)
                } label: {
                    Label("删除线", systemImage: "strikethrough")
                }

                Button {
                    insertStickyNoteOnCurrentPage()
                } label: {
                    Label("便签", systemImage: "note.text.badge.plus")
                }

                Divider().frame(height: 14)

                Button {
                    bridge.pdfView?.zoomOut(nil)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }

                Button {
                    bridge.pdfView?.autoScales = true
                } label: {
                    Text("自适应")
                }

                Button {
                    bridge.pdfView?.zoomIn(nil)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }

                if let statusBanner {
                    Text(statusBanner)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .prismClearGlassCapsule()
        }
    }

    private var emptyPDFDropZone: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.richtext.fill")
                .font(.system(size: 56))
                .foregroundStyle(.cyan)
            Text("拖入 PDF 文档阅读批注，或直接使用上方工具箱合并/图片转 PDF")
                .font(.title3.weight(.semibold))
            Text("100% 原生 PDFKit 渲染 · 支持高亮下划线批注、页面重排旋转、离线瘦身压缩、密码加密与扫描件 OCR")
                .font(.caption)
                .foregroundStyle(.secondary)
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    Button("打开 PDF 文档...") { pickPDFFile() }
                        .buttonStyle(.glassProminent)
                    Button("合并多份 PDF...") { runMergePDFsFlow() }
                        .buttonStyle(.glass)
                    Button("多图合成 PDF...") { runImagesToPDFFlow() }
                        .buttonStyle(.glass)
                }
            }
        }
        .padding(34)
        .prismGlassCard(cornerRadius: 24)
    }

    // MARK: - Sheets & Actions

    private var encryptSheetView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("设置 PDF 打开密码加密导出")
                .font(.headline)
            SecureField("输入打开密码", text: $passwordInput)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showEncryptSheet = false }
                Button("导出加密 PDF") {
                    showEncryptSheet = false
                    exportEncryptedPDF()
                }
                .buttonStyle(.glassProminent)
                .disabled(passwordInput.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private var splitSheetView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("按页码区间提取为新 PDF")
                .font(.headline)
            HStack {
                Stepper("起始页: \(splitStartPage)", value: $splitStartPage, in: 1...max(pageCount, 1))
                Stepper("结束页: \(splitEndPage)", value: $splitEndPage, in: splitStartPage...max(pageCount, 1))
            }
            HStack {
                Spacer()
                Button("取消") { showSplitSheet = false }
                Button("提取并保存") {
                    showSplitSheet = false
                    exportSplitRange()
                }
                .buttonStyle(.glassProminent)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func pickPDFFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            loadPDF(from: url)
        }
    }

    private func loadPDF(from url: URL) {
        guard let doc = PDFDocument(url: url) else { return }
        documentURL = url
        pdfDocument = doc
        pageCount = doc.pageCount
        currentPageIndex = 0
        searchMatches = []
        statusBanner = "已载入 \(doc.pageCount) 页"
    }

    private func applyTextMarkup(type: PDFAnnotationSubtype, color: NSColor) {
        guard let pdfView = bridge.pdfView,
              let selection = pdfView.currentSelection else {
            statusBanner = "请先在正文中划选文字再添加批注"
            return
        }
        for lineSelection in selection.selectionsByLine() {
            guard let page = lineSelection.pages.first else { continue }
            let bounds = lineSelection.bounds(for: page)
            let annotation = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
            annotation.color = color
            page.addAnnotation(annotation)
        }
        pdfView.clearSelection()
        statusBanner = "已添加批注"
    }

    private func insertStickyNoteOnCurrentPage() {
        guard let page = bridge.pdfView?.currentPage else { return }
        let box = page.bounds(for: .mediaBox)
        let noteBounds = CGRect(x: box.maxX - 48, y: box.maxY - 48, width: 28, height: 28)
        let note = PDFAnnotation(bounds: noteBounds, forType: .text, withProperties: nil)
        note.color = .systemYellow
        note.contents = "Prism 批注 (\(Date().formatted(date: .numeric, time: .shortened)))"
        page.addAnnotation(note)
        statusBanner = "已在当前页右上角插入便签"
    }

    private func saveCurrentDocument() {
        guard let doc = pdfDocument else { return }
        if let url = documentURL {
            doc.write(to: url)
            statusBanner = "已保存至原文件"
        } else {
            let save = NSSavePanel()
            save.allowedContentTypes = [.pdf]
            if save.runModal() == .OK, let url = save.url {
                doc.write(to: url)
                documentURL = url
                statusBanner = "已保存"
            }
        }
    }

    private func runMergePDFsFlow() {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.pdf]
        open.allowsMultipleSelection = true
        open.prompt = "选择要合并的多份 PDF"
        guard open.runModal() == .OK, open.urls.count >= 2 else { return }

        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        save.nameFieldStringValue = "Merged.pdf"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        try? PDFOperationsService.mergePDFs(urls: open.urls, outputURL: outURL)
        loadPDF(from: outURL)
        statusBanner = "已合并 \(open.urls.count) 份 PDF"
    }

    private func runImagesToPDFFlow() {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.image]
        open.allowsMultipleSelection = true
        open.prompt = "选择图片合成 PDF"
        guard open.runModal() == .OK, !open.urls.isEmpty else { return }

        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        save.nameFieldStringValue = "ImagesCombined.pdf"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        PDFOperationsService.imagesToPDF(imageURLs: open.urls, outputURL: outURL)
        loadPDF(from: outURL)
        statusBanner = "已将 \(open.urls.count) 张图片合成为 PDF"
    }

    private func runCompressFlow(quality: PDFOperationsService.CompressionQuality) {
        guard let doc = pdfDocument else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        let base = documentURL?.deletingPathExtension().lastPathComponent ?? "Document"
        save.nameFieldStringValue = "\(base)-Compressed.pdf"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        PDFOperationsService.compressPDF(document: doc, quality: quality, outputURL: outURL)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: outURL.path),
           let newSize = attrs[.size] as? Int64 {
            statusBanner = "瘦身完成：\(ByteCountFormatter.string(fromByteCount: newSize, countStyle: .file))"
        }
    }

    private func exportEncryptedPDF() {
        guard let doc = pdfDocument, !passwordInput.isEmpty else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        let base = documentURL?.deletingPathExtension().lastPathComponent ?? "Document"
        save.nameFieldStringValue = "\(base)-Protected.pdf"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        if PDFOperationsService.writeEncrypted(
            document: doc,
            userPassword: passwordInput,
            ownerPassword: passwordInput,
            outputURL: outURL
        ) {
            statusBanner = "已导出加密 PDF"
        }
    }

    private func exportSplitRange() {
        guard let doc = pdfDocument else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        let base = documentURL?.deletingPathExtension().lastPathComponent ?? "Document"
        save.nameFieldStringValue = "\(base)-P\(splitStartPage)-\(splitEndPage).pdf"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        PDFOperationsService.extractPageRange(from: doc, range: splitStartPage...splitEndPage, outputURL: outURL)
        statusBanner = "已提取第 \(splitStartPage)~\(splitEndPage) 页"
    }

    private func runExportImagesFlow() {
        guard let doc = pdfDocument else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.canCreateDirectories = true
        open.prompt = "导出 PNG 到此文件夹"
        guard open.runModal() == .OK, let dir = open.url else { return }

        try? PDFOperationsService.exportPagesAsPNG(document: doc, outputDirectory: dir)
        statusBanner = "已导出全部 \(doc.pageCount) 页为 PNG"
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    private func runFullDocumentOCR() {
        guard let doc = pdfDocument else { return }
        statusBanner = "正在离线 Vision OCR 识别..."
        Task { @MainActor in
            let text = await PDFOperationsService.recognizeAllPagesText(document: doc)
            if !text.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                statusBanner = "全文 OCR 完成并已复制到剪贴板"
            } else {
                statusBanner = "未识别到文本"
            }
        }
    }

    private func runExportSearchableOCRPDF() {
        guard let doc = pdfDocument else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        let base = documentURL?.deletingPathExtension().lastPathComponent ?? "Document"
        save.nameFieldStringValue = "\(base)-SearchableOCR.pdf"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        statusBanner = "正在生成双层可搜索 OCR PDF（离线 Vision）..."
        Task { @MainActor in
            let lines = await PDFOperationsService.exportSearchableOCRPDF(document: doc, outputURL: outURL)
            statusBanner = "双层 OCR PDF 已导出（嵌入 \(lines) 行可搜索文本）"
            NSWorkspace.shared.activateFileViewerSelecting([outURL])
        }
    }
}

private struct NativePDFKitContainer: NSViewRepresentable {
    let document: PDFDocument
    let displayMode: PDFDisplayMode
    let smartDarkMode: Bool
    let bridge: PDFViewBridgeHolder
    let onPageChanged: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPageChanged: onPageChanged)
    }

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView(frame: .zero)
        pdfView.wantsLayer = true
        pdfView.autoScales = true
        pdfView.displaysPageBreaks = true
        pdfView.displayMode = displayMode
        pdfView.document = document
        applyDarkModeFilter(to: pdfView, enabled: smartDarkMode)
        bridge.pdfView = pdfView
        context.coordinator.observe(pdfView: pdfView)
        return pdfView
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document !== document {
            nsView.document = document
        }
        if nsView.displayMode != displayMode {
            nsView.displayMode = displayMode
        }
        applyDarkModeFilter(to: nsView, enabled: smartDarkMode)
        bridge.pdfView = nsView
    }

    private func applyDarkModeFilter(to pdfView: PDFView, enabled: Bool) {
        if enabled {
            if let invert = CIFilter(name: "CIColorInvert"),
               let hue = CIFilter(name: "CIHueAdjust", parameters: [kCIInputAngleKey: Double.pi]) {
                pdfView.contentFilters = [invert, hue]
            }
        } else {
            pdfView.contentFilters = []
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        let onPageChanged: (Int) -> Void

        init(onPageChanged: @escaping (Int) -> Void) {
            self.onPageChanged = onPageChanged
        }

        func observe(pdfView: PDFView) {
            NotificationCenter.default.removeObserver(self, name: .PDFViewPageChanged, object: nil)
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handlePageChanged(_:)),
                name: .PDFViewPageChanged,
                object: pdfView
            )
        }

        @objc private func handlePageChanged(_ notification: Notification) {
            guard let pdfView = notification.object as? PDFView,
                  let doc = pdfView.document,
                  let page = pdfView.currentPage else { return }
            let idx = doc.index(for: page)
            if idx != NSNotFound {
                onPageChanged(idx)
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}
