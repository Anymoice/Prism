import AppKit
import SwiftUI

/// Menu Bar 4×2 Bento Control Center (`NSStatusItem` popover panel hosted inside `LiquidGlassPanel`)
/// giving 1-click access to all 8 Prism native modules, live active context strips, Focus Pomodoro,
/// recent clipboard history, and smart multi-file drag-and-drop routing.
public struct MenuBarHubView: View {
    private let settings = PrismSettings.shared
    private let recorder = ScreenRecorderEngine.shared
    private let clipboard = ClipboardService.shared
    private let wellness = WellnessCoordinator.shared
    private let pinned = PinnedImageManager.shared
    private let mouseScroll = MouseScrollEngine.shared
    private let archiveProgress = ArchiveJobProgress.shared

    public var onOpenWorkspace: ((PrismWorkspaceSection) -> Void)?
    public var onDismissHub: (() -> Void)?

    public init(
        onOpenWorkspace: ((PrismWorkspaceSection) -> Void)? = nil,
        onDismissHub: (() -> Void)? = nil
    ) {
        self.onOpenWorkspace = onOpenWorkspace
        self.onDismissHub = onDismissHub
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar

            bento4x2ActionGrid

            activeContextStrips

            if settings.isClipboardEnabled {
                recentClipboardSection
            }

            bottomDualBentoRow

            Divider().opacity(0.35)

            footerActions
        }
        .padding(16)
        .frame(width: 376)
    }

    private var headerBar: some View {
        let updater = GitHubUpdateChecker.shared
        return HStack(spacing: 8) {
            Image(systemName: "prism.fill")
                .foregroundStyle(.primary)
                .font(.title3)
            Text("Prism")
                .font(.headline.bold())
            Text("v\(updater.currentVersion)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            switch updater.state {
            case .downloading(let progress, let rel):
                Text("下载 \(rel.tagName) \(Int(progress * 100))%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.cyan)
            case .verifying(let rel), .installing(let rel):
                Text("正在覆盖安装 \(rel.tagName)...")
                    .font(.caption2)
                    .foregroundStyle(.cyan)
            case .updateAvailable(let release):
                Button("升级 \(release.tagName)") {
                    Task { await updater.installUpdateAndRelaunch(for: release) }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.mini)
                .help("一键后台下载、SHA-256 校验、覆盖安装并自动重启")
            case .downloaded(let localDMG, let release):
                Button("重启更新 \(release.tagName)") {
                    Task { await updater.installUpdateAndRelaunch(localDMG: localDMG, for: release) }
                }
                .buttonStyle(.glassProminent)
                .controlSize(.mini)
            default:
                EmptyView()
            }
            Button {
                onDismissHub?()
                CommandPaletteCoordinator.shared.toggle()
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .help("打开全局命令面板 (⌘⇧P)")

            Button {
                onDismissHub?()
                onOpenWorkspace?(.settings)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .help("模块开关、快捷键录制与检查更新")
        }
    }

    // MARK: - 4×2 Bento Grid Covering All 8 Modules

    private var bento4x2ActionGrid: some View {
        let scrollActive = settings.isMouseScrollEnabled && !mouseScroll.isTemporarilyPaused
        let scrollSubtitle: String = {
            if !settings.isMouseScrollEnabled { return "已关闭" }
            return mouseScroll.isTemporarilyPaused ? "已暂停" : "运行中"
        }()
        let scrollTint: Color? = {
            if !settings.isMouseScrollEnabled { return nil }
            return mouseScroll.isTemporarilyPaused ? .orange : .green
        }()

        return GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    hubTile(title: "区域截图", subtitle: "⌥A", icon: "crop", enabled: settings.isCaptureEnabled) {
                        onDismissHub?()
                        ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
                    }
                    hubTile(title: "截图翻译", subtitle: "离线神经", icon: "character.bubble", enabled: settings.isCaptureEnabled) {
                        onDismissHub?()
                        ScreenshotCoordinator.shared.startCapture(mode: .interactiveTranslate)
                    }
                    hubTile(
                        title: recorder.isRecording ? "停止录屏" : "高清录屏",
                        subtitle: recorder.isRecording ? "\(recorder.elapsedSeconds)s" : "⌥R",
                        icon: recorder.isRecording ? "stop.circle.fill" : "record.circle",
                        tint: recorder.isRecording ? .red : nil,
                        enabled: settings.isRecorderEnabled
                    ) {
                        onDismissHub?()
                        recorder.toggleRecording()
                    }
                    hubTile(title: "剪贴板库", subtitle: "⌥V", icon: "doc.on.clipboard", enabled: settings.isClipboardEnabled) {
                        onDismissHub?()
                        clipboard.toggleQuickPanel()
                    }
                }

                HStack(spacing: 8) {
                    hubTile(
                        title: "鼠标滚轮",
                        subtitle: scrollSubtitle,
                        icon: scrollActive ? "computermouse.fill" : "computermouse",
                        tint: scrollTint,
                        enabled: true
                    ) {
                        if !settings.isMouseScrollEnabled {
                            settings.isMouseScrollEnabled = true
                            mouseScroll.isTemporarilyPaused = false
                        } else {
                            mouseScroll.isTemporarilyPaused.toggle()
                        }
                    }
                    hubTile(title: "解压缩", subtitle: "加密/预览", icon: "doc.zipper", enabled: settings.isArchiveEnabled) {
                        onDismissHub?()
                        ArchiveCoordinator.shared.openBrowserWindow()
                    }
                    hubTile(title: "HDR 看图", subtitle: "对比/转换", icon: "photo.on.rectangle", enabled: settings.isImageViewerEnabled) {
                        onDismissHub?()
                        ImageViewerCoordinator.shared.openImage()
                    }
                    hubTile(title: "PDF 工具", subtitle: "解密/OCR", icon: "doc.richtext", enabled: settings.isPDFToolkitEnabled) {
                        onDismissHub?()
                        PDFToolkitCoordinator.shared.openDocument()
                    }
                }
            }
        }
    }

    private func hubTile(
        title: String,
        subtitle: String,
        icon: String,
        tint: Color? = nil,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint ?? .primary)
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .buttonStyle(.glass)
        .tint(tint)
        .disabled(!enabled)
    }

    // MARK: - Dynamic Active Context Strips

    @ViewBuilder
    private var activeContextStrips: some View {
        if !pinned.activePanels.isEmpty {
            HStack(spacing: 6) {
                Label("\(pinned.activePanels.count) 张置顶贴图", systemImage: "pin.fill")
                    .font(.caption.weight(.medium))
                Spacer()
                Button(pinned.allHidden ? "全显" : "全隐") {
                    pinned.toggleHideShowAll()
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
                Button("解穿透") {
                    pinned.unlockAllClickThroughPanels()
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
                Button("全关") {
                    pinned.closeAll()
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.06)))
        }

        if !clipboard.pasteStack.isEmpty {
            HStack(spacing: 6) {
                Label("粘贴队列剩余 \(clipboard.pasteStack.count) 条", systemImage: "text.line.first.and.arrowtriangle.forward")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.cyan)
                Spacer()
                Button("粘贴下一条") {
                    onDismissHub?()
                    clipboard.pasteNextFromStack()
                }
                .buttonStyle(.glassProminent)
                .controlSize(.mini)
                Button("清空") {
                    clipboard.clearPasteStack()
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.06)))
        }

        if archiveProgress.isRunning {
            HStack(spacing: 8) {
                ProgressView(value: archiveProgress.fractionCompleted)
                    .frame(width: 70)
                Text(archiveProgress.statusText)
                    .font(.caption2)
                    .lineLimit(1)
                Spacer()
                Button("取消") {
                    archiveProgress.cancelCurrentJob()
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.06)))
        }
    }

    private var recentClipboardSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("最近剪贴板")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("全部 / 短语库 (\(clipboard.items.count))") {
                    onDismissHub?()
                    clipboard.toggleQuickPanel()
                }
                .buttonStyle(.plain)
                .font(.caption2)
                .foregroundStyle(.tint)
            }

            if clipboard.items.isEmpty {
                Text("暂无剪贴板记录")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                ForEach(clipboard.items.prefix(3)) { item in
                    Button {
                        onDismissHub?()
                        clipboard.pasteToActiveApp(entry: item, plainTextOnly: false)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.kind.icon)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(item.previewTitle)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4.5)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.04)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Dual Bottom Bento Cards (Wellness + Smart Multi-File Drop Zone)

    private var bottomDualBentoRow: some View {
        HStack(spacing: 8) {
            // Left Bento: Screen Time, Next Break / Pomodoro, +5m & Break Now
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: wellness.isPomodoroActive ? "flame.fill" : "hourglass")
                        .foregroundStyle(wellness.isPomodoroActive ? .orange : .cyan)
                        .font(.caption)
                    Text(
                        wellness.isPomodoroActive
                            ? "番茄钟 \(wellness.pomodoroRemainingSeconds / 60):\(String(format: "%02d", wellness.pomodoroRemainingSeconds % 60))"
                            : "用屏 \(WellnessCoordinator.formatDuration(wellness.todayTotalSeconds))"
                    )
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                }

                Text("距护眼 \(wellness.secondsUntilNextMicroBreak / 60)m\(wellness.secondsUntilNextMicroBreak % 60)s")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                HStack(spacing: 5) {
                    Button("+5m") {
                        wellness.snoozeBreak(minutes: 5)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)

                    Button(wellness.isPomodoroActive ? "停番茄" : "番茄钟") {
                        wellness.toggleFocusPomodoro()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)

                    Button("护眼") {
                        onDismissHub?()
                        wellness.triggerBreakNow(kind: .micro)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.05)))

            // Right Bento: Smart Multi-File Drop Zone
            VStack(spacing: 5) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.title3)
                    .foregroundStyle(.cyan)
                Text("智能拖拽工作槽")
                    .font(.caption.weight(.semibold))
                Text("单文件打开 · 多图合PDF · 多文件打包ZIP")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(.cyan.opacity(0.5))
            )
            .dropDestination(for: URL.self) { urls, _ in
                guard !urls.isEmpty else { return false }
                onDismissHub?()
                handleSmartDrop(urls: urls)
                return true
            }
        }
    }

    private func handleSmartDrop(urls: [URL]) {
        if urls.count == 1, let single = urls.first {
            AppFileRouter.routeOpen(urls: [single])
            return
        }

        let allImages = urls.allSatisfy { FileAssociationManager.classifyFileCategory(for: $0) == .images }
        if allImages {
            let parent = urls[0].deletingLastPathComponent()
            let outPDF = parent.appendingPathComponent("Prism-Merged-\(Int(Date().timeIntervalSince1970)).pdf")
            PDFOperationsService.imagesToPDF(imageURLs: urls, outputURL: outPDF)
            PDFToolkitCoordinator.shared.openDocument(at: outPDF)
            return
        }

        let parent = urls[0].deletingLastPathComponent()
        let outZIP = parent.appendingPathComponent("Prism-Packed-\(Int(Date().timeIntervalSince1970)).zip")
        let strip = settings.stripMacMetadataOnCompress
        Task { @MainActor in
            if (try? await ArchiveEngine.createCleanArchive(
                sources: urls,
                destinationURL: outZIP,
                format: .zip,
                stripMacMetadata: strip
            )) != nil {
                NSWorkspace.shared.activateFileViewerSelecting([outZIP])
            }
        }
    }

    private var footerActions: some View {
        HStack(spacing: 6) {
            Button("主工作台") {
                onDismissHub?()
                onOpenWorkspace?(.wellness)
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            Button("截图画廊") {
                onDismissHub?()
                CaptureHistoryManager.shared.openGalleryWindow()
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            Button("窗口截图") {
                onDismissHub?()
                ScreenshotCoordinator.shared.startCapture(mode: .interactiveWindow)
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            Spacer()

            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
