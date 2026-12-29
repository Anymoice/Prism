import AppKit
import SwiftUI

public enum PrismWorkspaceSection: String, CaseIterable, Identifiable, Sendable {
    case captureAndRecord = "截图与高清录屏"
    case clipboard = "剪贴板历史库"
    case archive = "解压缩与打包"
    case imageViewer = "极速 HDR 看图"
    case pdfToolkit = "PDF 阅读与工具"
    case mouseScroll = "鼠标滚轮增强"
    case wellness = "屏幕时间与护眼"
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

/// Unified native macOS 26/27 `NavigationSplitView` main workspace window hosting all 8 modules
/// organized into 4 semantic sidebar groups with live status badges, grouped settings, and 1-click updater.
public struct PrismWorkspaceView: View {
    @State private var selection: PrismWorkspaceSection
    @Bindable private var settings = PrismSettings.shared
    private let recorder = ScreenRecorderEngine.shared
    private let clipboard = ClipboardService.shared
    private let mouseScroll = MouseScrollEngine.shared
    private let wellness = WellnessCoordinator.shared
    private let archiveProgress = ArchiveJobProgress.shared
    private let updater = GitHubUpdateChecker.shared
    private let pinned = PinnedImageManager.shared

    public init(initialSection: PrismWorkspaceSection = .wellness) {
        _selection = State(initialValue: initialSection)
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("效率核心") {
                    sidebarRow(.captureAndRecord)
                    sidebarRow(.clipboard)
                }
                Section("文件与媒体") {
                    sidebarRow(.archive)
                    sidebarRow(.imageViewer)
                    sidebarRow(.pdfToolkit)
                }
                Section("输入与健康") {
                    sidebarRow(.mouseScroll)
                    sidebarRow(.wellness)
                }
                Section("系统与偏好") {
                    sidebarRow(.takeover)
                    sidebarRow(.settings)
                }
            }
            .navigationSplitViewColumnWidth(min: 205, ideal: 225, max: 260)
        } detail: {
            detailContent
        }
        .frame(minWidth: 980, minHeight: 650)
    }

    @ViewBuilder
    private func sidebarRow(_ section: PrismWorkspaceSection) -> some View {
        HStack(spacing: 8) {
            Label(section.rawValue, systemImage: section.icon)
            Spacer(minLength: 4)
            sidebarBadge(for: section)
        }
        .tag(section)
    }

    @ViewBuilder
    private func sidebarBadge(for section: PrismWorkspaceSection) -> some View {
        switch section {
        case .captureAndRecord:
            if recorder.isRecording {
                Text("REC \(recorder.elapsedSeconds)s")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.red.opacity(0.85)))
                    .foregroundStyle(.white)
            } else if !pinned.activePanels.isEmpty {
                Text("贴图 \(pinned.activePanels.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .clipboard:
            if !clipboard.items.isEmpty {
                Text("\(clipboard.items.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .archive:
            if archiveProgress.isRunning {
                ProgressView()
                    .controlSize(.mini)
            }
        case .mouseScroll:
            if settings.isMouseScrollEnabled {
                Circle()
                    .fill(mouseScroll.isTemporarilyPaused ? Color.orange : Color.green)
                    .frame(width: 7, height: 7)
            }
        case .wellness:
            if wellness.isPomodoroActive {
                Text("🍅\(wellness.pomodoroRemainingSeconds / 60)m")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.orange)
            } else if wellness.todayTotalSeconds > 0 {
                Text(WellnessCoordinator.formatDuration(wellness.todayTotalSeconds))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .settings:
            if updater.hasAvailableUpdate {
                Text("新版本")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor))
                    .foregroundStyle(.white)
            }
        default:
            EmptyView()
        }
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
                    Text("1Capture 风格多屏全能截图、离线神经翻译、多图拼接与贴图套件")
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
                        Toggle("5x 放大镜坐标与色值 (C 键切换)", isOn: $settings.showCaptureMagnifierLoupe)
                        Toggle("左下角快速预览卡", isOn: $settings.showCaptureQuickAccessOverlay)
                        Toggle("保留 7 天暂存画廊", isOn: $settings.keepCaptureHistoryGallery)
                        Toggle("重启恢复桌面贴图", isOn: $settings.restorePinnedImagesOnLaunch)
                    }
                    .font(.subheadline)

                    HStack(spacing: 18) {
                        Toggle("纯净壁纸桌面模式", isOn: $settings.captureCleanDesktopMode)
                        Toggle("截图快门提示音", isOn: $settings.playCaptureShutterSound)
                        Toggle("默认 1px 描边", isOn: $settings.screenshotOnePixelBorder)

                        HStack(spacing: 6) {
                            Text("前缀:").foregroundStyle(.secondary)
                            TextField("Prism", text: $settings.customScreenshotFilePrefix)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 90)
                        }
                    }
                    .font(.subheadline)

                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
                            } label: {
                                Label("全能框选 (曲线箭头/表格提取/长截图)", systemImage: "crop")
                            }
                            .buttonStyle(.glassProminent)

                            Button {
                                CaptureHistoryManager.shared.openGalleryWindow()
                            } label: {
                                Label("最近截图画廊 (\(CaptureHistoryManager.shared.records.count))", systemImage: "photo.stack")
                            }
                            .buttonStyle(.glass)

                            Button {
                                ScreenshotCoordinator.shared.startCapture(mode: .interactiveTranslate)
                            } label: {
                                Label("框选离线翻译", systemImage: "character.bubble")
                            }
                            .buttonStyle(.glass)

                            Button {
                                ScreenshotCoordinator.shared.startCapture(mode: .interactiveOCR)
                            } label: {
                                Label("框选离线 OCR", systemImage: "text.viewfinder")
                            }
                            .buttonStyle(.glass)

                            Button {
                                PinnedImageManager.shared.pinCurrentClipboardImage()
                            } label: {
                                Label("剪贴板贴图", systemImage: "pin.fill")
                            }
                            .buttonStyle(.glass)

                            Button {
                                ScreenshotCoordinator.shared.presentStitchStudioFromFilePicker()
                            } label: {
                                Label("多图拼接 / 转 PDF", systemImage: "rectangle.split.2x1")
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }
                .padding(18)
                .prismGlassCard(cornerRadius: 18)

                VStack(alignment: .leading, spacing: 12) {
                    Text("防崩溃分段高清录屏、单窗口纯净录制与单应用内录引擎")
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

                    HStack(spacing: 16) {
                        Toggle("免驱动系统内录音频", isOn: $settings.recordSystemAudio)
                        if settings.recordSystemAudio {
                            Picker("音源过滤", selection: Bindable(recorder).isolatedAudioBundleID) {
                                Text("系统全局声音").tag("")
                                ForEach(runningUserApps, id: \.bundleIdentifier) { app in
                                    Text("仅录制：\(app.localizedName ?? app.bundleIdentifier ?? "App")")
                                        .tag(app.bundleIdentifier ?? "")
                                }
                            }
                            .frame(width: 240)
                        }
                        Toggle("同步录制麦克风与实时电平表", isOn: $settings.recordMicrophone)
                    }
                    .font(.subheadline)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 18) {
                            Toggle("快捷键按键回显胶囊", isOn: $settings.showKeystrokeHUDDuringRecording)
                            Toggle("鼠标点击扩散波纹高亮", isOn: $settings.showMouseClickEffects)
                            Toggle("光标聚焦光环 (Cursor Halo)", isOn: $settings.showCursorHaloDuringRecording)
                            Toggle("激光笔标注（3秒自动消隐）", isOn: $settings.liveDrawingLaserMode)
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

                            Button {
                                ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
                            } label: {
                                Label("框选区域录屏 / GIF", systemImage: "rectangle.dashed.badge.record")
                            }
                            .buttonStyle(.glass)
                            .disabled(recorder.isRecording)

                            Button {
                                recorder.presentWindowPickerAndRecord()
                            } label: {
                                Label("单窗口纯净隔离录制", systemImage: "macwindow.badge.plus")
                            }
                            .buttonStyle(.glass)
                            .disabled(recorder.isRecording)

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

    private var runningUserApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular &&
            $0.bundleIdentifier != nil &&
            $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }
    }

    private var modularSettingsView: some View {
        let permissions = PermissionsCenter.shared

        return Form {
            Section("版本检查与一键无感覆盖更新") {
                softwareUpdateSectionContent
            }

            Section("系统权限全量快检与排障") {
                permissionsTroubleshooterContent(permissions: permissions)
            }

            Section {
                Toggle("登录 macOS 时自动启动 Prism", isOn: $settings.launchAtLogin)
                ForEach(GlobalHotKeyCenter.Action.allCases) { action in
                    HStack {
                        Text(action.title)
                        Spacer()
                        ShortcutRecorderButton(action: action)
                    }
                }
            } header: {
                HStack {
                    Text("开机自启与全局快捷键录制（自动冲突检测）")
                    Spacer()
                    Button("全部恢复默认") {
                        GlobalHotKeyCenter.shared.resetAllBindings()
                    }
                    .controlSize(.small)
                }
            }

            Section("八大原生模块独立启停开关（关闭即彻底卸载对应后台监听与内存）") {
                moduleSwitchRow("1. 截图、置顶贴图、拼接工作台、离线翻译与 OCR", subtitle: "支持多屏冻帧选区、16 项标注、像素标尺、Vision 自动打码、PNG/JPEG/HEIC/WebP", isOn: $settings.isCaptureEnabled)
                moduleSwitchRow("2. 防崩溃高清录屏、单窗口隔离与单应用内录", subtitle: "支持 H.264/HEVC、2 秒分段防丢帧、麦克风电平表、点击 Auto-Zoom 与激光笔", isOn: $settings.isRecorderEnabled)
                moduleSwitchRow("3. 剪贴板历史库与快捷短语（全二进制 AES-256 加密）", subtitle: "支持图片后台静默 OCR 检索、粘贴队列、多选合并、动态变量短语模板", isOn: $settings.isClipboardEnabled)
                moduleSwitchRow("4. 原生解压缩与加密 ZIP 归档器（防路径穿越/炸弹）", subtitle: "支持进度条与取消、勾选局部解压、分卷识别与密码解压/加密打包", isOn: $settings.isArchiveEnabled)
                moduleSwitchRow("5. 极速 HDR 看图、A/B 对比与批量格式转换", subtitle: "支持触控板硬件捏合缩放、导航小地图、裁剪改尺寸与抹除隐私 EXIF", isOn: $settings.isImageViewerEnabled)
                moduleSwitchRow("6. 鼠标滚轮增强（独立 CGEventTap 引擎）", subtitle: "仅反转外接鼠标滚轮、Shift 横滚、Option 飞轮加速、侧键映射与按应用独立调速", isOn: $settings.isMouseScrollEnabled)
                moduleSwitchRow("7. 原生 PDFKit 阅读批注与工具箱", subtitle: "支持密码解锁/移除、缩略图拖拽重排、一键裁白边、批注固化防篡改与双层 OCR", isOn: $settings.isPDFToolkitEnabled)
                moduleSwitchRow("8. 屏幕使用时间、每日限额提醒与专注番茄钟", subtitle: "支持 30 秒批处理低功耗落盘、日/周图表、45+5 护眼遮罩与本地 CSV/JSON 导出", isOn: $settings.isWellnessEnabled)
            }

            Section("剪贴板本地加密、内联短语与解压缩偏好") {
                Toggle("使用 AES-256-GCM 加密存储本地剪贴板文本、图片与富文本（密钥存于本机钥匙串）", isOn: $settings.clipboardLocalEncryptionEnabled)
                Toggle("全局 ;关键字 内联快捷短语自动展开（无需打开剪贴板面板）", isOn: $settings.clipboardInlineSnippetExpansionEnabled)
                    .onChange(of: settings.clipboardInlineSnippetExpansionEnabled) { _, _ in
                        ClipboardService.shared.syncRunningState()
                    }
                HStack {
                    Text("提示：在「系统设置 → 隐私与安全性 → 从其他 App 粘贴」中设为「始终允许」可彻底免弹窗")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("跳转粘贴设置") {
                        permissions.openPasteboardSettings()
                    }
                    .controlSize(.small)
                }
                Picker("Finder 双击压缩包行为", selection: $settings.archiveDoubleClickAction) {
                    ForEach(PrismSettings.ArchiveDoubleClickAction.allCases, id: \.rawValue) { act in
                        Text(act.title).tag(act)
                    }
                }
                Toggle("创建压缩包时默认剔除 .DS_Store 与 __MACOSX 隐藏文件", isOn: $settings.stripMacMetadataOnCompress)
            }

            Section("加密配置备份与跨 Mac 迁移 (.prismbackup)") {
                HStack(spacing: 12) {
                    Button {
                        workspaceBackupMessage = PrismBackupService.runInteractiveExport()
                    } label: {
                        Label("导出加密配置备份 (.prismbackup)...", systemImage: "square.and.arrow.up.on.square")
                    }

                    Button {
                        workspaceBackupMessage = PrismBackupService.runInteractiveImport()
                    } label: {
                        Label("从备份恢复设置与短语库...", systemImage: "arrow.down.doc")
                    }

                    Spacer()
                }
                if let workspaceBackupMessage {
                    Text(workspaceBackupMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            permissions.refreshStatuses()
            await permissions.probeScreenCaptureLive()
        }
    }

    @State private var workspaceBackupMessage: String?

    @ViewBuilder
    private var softwareUpdateSectionContent: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("Prism（棱镜） v\(updater.currentVersion) (Build \(updater.currentBuildNumber))")
                    .font(.headline)
                Text("macOS 26+/27 原生 Liquid Glass 八合一效率套件 · 支持 SHA-256 校验与独立进程无感覆盖更新")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("仅检查") {
                Task { await updater.checkForUpdates(userInitiated: true, installImmediatelyIfFound: false) }
            }

            Button {
                Task { await updater.checkForUpdates(userInitiated: true, installImmediatelyIfFound: true) }
            } label: {
                Label("检查并自动覆盖更新", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.borderedProminent)
        }

        HStack(spacing: 24) {
            Toggle("启动及每 6 小时自动检查新版本", isOn: Bindable(updater).autoCheckEnabled)
            Toggle("发现新版本时后台自动下载、校验并覆盖安装重启", isOn: Bindable(updater).autoInstallEnabled)
        }
        .font(.subheadline)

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
                    Button("一键覆盖更新并自动重启") {
                        Task { await updater.installUpdateAndRelaunch(for: release) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("仅下载打开 DMG") {
                        Task { await updater.downloadAndMountDMG(for: release) }
                    }
                    .controlSize(.small)

                    Button("更新日志") {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .controlSize(.small)
                }

                if !release.notes.isEmpty {
                    Text(release.notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
            }
            .padding(.vertical, 4)
        case .downloading(let progress, let release):
            VStack(alignment: .leading, spacing: 5) {
                ProgressView(value: progress)
                Text("正在下载 Prism-\(release.tagName).dmg (\(Int(progress * 100))%)...")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .verifying(let release):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在对 Prism-\(release.tagName).dmg 执行 SHA-256 密码学完整性校验...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .installing(let release):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在通过独立守护脚本原子覆盖安装 Prism \(release.tagName) 并清除隔离属性，即将自动重启生效...")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.blue)
            }
        case .downloaded(let localDMG, let release):
            HStack {
                Label("已下载并校验 Prism-\(release.tagName).dmg", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                Spacer()
                Button("立即覆盖安装并重启") {
                    Task { await updater.installUpdateAndRelaunch(localDMG: localDMG, for: release) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button("在 Finder 打开 DMG") {
                    NSWorkspace.shared.open(localDMG)
                }
                .controlSize(.small)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func permissionsTroubleshooterContent(permissions: PermissionsCenter) -> some View {
        HStack(spacing: 12) {
            permissionBadge("屏幕录制", ok: permissions.hasScreenCapture) {
                permissions.requestScreenCaptureExplicitly()
            }
            permissionBadge("辅助功能", ok: permissions.hasAccessibility) {
                _ = permissions.requestAccessibilityIfNeeded(prompt: true)
            }
            permissionBadge("输入监控", ok: permissions.hasInputMonitoring) {
                if !permissions.requestInputMonitoringIfNeeded(prompt: true) {
                    permissions.openSystemSettingsPane("Privacy_ListenEvent")
                }
            }
            permissionBadge("麦克风", ok: permissions.hasMicrophone) {
                Task { _ = await permissions.requestMicrophoneIfNeeded() }
            }
            permissionBadge("摄像头", ok: permissions.hasCamera) {
                Task { _ = await permissions.requestCameraIfNeeded() }
            }
            permissionBadge("通知", ok: permissions.hasNotifications) {
                Task { _ = await permissions.requestNotificationsExplicitly() }
            }
        }
        .font(.caption.weight(.medium))

        HStack {
            Button("打开系统隐私设置") {
                permissions.openSystemSettingsPane("Privacy_ScreenCapture")
            }
            .controlSize(.small)

            Button("重启 Prism 生效") {
                permissions.relaunchSelf()
            }
            .controlSize(.small)

            Button("已授权仍弹窗？重置旧签名缓存并重启") {
                permissions.resetStaleTCCAndRelaunch()
            }
            .controlSize(.small)
        }
    }

    private func permissionBadge(_ name: String, ok: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(name, systemImage: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
        }
        .buttonStyle(.plain)
        .help(ok ? "\(name)：已授权" : "点击前往授权\(name)")
    }

    private func moduleSwitchRow(_ title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
