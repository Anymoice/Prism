import AppKit
import SwiftUI

public enum PrismWorkspaceSection: String, CaseIterable, Identifiable, Sendable {
    case wellness = "屏幕时间与护眼"
    case clipboard = "剪贴板历史库"
    case archive = "解压缩与打包"
    case imageViewer = "极速 HDR 看图"
    case mouseScroll = "鼠标滚轮增强"
    case pdfToolkit = "PDF 阅读与工具"
    case captureAndRecord = "截图与高清录屏"
    case takeover = "文件关联与权限引导"
    case settings = "模块开关与偏好"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .wellness: return "hourglass.badge.eye"
        case .clipboard: return "doc.on.clipboard"
        case .archive: return "doc.zipper"
        case .imageViewer: return "photo.on.rectangle.angled"
        case .mouseScroll: return "computermouse.fill"
        case .pdfToolkit: return "doc.richtext"
        case .captureAndRecord: return "camera.viewfinder"
        case .takeover: return "checkmark.seal"
        case .settings: return "switch.2"
        }
    }
}

/// Unified native macOS 26 `NavigationSplitView` main workspace window hosting all 8 modules,
/// modular zero-overhead switches, and the guided file-association takeover wizard.
public struct PrismWorkspaceView: View {
    @State private var selection: PrismWorkspaceSection
    @Bindable private var settings = PrismSettings.shared
    private let recorder = ScreenRecorderEngine.shared

    public init(initialSection: PrismWorkspaceSection = .wellness) {
        _selection = State(initialValue: initialSection)
    }

    public var body: some View {
        NavigationSplitView {
            List(PrismWorkspaceSection.allCases, selection: $selection) { section in
                Label(section.rawValue, systemImage: section.icon)
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 195, ideal: 215, max: 250)
        } detail: {
            detailContent
        }
        .frame(minWidth: 960, minHeight: 640)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selection {
        case .wellness:
            WellnessDashboardView()
        case .clipboard:
            ClipboardQuickPanelView()
        case .archive:
            ArchiveWorkspaceView()
        case .imageViewer:
            ImageViewerWorkspaceView()
        case .mouseScroll:
            MouseScrollSettingsView()
        case .pdfToolkit:
            PDFToolkitWorkspaceView()
        case .captureAndRecord:
            captureAndRecorderDashboard
        case .takeover:
            OnboardingTakeoverView()
        case .settings:
            modularSettingsView
        }
    }

    private var captureAndRecorderDashboard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("1Capture 风格一体化截图、长截图与贴图套件")
                        .font(.headline)

                    HStack(spacing: 16) {
                        Picker("快捷双击唤起", selection: $settings.doubleTapModifier) {
                            ForEach(PrismSettings.DoubleTapModifier.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .frame(width: 225)

                        Picker("选区默认工具", selection: $settings.defaultCaptureTool) {
                            ForEach(CaptureInlineTool.allCases) { tool in
                                Text(tool.rawValue).tag(tool)
                            }
                        }
                        .frame(width: 210)

                        Picker("截图翻译目标语言", selection: $settings.translationTargetLanguage) {
                            ForEach(TranslationTargetLanguage.allCases) { lang in
                                Text(lang.label).tag(lang)
                            }
                        }
                        .frame(width: 190)
                    }
                    .font(.subheadline)

                    HStack(spacing: 18) {
                        Toggle("选区时显示 5x 放大镜与色值", isOn: $settings.showCaptureMagnifierLoupe)
                        Toggle("截图快门提示音", isOn: $settings.playCaptureShutterSound)
                        Toggle("默认附加 1px 描边", isOn: $settings.screenshotOnePixelBorder)

                        HStack(spacing: 6) {
                            Text("文件名前缀:").foregroundStyle(.secondary)
                            TextField("Prism", text: $settings.customScreenshotFilePrefix)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 96)
                        }
                    }
                    .font(.subheadline)

                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
                            } label: {
                                Label("全能框选 (16项标注/翻译/标尺/长截图)", systemImage: "crop")
                            }
                            .buttonStyle(.glassProminent)

                            Button {
                                ScreenshotCoordinator.shared.startCapture(mode: .lastArea)
                            } label: {
                                Label("重截上次区域", systemImage: "arrow.counterclockwise")
                            }
                            .buttonStyle(.glass)
                            .disabled(ScreenshotCoordinator.shared.lastCapturedRect == nil)

                            Button {
                                ScreenshotCoordinator.shared.startCapture(mode: .interactiveOCR)
                            } label: {
                                Label("框选离线 OCR", systemImage: "text.viewfinder")
                            }
                            .buttonStyle(.glass)

                            Button {
                                PinnedImageManager.shared.pinCurrentClipboardImage()
                            } label: {
                                Label("剪贴板图片/文字贴图", systemImage: "pin.fill")
                            }
                            .buttonStyle(.glass)

                            Button {
                                ScreenshotCoordinator.shared.startCapture(mode: .fullScreen, delaySeconds: 3)
                            } label: {
                                Label("延时 3 秒全屏", systemImage: "timer")
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }
                .padding(18)
                .prismGlassCard(cornerRadius: 18)

                VStack(alignment: .leading, spacing: 12) {
                    Text("1Capture 风格高清录屏、实时屏幕画板与剪辑引擎")
                        .font(.headline)

                    HStack(spacing: 16) {
                        Picker("导出格式", selection: Bindable(recorder).selectedFormat) {
                            ForEach(ScreenRecorderEngine.OutputFormat.allCases, id: \.rawValue) { fmt in
                                Text(fmt.rawValue).tag(fmt)
                            }
                        }
                        .frame(width: 185)

                        Picker("视频编码", selection: $settings.recorderCodec) {
                            ForEach(PrismSettings.RecorderVideoCodec.allCases) { codec in
                                Text(codec.rawValue).tag(codec)
                            }
                        }
                        .frame(width: 175)

                        Picker("录制帧率", selection: $settings.recorderFPS) {
                            Text("30 FPS").tag(30)
                            Text("60 FPS").tag(60)
                            Text("120 FPS (ProMotion)").tag(120)
                        }
                        .frame(width: 175)

                        Picker("倒计时", selection: $settings.recorderCountdownSeconds) {
                            Text("无").tag(0)
                            Text("3 秒").tag(3)
                            Text("5 秒").tag(5)
                        }
                        .frame(width: 120)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 18) {
                            Toggle("免驱动系统全局内录音频", isOn: $settings.recordSystemAudio)
                            Toggle("同步录制麦克风配音", isOn: $settings.recordMicrophone)
                            Toggle("快捷键按键回显胶囊", isOn: $settings.showKeystrokeHUDDuringRecording)
                        }
                        HStack(spacing: 18) {
                            Toggle("鼠标点击扩散波纹高亮", isOn: $settings.showMouseClickEffects)
                            Toggle("光标跟随聚焦光环 (Cursor Halo)", isOn: $settings.showCursorHaloDuringRecording)
                            Toggle("实时标注使用激光笔（3秒自动消隐）", isOn: $settings.liveDrawingLaserMode)
                        }
                        HStack(spacing: 18) {
                            Toggle("点击自动平滑缩放导出 (Auto-Zoom)", isOn: $settings.enableAutoZoomOnRecordingClick)
                            if settings.enableAutoZoomOnRecordingClick {
                                HStack(spacing: 6) {
                                    Text("缩放倍率 \(String(format: "%.2fx", settings.autoZoomScale))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Slider(value: $settings.autoZoomScale, in: 1.25...2.2, step: 0.05)
                                        .frame(width: 120)
                                }
                            }
                        }
                    }
                    .font(.subheadline)

                    GlassEffectContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            Button {
                                recorder.toggleRecording()
                            } label: {
                                Label(
                                    recorder.isRecording ? "停止当前录制 (\(recorder.elapsedSeconds)s)" : "立即开始全屏录制 (⌥R)",
                                    systemImage: recorder.isRecording ? "stop.fill" : "record.circle.fill"
                                )
                            }
                            .buttonStyle(.glassProminent)
                            .tint(recorder.isRecording ? .red : .accentColor)

                            Button("框选区域录屏 / 录 GIF") {
                                ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
                            }
                            .buttonStyle(.glass)

                            Button("打开保存目录") {
                                try? FileManager.default.createDirectory(at: settings.saveDirectoryURL, withIntermediateDirectories: true)
                                NSWorkspace.shared.open(settings.saveDirectoryURL)
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }
                .padding(18)
                .prismGlassCard(cornerRadius: 18)
            }
            .padding(24)
        }
    }

    private var modularSettingsView: some View {
        let updater = GitHubUpdateChecker.shared
        let permissions = PermissionsCenter.shared

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                softwareUpdateCard(updater: updater)

                permissionsTroubleshooterCard(permissions: permissions)

                generalAndShortcutsCard

                Text("八大原生模块独立启停开关（关闭即彻底卸载对应后台监听与内存）")
                    .font(.headline)

                VStack(spacing: 10) {
                    moduleSwitchRow("1. 截图、置顶贴图、16 项标注、翻译与离线 OCR", subtitle: "支持选区直接即时标注、像素标尺、Vision 自动打码、PNG/JPEG/HEIC/WebP", isOn: $settings.isCaptureEnabled)
                    moduleSwitchRow("2. 高清录屏、系统内录与按键回显", subtitle: "支持 H.264/HEVC、点击自动平滑缩放 (Auto-Zoom) 与激光笔", isOn: $settings.isRecorderEnabled)
                    moduleSwitchRow("3. 剪贴板历史中心（本地 AES-256 加密存储）", subtitle: "支持粘贴队列、多选合并、智能文本变换 · 自动过滤密码标记", isOn: $settings.isClipboardEnabled)
                    moduleSwitchRow("4. 原生解压缩与清净归档器（防路径穿越/解压炸弹）", subtitle: "支持 ZIP / 7Z / RAR / TAR / GZ / BZ2 / XZ / AAR 与中文编码修复", isOn: $settings.isArchiveEnabled)
                    moduleSwitchRow("5. 极速 EDR / HDR 看图与实况文本", subtitle: "支持 RAW / HEIC / WebP / GIF / TIFF 双击极速打开", isOn: $settings.isImageViewerEnabled)
                    moduleSwitchRow("6. 鼠标滚轮增强（独立 CGEventTap 引擎）", subtitle: "仅反转外接鼠标滚轮、不影响触控板 · 120Hz 平滑滚动与按应用排除", isOn: $settings.isMouseScrollEnabled)
                    moduleSwitchRow("7. 原生 PDFKit 阅读批注与工具箱", subtitle: "支持暗黑阅读、触控板手写签名、加密/解密与双层可搜索 OCR PDF", isOn: $settings.isPDFToolkitEnabled)
                    moduleSwitchRow("8. 屏幕使用时间统计与护眼休息遮罩", subtitle: "支持日/周图表、45+5 休息周期、锁屏/睡眠自动暂停与会议自动顺延", isOn: $settings.isWellnessEnabled)
                }
                .padding(16)
                .prismGlassCard(cornerRadius: 18)

                VStack(alignment: .leading, spacing: 12) {
                    Text("剪贴板本地加密与解压缩偏好")
                        .font(.headline)

                    Toggle("使用 AES-256-GCM 加密存储本地剪贴板历史（密钥存于本机钥匙串）", isOn: $settings.clipboardLocalEncryptionEnabled)
                    Text("提示：在 macOS 26/27「系统设置 → 隐私与安全性 → 从其他 App 粘贴」中将 Prism 设为「始终允许」，可避免后台记录剪贴板时频繁弹窗。")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Divider().opacity(0.3)

                    Picker("Finder 双击压缩包行为", selection: $settings.archiveDoubleClickAction) {
                        ForEach(PrismSettings.ArchiveDoubleClickAction.allCases, id: \.rawValue) { act in
                            Text(act.title).tag(act)
                        }
                    }
                    .frame(maxWidth: 420)

                    Toggle("创建压缩包时默认剔除 .DS_Store 与 __MACOSX 隐藏文件", isOn: $settings.stripMacMetadataOnCompress)
                }
                .padding(16)
                .prismGlassCard(cornerRadius: 18)
            }
            .padding(24)
        }
        .task {
            permissions.refreshStatuses()
            await permissions.probeScreenCaptureLive()
        }
    }

    private var generalAndShortcutsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("开机自启与全局快捷键录制（自动冲突检测）")
                    .font(.headline)
                Spacer()
                Toggle("登录 macOS 时自动启动 Prism", isOn: $settings.launchAtLogin)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)

                Button("全部恢复默认") {
                    GlobalHotKeyCenter.shared.resetAllBindings()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }

            Divider().opacity(0.3)

            VStack(spacing: 8) {
                ForEach(GlobalHotKeyCenter.Action.allCases) { action in
                    HStack {
                        Text(action.title)
                            .font(.subheadline)
                        Spacer()
                        ShortcutRecorderButton(action: action)
                    }
                }
            }
        }
        .padding(16)
        .prismGlassCard(cornerRadius: 18)
    }

    private func softwareUpdateCard(updater: GitHubUpdateChecker) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text("Prism（棱镜） v\(updater.currentVersion) (Build \(updater.currentBuildNumber))")
                        .font(.headline)
                    Text("macOS 26+ 原生 Liquid Glass 全能效率套件 · GitHub Releases 自动检测")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("启动时自动检查更新", isOn: Bindable(updater).autoCheckEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)

                Button {
                    Task { await updater.checkForUpdates(userInitiated: true) }
                } label: {
                    Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.glassProminent)
            }

            switch updater.state {
            case .idle:
                EmptyView()
            case .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在查询 GitHub Releases 最新版本...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .upToDate(let latest):
                Label("当前已是最新版本（v\(latest)）", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            case .updateAvailable(let release):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("发现新版本 \(release.tagName)", systemImage: "sparkles")
                            .font(.subheadline.bold())
                            .foregroundStyle(.blue)
                        if let size = release.dmgSizeBytes {
                            Text("(\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("下载并打开 Prism.dmg") {
                            Task { await updater.downloadAndMountDMG(for: release) }
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)

                        Button("查看更新日志") {
                            NSWorkspace.shared.open(release.htmlURL)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }

                    if !release.notes.isEmpty {
                        Text(release.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.06)))
            case .downloading(_, let release):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在下载 Prism-\(release.tagName).dmg 到「下载」目录并自动解除隔离属性...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .downloaded(let localDMG, let release):
                HStack {
                    Label("已下载并打开 Prism-\(release.tagName).dmg，请拖入 Applications 覆盖安装。", systemImage: "checkmark.seal.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                    Spacer()
                    Button("再次打开 DMG") {
                        NSWorkspace.shared.open(localDMG)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .prismGlassCard(cornerRadius: 18)
    }

    private func permissionsTroubleshooterCard(permissions: PermissionsCenter) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("系统权限状态与授权排障")
                    .font(.headline)
                Spacer()
                Button("重启 Prism 生效") {
                    permissions.relaunchSelf()
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Button("已授权仍弹窗？重置旧签名缓存并重启") {
                    permissions.resetStaleTCCAndRelaunch()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }

            HStack(spacing: 12) {
                Label(
                    permissions.hasScreenCapture ? "屏幕录制：已授权" : "屏幕录制：未授权",
                    systemImage: permissions.hasScreenCapture ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(permissions.hasScreenCapture ? .green : .orange)

                Label(
                    permissions.hasAccessibility ? "辅助功能：已授权" : "辅助功能：未授权",
                    systemImage: permissions.hasAccessibility ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(permissions.hasAccessibility ? .green : .orange)

                Label(
                    permissions.hasInputMonitoring ? "输入监控：已授权" : "输入监控：未授权",
                    systemImage: permissions.hasInputMonitoring ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(permissions.hasInputMonitoring ? .green : .orange)

                Spacer()

                Button("打开系统隐私设置") {
                    permissions.openSystemSettingsPane("Privacy_ScreenCapture")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
            .font(.caption.weight(.medium))
        }
        .padding(16)
        .prismGlassCard(cornerRadius: 18)
    }

    private func moduleSwitchRow(_ title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
        }
        .padding(.vertical, 4)
    }
}
