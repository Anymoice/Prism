import AppKit
import CoreImage
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// 100% Native `PDFKit` Reader & Essential PDF Toolkit Window featuring:
/// - Liquid Glass `NavigationSplitView` sidebar & top chrome, Zero-Bleed clean PDF page canvas
/// - Encrypted PDF top unlock banner + 1-click **Remove Known Password Export (`writeDecrypted`)**
/// - Drag-and-drop thumbnail page reordering & external Image / PDF insertion
/// - Auto-Crop White Margins (`autoCropMargins`) & Tamper-Proof Annotation/Signature Flattening (`flattenDocument`)
/// - Smart Dark Mode, Vector Ink Signature Pad, Offline Compression, and Searchable Dual-Layer Vision OCR PDF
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
        window.setContentSize(NSSize(width: 1100, height: 750))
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
    @State private var isDocumentLocked: Bool = false
    @State private var unlockPasswordInput: String = ""
    @State private var bridge = PDFViewBridgeHolder()
    @State private var sidebarTab: SidebarMode = .thumbnails
    @State private var displayMode: PDFDisplayMode = .singlePageContinuous
    @State private var smartDarkMode: Bool = PrismSettings.shared.pdfSmartDarkMode
    @State private var searchQuery: String = ""
    @State private var searchMatches: [PDFSelection] = []
    @State private var currentPageIndex: Int = 0
    @State private var pageCount: Int = 0
    @State private var thumbnailRevision: Int = 0

    @State private var showEncryptSheet: Bool = false
    @State private var showDecryptExportSheet: Bool = false
    @State private var passwordInput: String = ""
    @State private var decryptKnownPassword: String = ""
    @State private var showSplitSheet: Bool = false
    @State private var showSignatureSheet: Bool = false
    @State private var showAISummarySheet: Bool = false
    @State private var aiSummaryText: String = ""
    @State private var isGeneratingAISummary: Bool = false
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
                .navigationSplitViewColumnWidth(min: 215, ideal: 245, max: 320)
        } detail: {
            VStack(spacing: 0) {
                if isDocumentLocked {
                    lockedPDFUnlockBanner
                }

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

                        if !isDocumentLocked {
                            floatingAnnotationAndPageBar
                                .padding(.bottom, 14)
                        }
                    } else {
                        emptyPDFDropZone
                    }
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
                .disabled(pdfDocument == nil || isDocumentLocked)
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
                    .disabled(pdfDocument == nil || isDocumentLocked)

                    Button("一键智能裁切全书页面白边") {
                        runAutoCropMargins()
                    }
                    .disabled(pdfDocument == nil || isDocumentLocked)

                    Button("复位页面白边裁切") {
                        resetCropMargins()
                    }
                    .disabled(pdfDocument == nil || isDocumentLocked)

                    Button("批量加盖页脚页码 (第 X / N 页)") {
                        runStampPageNumbers()
                    }
                    .disabled(pdfDocument == nil || isDocumentLocked)

                    Divider()

                    Button("标记所选敏感文字为涂黑脱敏") {
                        markSelectedTextRedaction()
                    }
                    .disabled(pdfDocument == nil || isDocumentLocked)

                    Button("导出彻底物理脱敏 PDF (销毁底层文字流)...") {
                        runPhysicalRedactionExport()
                    }
                    .disabled(pdfDocument == nil || isDocumentLocked)

                    Divider()

                    Menu("离线压缩瘦身导出") {
                        ForEach(PDFOperationsService.CompressionQuality.allCases) { q in
                            Button(q.rawValue) { runCompressFlow(quality: q) }
                        }
                    }
                    .disabled(pdfDocument == nil || isDocumentLocked)

                    Button("加密并设置打开密码...") {
                        passwordInput = ""
                        showEncryptSheet = true
                    }
                    .disabled(pdfDocument == nil || isDocumentLocked)

                    Button("移除已知密码导出无锁副本...") {
                        decryptKnownPassword = unlockPasswordInput
                        showDecryptExportSheet = true
                    }
                    .disabled(documentURL == nil && pdfDocument == nil)

                    Button("固化全部批注与签名防篡改导出...") {
                        runFlattenExport()
                    }
                    .disabled(pdfDocument == nil || isDocumentLocked)

                    Button("导出所有页为 PNG 图片...") { runExportImagesFlow() }
                        .disabled(pdfDocument == nil || isDocumentLocked)

                    Divider()

                    Button("端侧离线 AI 提炼文档核心要点...") { runOfflineAISummary() }
                        .disabled(pdfDocument == nil || isDocumentLocked)

                    Button("扫描件离线 OCR 提取全文...") { runFullDocumentOCR() }
                        .disabled(pdfDocument == nil || isDocumentLocked)

                    Button("导出双层可搜索 OCR PDF...") { runExportSearchableOCRPDF() }
                        .disabled(pdfDocument == nil || isDocumentLocked)
                }

                if pdfDocument != nil && !isDocumentLocked {
                    Button("保存修改") {
                        saveCurrentDocument()
                    }
                }
            }
        }
        .sheet(isPresented: $showEncryptSheet) {
            encryptSheetView
        }
        .sheet(isPresented: $showDecryptExportSheet) {
            decryptExportSheetView
        }
        .sheet(isPresented: $showSplitSheet) {
            splitSheetView
        }
        .sheet(isPresented: $showAISummarySheet) {
            aiSummarySheetView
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
                        thumbnailRevision += 1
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

    // MARK: - Encrypted PDF Top Unlock Banner

    private var lockedPDFUnlockBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.doc.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            Text("当前 PDF 受密码保护：")
                .font(.subheadline.weight(.semibold))

            SecureField("输入已知密码解锁阅读或导出无锁版...", text: $unlockPasswordInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
                .onSubmit {
                    attemptInPlaceUnlock()
                }

            Button("解锁阅读") {
                attemptInPlaceUnlock()
            }
            .buttonStyle(.glassProminent)
            .controlSize(.small)
            .disabled(unlockPasswordInput.isEmpty)

            Button("解锁并另存无密码 PDF...") {
                decryptKnownPassword = unlockPasswordInput
                exportDecryptedPDF()
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .disabled(unlockPasswordInput.isEmpty || documentURL == nil)

            Spacer()

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private func attemptInPlaceUnlock() {
        guard let doc = pdfDocument else { return }
        if doc.unlock(withPassword: unlockPasswordInput) {
            isDocumentLocked = doc.isLocked
            pageCount = doc.pageCount
            bridge.pdfView?.document = doc
            bridge.pdfView?.layoutDocumentView()
            thumbnailRevision += 1
            statusBanner = "密码验证通过，已解锁共 \(doc.pageCount) 页"
        } else {
            statusBanner = "密码错误，请重试"
        }
    }

    // MARK: - Sidebar (With Drag-Reorder & External Image/PDF Drop Insertion)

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
        let _ = thumbnailRevision
        return VStack(spacing: 4) {
            if pdfDocument != nil && !isDocumentLocked {
                Text("拖拽缩略图可重排 · 拖入图片/PDF 可插页")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(spacing: 10) {
                    if let doc = pdfDocument, !isDocumentLocked {
                        ForEach(0..<pageCount, id: \.self) { idx in
                            if let page = doc.page(at: idx) {
                                pageThumbnailCard(doc: doc, page: page, index: idx)
                            }
                        }
                    }
                }
                .padding(10)
            }
            .dropDestination(for: URL.self) { urls, _ in
                return insertDroppedPages(urls: urls, at: min(currentPageIndex + 1, max(pageCount, 0)))
            }
        }
    }

    private func pageThumbnailCard(doc: PDFDocument, page: PDFPage, index: Int) -> some View {
        let thumb = page.thumbnail(of: NSSize(width: 140, height: 190), for: .cropBox)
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
                    thumbnailRevision += 1
                } label: {
                    Image(systemName: "rotate.right")
                }
                .buttonStyle(.plain)
                .help("旋转此页")

                if index > 0 {
                    Button {
                        movePage(in: doc, from: index, to: index - 1)
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .buttonStyle(.plain)
                    .help("上移一页")
                }

                if index < pageCount - 1 {
                    Button {
                        movePage(in: doc, from: index, to: index + 1)
                    } label: {
                        Image(systemName: "arrow.down")
                    }
                    .buttonStyle(.plain)
                    .help("下移一页")
                }

                if pageCount > 1 {
                    Button {
                        doc.removePage(at: index)
                        pageCount = doc.pageCount
                        currentPageIndex = min(currentPageIndex, max(pageCount - 1, 0))
                        thumbnailRevision += 1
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
        .draggable("\(index)")
        .dropDestination(for: String.self) { items, _ in
            guard let first = items.first, let fromIdx = Int(first), fromIdx != index else {
                return false
            }
            movePage(in: doc, from: fromIdx, to: index)
            return true
        }
    }

    private func movePage(in doc: PDFDocument, from sourceIndex: Int, to targetIndex: Int) {
        guard sourceIndex >= 0, sourceIndex < doc.pageCount,
              targetIndex >= 0, targetIndex < doc.pageCount,
              sourceIndex != targetIndex,
              let movingPage = doc.page(at: sourceIndex) else { return }
        doc.removePage(at: sourceIndex)
        doc.insert(movingPage, at: targetIndex)
        pageCount = doc.pageCount
        currentPageIndex = targetIndex
        bridge.pdfView?.go(to: movingPage)
        bridge.pdfView?.layoutDocumentView()
        thumbnailRevision += 1
        statusBanner = "已将第 \(sourceIndex + 1) 页移至第 \(targetIndex + 1) 页"
    }

    private func insertDroppedPages(urls: [URL], at insertAt: Int) -> Bool {
        guard let doc = pdfDocument, !isDocumentLocked else { return false }
        var cursor = min(max(insertAt, 0), doc.pageCount)
        var added = 0
        for url in urls {
            if url.pathExtension.lowercased() == "pdf", let srcDoc = PDFDocument(url: url), !srcDoc.isLocked {
                for i in 0..<srcDoc.pageCount {
                    if let pageCopy = srcDoc.page(at: i)?.copy() as? PDFPage {
                        doc.insert(pageCopy, at: cursor)
                        cursor += 1
                        added += 1
                    }
                }
            } else if let img = NSImage(contentsOf: url), let page = PDFPage(image: img) {
                doc.insert(page, at: cursor)
                cursor += 1
                added += 1
            }
        }
        if added > 0 {
            pageCount = doc.pageCount
            bridge.pdfView?.layoutDocumentView()
            thumbnailRevision += 1
            statusBanner = "已插入 \(added) 页到文档"
            return true
        }
        return false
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

                Button {
                    markSelectedTextRedaction()
                } label: {
                    Label("涂黑脱敏", systemImage: "eye.slash.fill")
                }
                .help("涂黑所选文字，配合「导出彻底物理脱敏 PDF」永久抹除底层文字流")

                Button {
                    runAutoCropMargins()
                } label: {
                    Label("裁白边", systemImage: "crop")
                }

                Button {
                    runOfflineAISummary()
                } label: {
                    Label("AI 摘要", systemImage: "sparkles")
                }
                .help("100% 端侧离线提炼 PDF 核心要点")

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
                        .lineLimit(1)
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
            Text("拖入 PDF 文档阅读批注/密码解锁，或使用上方工具箱合并/图片转 PDF")
                .font(.title3.weight(.semibold))
            Text("100% 原生 PDFKit · 物理涂黑脱敏 · 密码解锁与移除 · 缩略图拖拽重排 · 端侧离线 AI 要点提炼 · 双层可搜索 OCR")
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

    private var aiSummarySheetView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(
                    PrismOnDeviceAIService.isAppleIntelligenceAvailable
                        ? "Apple Intelligence 端侧离线 PDF 要点提炼"
                        : "端侧离线 NaturalLanguage 文档核心摘要",
                    systemImage: "sparkles"
                )
                .font(.headline)
                Spacer()
                if isGeneratingAISummary {
                    ProgressView().controlSize(.small)
                }
            }

            ScrollView {
                Text(aiSummaryText.isEmpty ? "正在本机离线分析全书页面与关键句..." : aiSummaryText)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(minHeight: 220)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))

            HStack {
                Text("全程 100% 离线本机运算，文档内容绝不上传云端")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("复制摘要") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(aiSummaryText, forType: .string)
                    statusBanner = "已复制 PDF 离线摘要"
                }
                .disabled(aiSummaryText.isEmpty)

                Button("关闭") {
                    showAISummarySheet = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 500, height: 360)
    }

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
                .buttonStyle(.borderedProminent)
                .disabled(passwordInput.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private var decryptExportSheetView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("移除已知密码导出无锁 PDF", systemImage: "lock.open.fill")
                .font(.headline)
            Text("如果原文档受密码保护，请输入其已知打开密码以导出永久移除密码的副本。")
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField("输入原 PDF 打开密码（若已解锁可留空）", text: $decryptKnownPassword)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { showDecryptExportSheet = false }
                Button("导出无密码 PDF") {
                    showDecryptExportSheet = false
                    exportDecryptedPDF()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 390)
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
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func markSelectedTextRedaction() {
        guard let pdfView = bridge.pdfView,
              let selection = pdfView.currentSelection else {
            statusBanner = "请先在正文中划选敏感文字，再点击「涂黑脱敏」"
            return
        }
        let marked = PDFOperationsService.markSelectionForRedaction(selection)
        pdfView.clearSelection()
        thumbnailRevision += 1
        statusBanner = "已涂黑标记 \(marked) 处敏感文本（使用工具箱「导出彻底物理脱敏 PDF」可销毁底层文字）"
    }

    private func runPhysicalRedactionExport() {
        guard let doc = pdfDocument, !isDocumentLocked else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        let base = documentURL?.deletingPathExtension().lastPathComponent ?? "Document"
        save.nameFieldStringValue = "\(base)-Redacted.pdf"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        let result = PDFOperationsService.exportPhysicallyRedactedPDF(document: doc, outputURL: outURL)
        if result.success {
            statusBanner = "已物理销毁 \(result.redactedPages) 页底层脱敏文字并导出 \(outURL.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([outURL])
        } else {
            statusBanner = "物理脱敏导出失败"
        }
    }

    private func runStampPageNumbers() {
        guard let doc = pdfDocument, !isDocumentLocked else { return }
        let count = PDFOperationsService.stampPageNumbers(document: doc)
        bridge.pdfView?.layoutDocumentView()
        thumbnailRevision += 1
        statusBanner = "已为全部 \(count) 页批量加盖页脚页码"
    }

    private func runOfflineAISummary() {
        guard let doc = pdfDocument, !isDocumentLocked else { return }
        aiSummaryText = ""
        isGeneratingAISummary = true
        showAISummarySheet = true
        Task { @MainActor in
            let fullText = await PDFOperationsService.recognizeAllPagesText(document: doc)
            let summary = await PrismOnDeviceAIService.summarizeOffline(fullText, maxSentences: 6)
            self.aiSummaryText = summary
            self.isGeneratingAISummary = false
        }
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
        isDocumentLocked = doc.isLocked
        unlockPasswordInput = ""
        pageCount = doc.pageCount
        currentPageIndex = 0
        searchMatches = []
        thumbnailRevision += 1
        statusBanner = doc.isLocked ? "文档已加密，请在顶部输入密码解锁" : "已载入 \(doc.pageCount) 页"
    }

    private func runAutoCropMargins() {
        guard let doc = pdfDocument, !isDocumentLocked else { return }
        let cropped = PDFOperationsService.autoCropMargins(document: doc)
        bridge.pdfView?.displayBox = .cropBox
        bridge.pdfView?.layoutDocumentView()
        thumbnailRevision += 1
        statusBanner = "已智能裁切 \(cropped) 页四周白边"
    }

    private func resetCropMargins() {
        guard let doc = pdfDocument else { return }
        for i in 0..<doc.pageCount {
            if let page = doc.page(at: i) {
                page.setBounds(page.bounds(for: .mediaBox), for: .cropBox)
            }
        }
        bridge.pdfView?.layoutDocumentView()
        thumbnailRevision += 1
        statusBanner = "已恢复原始页面边距"
    }

    private func runFlattenExport() {
        guard let doc = pdfDocument, !isDocumentLocked else { return }
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        let base = documentURL?.deletingPathExtension().lastPathComponent ?? "Document"
        save.nameFieldStringValue = "\(base)-Flattened.pdf"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        if PDFOperationsService.flattenDocument(document: doc, outputURL: outURL) {
            statusBanner = "已固化批注与签名导出 \(outURL.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([outURL])
        }
    }

    private func exportDecryptedPDF() {
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        let base = documentURL?.deletingPathExtension().lastPathComponent ?? "Document"
        save.nameFieldStringValue = "\(base)-Unlocked.pdf"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        if let inputURL = documentURL {
            if PDFOperationsService.writeDecrypted(
                inputURL: inputURL,
                password: decryptKnownPassword,
                outputURL: outURL
            ) {
                loadPDF(from: outURL)
                statusBanner = "已永久移除密码并载入 \(outURL.lastPathComponent)"
                return
            }
        } else if let doc = pdfDocument, !doc.isLocked, doc.write(to: outURL) {
            statusBanner = "已导出无密码副本 \(outURL.lastPathComponent)"
            return
        }
        statusBanner = "移除密码失败：请确认输入的原密码正确"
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
        let box = page.bounds(for: .cropBox)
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
        pdfView.displayBox = .cropBox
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
