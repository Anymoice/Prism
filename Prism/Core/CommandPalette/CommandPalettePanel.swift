import AppKit
import SwiftUI

/// Spotlight-like Global Liquid Glass Command Palette (`⌘⇧P`) providing instant keyboard-driven
/// access to every feature across all 7 Prism native modules.
@MainActor
public final class CommandPaletteCoordinator {
    public static let shared = CommandPaletteCoordinator()

    public var onOpenWorkspaceSection: ((PrismWorkspaceSection) -> Void)?

    private var panel: CommandPaletteKeyPanel?

    private init() {}

    public func toggle() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
            return
        }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 620, height: 420)
        let rect = NSRect(
            x: screen.midX - size.width / 2,
            y: screen.midY - size.height / 2 + 80,
            width: size.width,
            height: size.height
        )

        let commands = buildCommands()
        let rootView = CommandPaletteView(
            commands: commands,
            onExecute: { [weak self] cmd in
                self?.panel?.orderOut(nil)
                cmd.action()
            },
            onClose: { [weak self] in
                self?.panel?.orderOut(nil)
            }
        )

        if let panel {
            panel.setFrame(rect, display: true)
            panel.updateContent { rootView }
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            let newPanel = CommandPaletteKeyPanel(
                contentRect: rect,
                cornerRadius: 22,
                glassStyle: .regular,
                activatesApp: true,
                level: .statusBar
            ) {
                rootView
            }
            panel = newPanel
            newPanel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func buildCommands() -> [PrismCommandItem] {
        let hotkeys = GlobalHotKeyCenter.shared
        return [
            PrismCommandItem(
                title: "全能区域截图 / 实时标注 / 长截图 / 录屏",
                subtitle: "截图与贴图",
                icon: "crop",
                shortcut: hotkeys.binding(for: .captureArea).displayString,
                keywords: "screenshot capture area annotate"
            ) {
                ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
            },
            PrismCommandItem(
                title: "窗口吸附截图",
                subtitle: "截图与贴图",
                icon: "macwindow",
                shortcut: hotkeys.binding(for: .captureWindow).displayString,
                keywords: "window capture snap"
            ) {
                ScreenshotCoordinator.shared.startCapture(mode: .interactiveWindow)
            },
            PrismCommandItem(
                title: "框选离线 OCR 识字与二维码",
                subtitle: "截图与贴图",
                icon: "text.viewfinder",
                shortcut: hotkeys.binding(for: .captureOCR).displayString,
                keywords: "ocr text vision qr"
            ) {
                ScreenshotCoordinator.shared.startCapture(mode: .interactiveOCR)
            },
            PrismCommandItem(
                title: "框选离线神经截图翻译（图片覆盖 / 双语对照）",
                subtitle: "截图与贴图",
                icon: "character.bubble",
                shortcut: nil,
                keywords: "translate translation offline language"
            ) {
                ScreenshotCoordinator.shared.startCapture(mode: .interactiveTranslate)
            },
            PrismCommandItem(
                title: "多图横纵拼接与合成多页 PDF 工作台",
                subtitle: "截图与贴图",
                icon: "rectangle.split.2x1",
                shortcut: nil,
                keywords: "stitch combine long image pdf"
            ) {
                ScreenshotCoordinator.shared.presentStitchStudioFromFilePicker()
            },
            PrismCommandItem(
                title: "将剪贴板图片或文本置顶贴图到桌面",
                subtitle: "截图与贴图",
                icon: "pin.fill",
                shortcut: nil,
                keywords: "pin clipboard image float"
            ) {
                PinnedImageManager.shared.pinCurrentClipboardImage()
            },
            PrismCommandItem(
                title: ScreenRecorderEngine.shared.isRecording ? "停止当前高清录屏" : "开始全屏高清录屏 (防崩溃分段 MP4 / GIF)",
                subtitle: "高清录屏",
                icon: ScreenRecorderEngine.shared.isRecording ? "stop.circle.fill" : "record.circle",
                shortcut: hotkeys.binding(for: .toggleRecorder).displayString,
                keywords: "record screen video mp4 gif"
            ) {
                ScreenRecorderEngine.shared.toggleRecording()
            },
            PrismCommandItem(
                title: "单窗口纯净隔离录制（剔除桌面杂项与弹窗）",
                subtitle: "高清录屏",
                icon: "macwindow.badge.plus",
                shortcut: nil,
                keywords: "window isolate record clean"
            ) {
                ScreenRecorderEngine.shared.presentWindowPickerAndRecord()
            },
            PrismCommandItem(
                title: "打开剪贴板历史中心与快捷短语库",
                subtitle: "剪贴板",
                icon: "doc.on.clipboard",
                shortcut: hotkeys.binding(for: .toggleClipboard).displayString,
                keywords: "clipboard history paste snippets ocr"
            ) {
                ClipboardService.shared.toggleQuickPanel()
            },
            PrismCommandItem(
                title: "粘贴剪贴板队列下一条 (Paste Stack)",
                subtitle: "剪贴板",
                icon: "text.line.first.and.arrowtriangle.forward",
                shortcut: hotkeys.binding(for: .pasteNextInStack).displayString,
                keywords: "paste stack queue next"
            ) {
                ClipboardService.shared.pasteNextFromStack()
            },
            PrismCommandItem(
                title: "打开免解压压缩包浏览器与加密 ZIP 打包",
                subtitle: "解压缩",
                icon: "doc.zipper",
                shortcut: nil,
                keywords: "archive zip rar 7z extract password"
            ) {
                ArchiveCoordinator.shared.openBrowserWindow()
            },
            PrismCommandItem(
                title: "打开极速 HDR 看图器（支持 A/B 对比与批量转换）",
                subtitle: "看图工具",
                icon: "photo.on.rectangle.angled",
                shortcut: nil,
                keywords: "image viewer hdr live text batch compare exif"
            ) {
                ImageViewerCoordinator.shared.openImage()
            },
            PrismCommandItem(
                title: "暂停 / 恢复外接鼠标滚轮与侧键增强",
                subtitle: "鼠标滚轮增强",
                icon: "computermouse.fill",
                shortcut: nil,
                keywords: "mouse scroll wheel smooth mos reverse toggle"
            ) {
                if !PrismSettings.shared.isMouseScrollEnabled {
                    PrismSettings.shared.isMouseScrollEnabled = true
                    MouseScrollEngine.shared.isTemporarilyPaused = false
                } else {
                    MouseScrollEngine.shared.isTemporarilyPaused.toggle()
                }
            },
            PrismCommandItem(
                title: "打开鼠标滚轮按应用调速与侧键设置",
                subtitle: "鼠标滚轮增强",
                icon: "slider.horizontal.below.rectangle",
                shortcut: nil,
                keywords: "mouse scroll profile speed side button"
            ) {
                self.onOpenWorkspaceSection?(.mouseScroll)
            },
            PrismCommandItem(
                title: "打开原生 PDF 阅读、解密、裁白边与工具箱",
                subtitle: "PDF 工具箱",
                icon: "doc.richtext",
                shortcut: nil,
                keywords: "pdf reader merge split compress sign ocr unlock crop flatten"
            ) {
                PDFToolkitCoordinator.shared.openDocument()
            },
            PrismCommandItem(
                title: WellnessCoordinator.shared.isPomodoroActive ? "结束当前专注番茄钟" : "开启专注番茄钟（菜单栏实时倒计时）",
                subtitle: "屏幕时间与护眼",
                icon: "timer",
                shortcut: nil,
                keywords: "pomodoro focus timer menu bar"
            ) {
                WellnessCoordinator.shared.toggleFocusPomodoro()
            },
            PrismCommandItem(
                title: "立即进入护眼休息模式 (20-20-20)",
                subtitle: "屏幕时间与护眼",
                icon: "eye",
                shortcut: hotkeys.binding(for: .triggerBreak).displayString,
                keywords: "wellness break eye rest"
            ) {
                WellnessCoordinator.shared.triggerBreakNow(kind: .micro)
            },
            PrismCommandItem(
                title: "查看今日屏幕使用时间与每日应用限额",
                subtitle: "屏幕时间与护眼",
                icon: "chart.bar.xaxis",
                shortcut: nil,
                keywords: "screen time stats dashboard limit export"
            ) {
                self.onOpenWorkspaceSection?(.wellness)
            },
            PrismCommandItem(
                title: "打开最近截图暂存画廊（本地 50 张防误丢 / 二次标注 / 表格提取）",
                subtitle: "截图与贴图",
                icon: "photo.stack",
                shortcut: nil,
                keywords: "gallery history screenshot recent table markdown"
            ) {
                CaptureHistoryManager.shared.openGalleryWindow()
            },
            PrismCommandItem(
                title: "解锁全部幽灵穿透置顶贴图（恢复鼠标点击交互）",
                subtitle: "截图与贴图",
                icon: "hand.point.up.left.fill",
                shortcut: nil,
                keywords: "ghost pin unlock click through"
            ) {
                PinnedImageManager.shared.unlockAllClickThroughPanels()
            },
            PrismCommandItem(
                title: "一键检查更新并自动下载覆盖安装重启",
                subtitle: "系统设置",
                icon: "arrow.down.app.fill",
                shortcut: nil,
                keywords: "update upgrade auto install overwrite dmg relaunch"
            ) {
                self.onOpenWorkspaceSection?(.settings)
                Task { await GitHubUpdateChecker.shared.checkForUpdates(userInitiated: true, installImmediatelyIfFound: true) }
            },
            PrismCommandItem(
                title: "检查 Prism 软件包更新",
                subtitle: "系统设置",
                icon: "arrow.triangle.2.circlepath",
                shortcut: nil,
                keywords: "update github release dmg"
            ) {
                self.onOpenWorkspaceSection?(.settings)
                Task { await GitHubUpdateChecker.shared.checkForUpdates(userInitiated: true) }
            },
            PrismCommandItem(
                title: "导出 Prism 加密配置备份 (.prismbackup)",
                subtitle: "系统设置",
                icon: "externaldrive.badge.timemachine",
                shortcut: nil,
                keywords: "backup export encrypted settings snippets migration"
            ) {
                _ = PrismBackupService.runInteractiveExport()
            },
            PrismCommandItem(
                title: "从 .prismbackup 恢复加密配置备份",
                subtitle: "系统设置",
                icon: "arrow.clockwise.icloud",
                shortcut: nil,
                keywords: "backup restore import settings snippets"
            ) {
                _ = PrismBackupService.runInteractiveImport()
            },
            PrismCommandItem(
                title: "打开默认文件关联与权限引导",
                subtitle: "系统设置",
                icon: "checkmark.seal",
                shortcut: nil,
                keywords: "takeover permissions tcc settings"
            ) {
                self.onOpenWorkspaceSection?(.takeover)
            }
        ]
    }
}

private final class CommandPaletteKeyPanel: LiquidGlassPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct PrismCommandItem: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let icon: String
    let shortcut: String?
    let keywords: String
    let action: @MainActor () -> Void
}

private struct CommandPaletteView: View {
    let commands: [PrismCommandItem]
    let onExecute: (PrismCommandItem) -> Void
    let onClose: () -> Void

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var isFocused: Bool

    private var filtered: [PrismCommandItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return commands }
        return commands.filter { cmd in
            cmd.title.localizedCaseInsensitiveContains(q) ||
            cmd.subtitle.localizedCaseInsensitiveContains(q) ||
            cmd.keywords.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.blue)

                TextField("输入 Prism 命令、模块名或快捷键动作...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($isFocused)

                Text("⌘⇧P")
                    .font(.caption.monospaced())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.08)))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider().opacity(0.35)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, cmd in
                            let isSel = (idx == selectedIndex)
                            Button {
                                onExecute(cmd)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: cmd.icon)
                                        .font(.system(size: 15, weight: .semibold))
                                        .frame(width: 26, height: 26)
                                        .foregroundStyle(isSel ? .white : .blue)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(isSel ? Color.white.opacity(0.22) : Color.blue.opacity(0.12))
                                        )

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cmd.title)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(isSel ? .white : .primary)
                                        Text(cmd.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(isSel ? .white.opacity(0.8) : .secondary)
                                    }

                                    Spacer()

                                    if let sc = cmd.shortcut {
                                        Text(sc)
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6)
                                                    .fill(isSel ? Color.white.opacity(0.2) : Color.primary.opacity(0.08))
                                            )
                                            .foregroundStyle(isSel ? .white : .secondary)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(isSel ? Color.accentColor : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(cmd.id)
                            .onHover { hovering in
                                if hovering { selectedIndex = idx }
                            }
                        }
                    }
                    .padding(10)
                }
                .onChange(of: selectedIndex) { _, newIdx in
                    if newIdx >= 0 && newIdx < filtered.count {
                        proxy.scrollTo(filtered[newIdx].id, anchor: .center)
                    }
                }
            }

            Divider().opacity(0.35)

            HStack(spacing: 14) {
                Label("↑↓ 选择", systemImage: "arrow.up.arrow.down")
                Label("↩ 执行", systemImage: "return")
                Label("Esc 关闭", systemImage: "escape")
                Spacer()
                Text("共 \(filtered.count) 项命令")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .onAppear {
            isFocused = true
            selectedIndex = 0
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.downArrow) {
            if !filtered.isEmpty {
                selectedIndex = (selectedIndex + 1) % filtered.count
            }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if !filtered.isEmpty {
                selectedIndex = (selectedIndex - 1 + filtered.count) % filtered.count
            }
            return .handled
        }
        .onKeyPress(.return) {
            if selectedIndex >= 0 && selectedIndex < filtered.count {
                onExecute(filtered[selectedIndex])
            }
            return .handled
        }
        .onKeyPress(.escape) {
            onClose()
            return .handled
        }
    }
}
