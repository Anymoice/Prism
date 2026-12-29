import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Native Liquid Glass Archive Browser, Selective Extractor & Password-Protected ZIP Compressor.
@MainActor
public final class ArchiveCoordinator {
    public static let shared = ArchiveCoordinator()

    private var openWindows: [NSWindow] = []

    private init() {}

    public func handleOpenArchive(at url: URL) {
        guard PrismSettings.shared.isArchiveEnabled else { return }
        if PrismSettings.shared.archiveDoubleClickAction == .smartExtract && !ArchiveEngine.isArchiveEncrypted(url) {
            Task { @MainActor in
                if let extracted = try? await ArchiveEngine.extractSmartly(archiveURL: url) {
                    NSWorkspace.shared.activateFileViewerSelecting([extracted])
                } else {
                    openBrowserWindow(archiveURL: url)
                }
            }
        } else {
            openBrowserWindow(archiveURL: url)
        }
    }

    public func openBrowserWindow(archiveURL: URL? = nil) {
        let view = ArchiveWorkspaceView(initialArchiveURL: archiveURL)
        let controller = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: controller)
        window.title = archiveURL?.lastPathComponent ?? "Prism 解压缩、空格速览与加密归档"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 900, height: 580))
        window.center()
        openWindows.append(window)
        DockPolicyCoordinator.shared.registerRegularWindow(window)
    }
}

public struct ArchiveWorkspaceView: View {
    @State private var currentArchiveURL: URL?
    @State private var nodes: [ArchiveEntryNode] = []
    @State private var selectedNodeID: ArchiveEntryNode.ID?
    @State private var checkedEntryPaths: Set<String> = []
    @State private var isEncryptedArchive: Bool = false
    @State private var archivePassword: String = ""
    @State private var showPasswordSheet: Bool = false
    @State private var pendingExtractDestinationChoose: Bool = false
    @State private var pendingSelectiveExtract: Bool = false
    @State private var pendingTreeListingUnlock: Bool = false
    @State private var quickLookURL: URL?

    @State private var compressWithPassword: Bool = false
    @State private var compressionPassword: String = ""
    @State private var showEncryptCreateSheet: Bool = false
    @State private var pendingSourcesToCompress: [URL] = []

    @State private var isBusy: Bool = false
    @State private var statusMessage: String?
    @State private var targetFormat: ArchiveEngine.ArchiveFormat = .zip

    private let progress = ArchiveJobProgress.shared

    public init(initialArchiveURL: URL? = nil) {
        _currentArchiveURL = State(initialValue: initialArchiveURL)
    }

    public var body: some View {
        VStack(spacing: 0) {
            if progress.isRunning {
                liveProgressBanner
            }

            if let archiveURL = currentArchiveURL {
                archiveHeaderBar(for: archiveURL)

                List(nodes, children: \.children, selection: $selectedNodeID) { node in
                    HStack(spacing: 10) {
                        Button {
                            toggleCheck(for: node)
                        } label: {
                            Image(systemName: checkedEntryPaths.contains(node.fullPath) ? "checkmark.square.fill" : "square")
                                .foregroundStyle(checkedEntryPaths.contains(node.fullPath) ? Color.accentColor : .secondary)
                        }
                        .buttonStyle(.plain)

                        Image(systemName: node.isDirectory ? "folder.fill" : iconForFile(node.name))
                            .foregroundStyle(node.isDirectory ? .cyan : .secondary)
                        Text(node.name)
                            .font(.subheadline)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: node.sizeBytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        if !node.isDirectory {
                            Button {
                                previewSingleEntry(node, in: archiveURL, useQuickLook: true)
                            } label: {
                                Image(systemName: "eye")
                            }
                            .buttonStyle(.glass)
                            .controlSize(.mini)
                            .help("免全量解压原位 QuickLook 速览 (Space)")

                            Button("打开") {
                                previewSingleEntry(node, in: archiveURL, useQuickLook: false)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.mini)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .onKeyPress(.space) {
                    guard let selID = selectedNodeID,
                          let node = findNode(id: selID, in: nodes),
                          !node.isDirectory else {
                        return .ignored
                    }
                    previewSingleEntry(node, in: archiveURL, useQuickLook: true)
                    return .handled
                }
            } else {
                dropZoneEmptyState
            }
        }
        .quickLookPreview($quickLookURL)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    pickArchiveToBrowse()
                } label: {
                    Label("打开压缩包", systemImage: "doc.zipper")
                }

                Picker("打包格式", selection: $targetFormat) {
                    ForEach(ArchiveEngine.ArchiveFormat.allCases) { fmt in
                        Text(fmt.rawValue).tag(fmt)
                    }
                }
                .frame(width: 205)

                if targetFormat == .zip {
                    Toggle(isOn: $compressWithPassword) {
                        Label("加密打包", systemImage: compressWithPassword ? "lock.fill" : "lock.open")
                    }
                }

                Button {
                    pickFilesToCompress()
                } label: {
                    Label(compressWithPassword && targetFormat == .zip ? "加密打包 ZIP" : "清净打包", systemImage: "shippingbox.and.arrow.backward")
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let first = urls.first else { return false }
            let isSplitPart = !ArchiveEngine.detectNumericSplitVolumes(for: first).isEmpty
            if (FileAssociationManager.classifyFileCategory(for: first) == .archives || isSplitPart) && urls.count == 1 {
                currentArchiveURL = first
                loadArchiveEntries(first)
            } else {
                initiateCompressionFlow(for: urls)
            }
            return true
        }
        .sheet(isPresented: $showPasswordSheet) {
            archivePasswordPromptSheet
        }
        .sheet(isPresented: $showEncryptCreateSheet) {
            encryptCreatePasswordSheet
        }
        .onAppear {
            if let url = currentArchiveURL {
                loadArchiveEntries(url)
            }
        }
    }

    private var liveProgressBanner: some View {
        HStack(spacing: 12) {
            ProgressView(value: progress.fractionCompleted)
                .frame(width: 180)
            Text("\(Int(progress.fractionCompleted * 100))% · \(progress.statusText)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Button("取消任务") {
                progress.cancelCurrentJob()
                isBusy = false
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private func archiveHeaderBar(for url: URL) -> some View {
        let splitCount = ArchiveEngine.detectNumericSplitVolumes(for: url).count

        return HStack(spacing: 12) {
            Image(systemName: isEncryptedArchive ? "lock.doc.fill" : "doc.zipper")
                .font(.title2)
                .foregroundStyle(isEncryptedArchive ? .orange : .cyan)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(url.lastPathComponent)
                        .font(.headline)
                    if isEncryptedArchive {
                        Text("已加密")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.2)))
                            .foregroundStyle(.orange)
                    }
                    if splitCount >= 2 {
                        Text("分卷共 \(splitCount) 包")
                            .font(.caption2.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.cyan.opacity(0.2)))
                            .foregroundStyle(.cyan)
                    }
                }
                Text(statusMessage ?? url.deletingLastPathComponent().path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if !checkedEntryPaths.isEmpty {
                Button("清空勾选") {
                    checkedEntryPaths.removeAll()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if !checkedEntryPaths.isEmpty {
                        Button("仅解压所选 (\(checkedEntryPaths.count) 项)...") {
                            extractSelected(url)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(.cyan)
                    }

                    Button("智能解压到同目录") {
                        extractAll(url, chooseDestination: false)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(progress.isRunning)

                    Button("解压到...") {
                        extractAll(url, chooseDestination: true)
                    }
                    .buttonStyle(.glass)
                    .disabled(progress.isRunning)
                }
            }
        }
        .padding(14)
    }

    private var archivePasswordPromptSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("输入压缩包解压密码", systemImage: "key.fill")
                .font(.headline)
            Text("检测到此压缩包受密码保护，密码仅在本地内存用于当次解锁/解压，不会上传或明文落盘。")
                .font(.caption)
                .foregroundStyle(.secondary)

            SecureField("请输入解压密码...", text: $archivePassword)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("取消") {
                    showPasswordSheet = false
                    pendingTreeListingUnlock = false
                }
                Button(pendingTreeListingUnlock ? "解锁目录结构" : "解锁并解压") {
                    showPasswordSheet = false
                    guard let url = currentArchiveURL else { return }
                    if pendingTreeListingUnlock {
                        pendingTreeListingUnlock = false
                        loadArchiveEntries(url, providedPassword: archivePassword)
                    } else if pendingSelectiveExtract {
                        extractSelected(url, providedPassword: archivePassword)
                    } else {
                        extractAll(url, chooseDestination: pendingExtractDestinationChoose, providedPassword: archivePassword)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(archivePassword.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var encryptCreatePasswordSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("设置加密 ZIP 压缩包密码", systemImage: "lock.shield.fill")
                .font(.headline)
            Text("将创建受密码保护的清净 ZIP 归档（自动剔除 .DS_Store 与 __MACOSX）。")
                .font(.caption)
                .foregroundStyle(.secondary)

            SecureField("请输入打包密码...", text: $compressionPassword)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("取消") {
                    showEncryptCreateSheet = false
                }
                Button("继续选择保存位置") {
                    showEncryptCreateSheet = false
                    compressDroppedFiles(pendingSourcesToCompress, password: compressionPassword)
                }
                .buttonStyle(.borderedProminent)
                .disabled(compressionPassword.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private var dropZoneEmptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "archivebox.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.cyan)

            Text("拖入压缩包/分卷 (.001) 免解压浏览（空格键 QuickLook 速览），或拖入任意文件清净打包")
                .font(.title3.weight(.semibold))

            Text("原生 libarchive C 流式引擎 · 支持 ZIP / 7Z / RAR5 / TAR.XZ / AAR · 自动解码 GB18030 中文 · 防路径穿越与解压炸弹")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            }

            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    Button("选择压缩包浏览") {
                        pickArchiveToBrowse()
                    }
                    .buttonStyle(.glassProminent)

                    Button("选择文件清净压缩") {
                        pickFilesToCompress()
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .padding(36)
        .prismGlassCard(cornerRadius: 24)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func toggleCheck(for node: ArchiveEntryNode) {
        if checkedEntryPaths.contains(node.fullPath) {
            checkedEntryPaths.remove(node.fullPath)
        } else {
            checkedEntryPaths.insert(node.fullPath)
        }
    }

    private func findNode(id: ArchiveEntryNode.ID, in list: [ArchiveEntryNode]) -> ArchiveEntryNode? {
        for item in list {
            if item.id == id { return item }
            if let kids = item.children, let found = findNode(id: id, in: kids) {
                return found
            }
        }
        return nil
    }

    private func loadArchiveEntries(_ url: URL, providedPassword: String? = nil) {
        isBusy = true
        checkedEntryPaths.removeAll()
        if providedPassword == nil {
            archivePassword = ""
        }
        isEncryptedArchive = ArchiveEngine.isArchiveEncrypted(url)
        statusMessage = "正在通过 libarchive C 引擎读取归档目录结构..."
        Task { @MainActor in
            do {
                nodes = try await ArchiveEngine.listEntries(in: url, password: providedPassword)
                let encTip = isEncryptedArchive ? "（加密归档 · 按空格键可单文件速览）" : "（选中文件按空格键可免全量解压 QuickLook 速览）"
                statusMessage = "免解压载入完成，共 \(nodes.count) 个顶层项\(encTip)"
            } catch ArchiveEngine.EngineError.passwordRequired, ArchiveEngine.EngineError.wrongPassword {
                isEncryptedArchive = true
                pendingTreeListingUnlock = true
                statusMessage = "此归档连同文件名目录已加密，请输入密码解锁目录结构"
                showPasswordSheet = true
            } catch {
                statusMessage = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func extractAll(_ url: URL, chooseDestination: Bool, providedPassword: String? = nil) {
        let pwd = providedPassword ?? (archivePassword.isEmpty ? nil : archivePassword)
        if isEncryptedArchive && (pwd == nil || pwd?.isEmpty == true) {
            pendingTreeListingUnlock = false
            pendingSelectiveExtract = false
            pendingExtractDestinationChoose = chooseDestination
            showPasswordSheet = true
            return
        }

        var destParent: URL? = nil
        if chooseDestination {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "解压到此处"
            guard panel.runModal() == .OK, let picked = panel.url else { return }
            destParent = picked
        }

        isBusy = true
        statusMessage = "正在智能防散落解压..."
        Task { @MainActor in
            do {
                let outURL = try await ArchiveEngine.extractSmartly(
                    archiveURL: url,
                    destinationParent: destParent,
                    password: pwd
                )
                statusMessage = "已解压至 \(outURL.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([outURL])
            } catch ArchiveEngine.EngineError.passwordRequired, ArchiveEngine.EngineError.wrongPassword {
                statusMessage = "需要正确密码才能解压"
                pendingTreeListingUnlock = false
                pendingSelectiveExtract = false
                pendingExtractDestinationChoose = chooseDestination
                showPasswordSheet = true
            } catch {
                statusMessage = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func extractSelected(_ url: URL, providedPassword: String? = nil) {
        guard !checkedEntryPaths.isEmpty else { return }
        let pwd = providedPassword ?? (archivePassword.isEmpty ? nil : archivePassword)
        if isEncryptedArchive && (pwd == nil || pwd?.isEmpty == true) {
            pendingTreeListingUnlock = false
            pendingSelectiveExtract = true
            showPasswordSheet = true
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "提取所选 \(checkedEntryPaths.count) 项到此处"
        guard panel.runModal() == .OK, let targetDir = panel.url else { return }

        let targets = Array(checkedEntryPaths)
        isBusy = true
        statusMessage = "正在局部提取 \(targets.count) 项..."
        Task { @MainActor in
            do {
                let out = try await ArchiveEngine.extractSelectedEntries(
                    archiveURL: url,
                    entryPaths: targets,
                    destinationDir: targetDir,
                    password: pwd
                )
                statusMessage = "已局部提取 \(targets.count) 项到 \(out.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([out])
            } catch ArchiveEngine.EngineError.passwordRequired, ArchiveEngine.EngineError.wrongPassword {
                pendingTreeListingUnlock = false
                pendingSelectiveExtract = true
                showPasswordSheet = true
            } catch {
                statusMessage = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func previewSingleEntry(_ node: ArchiveEntryNode, in archiveURL: URL, useQuickLook: Bool) {
        isBusy = true
        Task { @MainActor in
            defer { isBusy = false }
            guard let tempURL = try? await ArchiveEngine.extractSingleEntry(
                archiveURL: archiveURL,
                entryPath: node.fullPath,
                password: archivePassword.isEmpty ? nil : archivePassword
            ) else {
                if isEncryptedArchive && archivePassword.isEmpty {
                    pendingTreeListingUnlock = false
                    pendingSelectiveExtract = false
                    showPasswordSheet = true
                }
                return
            }

            if useQuickLook {
                quickLookURL = tempURL
                return
            }

            switch FileAssociationManager.classifyFileCategory(for: tempURL) {
            case .images:
                ImageViewerCoordinator.shared.openImage(at: tempURL)
            case .pdf:
                PDFToolkitCoordinator.shared.openDocument(at: tempURL)
            default:
                NSWorkspace.shared.open(tempURL)
            }
        }
    }

    private func pickArchiveToBrowse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            currentArchiveURL = url
            loadArchiveEntries(url)
        }
    }

    private func pickFilesToCompress() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "打包所选项目"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            initiateCompressionFlow(for: panel.urls)
        }
    }

    private func initiateCompressionFlow(for urls: [URL]) {
        if targetFormat == .zip && compressWithPassword {
            pendingSourcesToCompress = urls
            compressionPassword = ""
            showEncryptCreateSheet = true
        } else {
            compressDroppedFiles(urls, password: nil)
        }
    }

    private func compressDroppedFiles(_ urls: [URL], password: String?) {
        guard let first = urls.first else { return }
        let savePanel = NSSavePanel()
        let base = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        savePanel.nameFieldStringValue = "\(base).\(targetFormat.fileExtension)"
        guard savePanel.runModal() == .OK, let dest = savePanel.url else { return }

        isBusy = true
        statusMessage = (password?.isEmpty == false)
            ? "正在创建密码保护的清净 ZIP..."
            : "正在清净打包（剔除 .DS_Store / __MACOSX）..."
        Task { @MainActor in
            do {
                try await ArchiveEngine.createCleanArchive(
                    sources: urls,
                    destinationURL: dest,
                    format: targetFormat,
                    stripMacMetadata: PrismSettings.shared.stripMacMetadataOnCompress,
                    password: password
                )
                statusMessage = "已生成压缩包：\(dest.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                statusMessage = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func iconForFile(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "heic", "webp", "gif", "svg"].contains(ext) {
            return "photo"
        }
        if ext == "pdf" { return "doc.richtext" }
        return "doc"
    }
}
