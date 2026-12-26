import AppKit
import SwiftUI

/// Menu Bar Control Center (`NSStatusItem` popover panel hosted inside `LiquidGlassPanel`)
/// giving 1-click access to all 7 Prism native modules, live screen time, recent clipboard, and drag-and-drop file routing.
public struct MenuBarHubView: View {
    private let settings = PrismSettings.shared
    private let recorder = ScreenRecorderEngine.shared
    private let clipboard = ClipboardService.shared
    private let wellness = WellnessCoordinator.shared
    private let pinned = PinnedImageManager.shared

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
        VStack(alignment: .leading, spacing: 14) {
            headerBar

            quickActionGrid

            if !pinned.activePanels.isEmpty {
                HStack {
                    Label("桌面有 \(pinned.activePanels.count) 张置顶贴图", systemImage: "pin.fill")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button(pinned.allHidden ? "全部显示" : "全部隐藏") {
                        pinned.toggleHideShowAll()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
                    Button("解锁穿透") {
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

            if settings.isWellnessEnabled {
                wellnessStatusStrip
            }

            if settings.isClipboardEnabled {
                recentClipboardSection
            }

            universalFileDropStrip

            Divider()

            footerActions
        }
        .padding(16)
        .frame(width: 356)
    }

    private var headerBar: some View {
        let updater = GitHubUpdateChecker.shared
        return HStack {
            Image(systemName: "prism.fill")
                .foregroundStyle(.primary)
                .font(.title3)
            Text("Prism")
                .font(.headline.bold())
            Text("v\(updater.currentVersion)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
            if updater.hasAvailableUpdate {
                Button("有新版本") {
                    onDismissHub?()
                    onOpenWorkspace?(.settings)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.mini)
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

    private var quickActionGrid: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    hubTile(title: "区域截图", subtitle: "⌥A", icon: "crop", enabled: settings.isCaptureEnabled) {
                        onDismissHub?()
                        ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
                    }
                    hubTile(title: "窗口截图", subtitle: "⌥W", icon: "macwindow", enabled: settings.isCaptureEnabled) {
                        onDismissHub?()
                        ScreenshotCoordinator.shared.startCapture(mode: .interactiveWindow)
                    }
                    hubTile(title: "截图 OCR", subtitle: "⌥O", icon: "text.viewfinder", enabled: settings.isCaptureEnabled) {
                        onDismissHub?()
                        ScreenshotCoordinator.shared.startCapture(mode: .interactiveOCR)
                    }
                }

                HStack(spacing: 8) {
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
                    hubTile(title: "解压缩", subtitle: "浏览/打包", icon: "doc.zipper", enabled: settings.isArchiveEnabled) {
                        onDismissHub?()
                        ArchiveCoordinator.shared.openBrowserWindow()
                    }
                }

                HStack(spacing: 8) {
                    hubTile(title: "HDR 看图", subtitle: "实况文本", icon: "photo.on.rectangle", enabled: settings.isImageViewerEnabled) {
                        onDismissHub?()
                        ImageViewerCoordinator.shared.openImage()
                    }
                    hubTile(title: "PDF 工具箱", subtitle: "阅读/瘦身", icon: "doc.richtext", enabled: settings.isPDFToolkitEnabled) {
                        onDismissHub?()
                        PDFToolkitCoordinator.shared.openDocument()
                    }
                    hubTile(title: "立即护眼", subtitle: "⌥B", icon: "eye", enabled: settings.isWellnessEnabled) {
                        onDismissHub?()
                        wellness.triggerBreakNow(kind: .micro)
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
                    .font(.title3)
                    .foregroundStyle(tint ?? .primary)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .buttonStyle(.glass)
        .tint(tint)
        .disabled(!enabled)
    }

    private var wellnessStatusStrip: some View {
        HStack(spacing: 10) {
            Image(systemName: "hourglass")
                .foregroundStyle(.cyan)
            VStack(alignment: .leading, spacing: 2) {
                Text("今日用屏 \(WellnessCoordinator.formatDuration(wellness.todayTotalSeconds))")
                    .font(.caption.weight(.semibold))
                Text("距下次护眼 \(wellness.secondsUntilNextMicroBreak / 60)分\(wellness.secondsUntilNextMicroBreak % 60)秒")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("统计看板") {
                onDismissHub?()
                onOpenWorkspace?(.wellness)
            }
            .buttonStyle(.glass)
            .controlSize(.mini)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.05)))
    }

    private var recentClipboardSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("最近剪贴板")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("全部 (\(clipboard.items.count))") {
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
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.04)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var universalFileDropStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down.fill")
                .foregroundStyle(.cyan)
            Text("拖入图片看图 / PDF 处理 / 压缩包秒解")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundStyle(.secondary.opacity(0.4))
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard let first = urls.first else { return false }
            onDismissHub?()
            AppFileRouter.routeOpen(urls: [first])
            return true
        }
    }

    private var footerActions: some View {
        HStack {
            Button("打开 Prism 主工作台") {
                onDismissHub?()
                onOpenWorkspace?(.wellness)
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
