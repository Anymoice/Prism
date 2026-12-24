import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Native Liquid Glass Archive Browser & Clean Compressor Window.
@MainActor
public final class ArchiveCoordinator {
    public static let shared = ArchiveCoordinator()

    private var openWindows: [NSWindow] = []

    private init() {}

    public func handleOpenArchive(at url: URL) {
        guard PrismSettings.shared.isArchiveEnabled else { return }
        if PrismSettings.shared.archiveDoubleClickAction == .smartExtract {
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
        window.title = archiveURL?.lastPathComponent ?? "Prism 解压缩与清净归档"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 820, height: 540))
        window.center()
        openWindows.append(window)
        DockPolicyCoordinator.shared.registerRegularWindow(window)
    }
}

public struct ArchiveWorkspaceView: View {
    @State private var currentArchiveURL: URL?
    @State private var nodes: [ArchiveEntryNode] = []
    @State private var selectedNodeID: ArchiveEntryNode.ID?
    @State private var isBusy: Bool = false
    @State private var statusMessage: String?
    @State private var targetFormat: ArchiveEngine.ArchiveFormat = .zip

    public init(initialArchiveURL: URL? = nil) {
        _currentArchiveURL = State(initialValue: initialArchiveURL)
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let archiveURL = currentArchiveURL {
                archiveHeaderBar(for: archiveURL)

                List(nodes, children: \.children, selection: $selectedNodeID) { node in
                    HStack(spacing: 10) {
                        Image(systemName: node.isDirectory ? "folder.fill" : iconForFile(node.name))
                            .foregroundStyle(node.isDirectory ? .cyan : .secondary)
                        Text(node.name)
                            .font(.subheadline)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: node.sizeBytes, countStyle: .file))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        if !node.isDirectory {
                            Button("预览") {
                                previewSingleEntry(node, in: archiveURL)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.mini)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else {
                dropZoneEmptyState
            }
        }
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
                .frame(width: 170)

                Button {
                    pickFilesToCompress()
                } label: {
                    Label("清净打包", systemImage: "shippingbox.and.arrow.backward")
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let first = urls.first else { return false }
            if FileAssociationManager.classifyFileCategory(for: first) == .archives && urls.count == 1 {
                currentArchiveURL = first
                loadArchiveEntries(first)
            } else {
                compressDroppedFiles(urls)
            }
            return true
        }
        .onAppear {
            if let url = currentArchiveURL {
                loadArchiveEntries(url)
            }
        }
    }

    private func archiveHeaderBar(for url: URL) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.zipper")
                .font(.title2)
                .foregroundStyle(.cyan)

            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent)
                    .font(.headline)
                Text(statusMessage ?? url.deletingLastPathComponent().path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if isBusy {
                ProgressView()
                    .controlSize(.small)
            }

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button("智能解压到同目录") {
                        extractAll(url, chooseDestination: false)
                    }
                    .buttonStyle(.glassProminent)

                    Button("解压到...") {
                        extractAll(url, chooseDestination: true)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .padding(14)
    }

    private var dropZoneEmptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "archivebox.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.cyan)

            Text("拖入压缩包免解压浏览，或拖入任意文件/文件夹清净打包")
                .font(.title3.weight(.semibold))

            Text("自动防散落创建目录 · 自动修复 Windows GBK 中文文件名乱码 · 压缩默认剔除 .DS_Store 与 __MACOSX")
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

    private func loadArchiveEntries(_ url: URL) {
        isBusy = true
        statusMessage = "正在读取归档目录结构..."
        Task { @MainActor in
            do {
                nodes = try await ArchiveEngine.listEntries(in: url)
                statusMessage = "免解压载入完成，共 \(nodes.count) 个顶层项"
            } catch {
                statusMessage = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func extractAll(_ url: URL, chooseDestination: Bool) {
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
                let outURL = try await ArchiveEngine.extractSmartly(archiveURL: url, destinationParent: destParent)
                statusMessage = "已解压至 \(outURL.lastPathComponent)"
                NSWorkspace.shared.activateFileViewerSelecting([outURL])
            } catch {
                statusMessage = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func previewSingleEntry(_ node: ArchiveEntryNode, in archiveURL: URL) {
        isBusy = true
        Task { @MainActor in
            defer { isBusy = false }
            guard let tempURL = try? await ArchiveEngine.extractSingleEntry(
                archiveURL: archiveURL,
                entryPath: node.fullPath
            ) else { return }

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
            compressDroppedFiles(panel.urls)
        }
    }

    private func compressDroppedFiles(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let savePanel = NSSavePanel()
        let base = urls.count == 1 ? first.deletingPathExtension().lastPathComponent : "Archive"
        savePanel.nameFieldStringValue = "\(base).\(targetFormat.fileExtension)"
        guard savePanel.runModal() == .OK, let dest = savePanel.url else { return }

        isBusy = true
        statusMessage = "正在清净打包（剔除 .DS_Store / __MACOSX）..."
        Task { @MainActor in
            do {
                try await ArchiveEngine.createCleanArchive(
                    sources: urls,
                    destinationURL: dest,
                    format: targetFormat,
                    stripMacMetadata: PrismSettings.shared.stripMacMetadataOnCompress
                )
                statusMessage = "已生成清净压缩包：\(dest.lastPathComponent)"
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
