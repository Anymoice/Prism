import AppKit
import SwiftUI

@main
struct PrismMainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            PrismStandardPreferencesView()
        }
    }
}

/// Native macOS `⌘,` multi-tab Preferences Window following Apple HIG with `.formStyle(.grouped)`.
public struct PrismStandardPreferencesView: View {
    @Bindable private var settings = PrismSettings.shared
    private let updater = GitHubUpdateChecker.shared
    private let permissions = PermissionsCenter.shared

    public init() {}

    public var body: some View {
        TabView {
            generalAndModulesTab
                .tabItem {
                    Label("通用与模块", systemImage: "switch.2")
                }

            shortcutsTab
                .tabItem {
                    Label("快捷键", systemImage: "command")
                }

            captureAndRecorderTab
                .tabItem {
                    Label("截图与录屏", systemImage: "camera.viewfinder")
                }

            clipboardAndArchiveTab
                .tabItem {
                    Label("剪贴板与归档", systemImage: "doc.on.clipboard")
                }

            permissionsAndUpdatesTab
                .tabItem {
                    Label("权限与更新", systemImage: "arrow.triangle.2.circlepath")
                }
        }
        .frame(width: 680, height: 520)
        .task {
            permissions.refreshStatuses()
            await permissions.probeScreenCaptureLive()
        }
    }

    private var generalAndModulesTab: some View {
        Form {
            Section("启动与保存路径") {
                Toggle("登录 macOS 时自动启动 Prism", isOn: $settings.launchAtLogin)
                HStack {
                    Text("截图与录屏默认目录")
                    Spacer()
                    Text(settings.saveDirectoryURL.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button("打开") {
                        try? FileManager.default.createDirectory(at: settings.saveDirectoryURL, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(settings.saveDirectoryURL)
                    }
                    .controlSize(.small)
                }
            }

            Section("八大原生模块独立启停（关闭即彻底释放后台监听与内存）") {
                Toggle("1. 截图、贴图、拼接、离线翻译与 OCR", isOn: $settings.isCaptureEnabled)
                Toggle("2. 高清录屏、单窗口/单应用内录与按键回显", isOn: $settings.isRecorderEnabled)
                Toggle("3. 剪贴板历史库与短语模板（本地 AES-256 加密）", isOn: $settings.isClipboardEnabled)
                Toggle("4. 解压缩与加密 ZIP 打包（防路径穿越/炸弹）", isOn: $settings.isArchiveEnabled)
                Toggle("5. 极速 HDR 看图、A/B 对比与批量格式转换", isOn: $settings.isImageViewerEnabled)
                Toggle("6. 鼠标滚轮增强（独立 CGEventTap · 按应用调速）", isOn: $settings.isMouseScrollEnabled)
                Toggle("7. 原生 PDF 阅读、解密、白边裁切与双层 OCR", isOn: $settings.isPDFToolkitEnabled)
                Toggle("8. 屏幕使用时间、每日限额与专注番茄钟", isOn: $settings.isWellnessEnabled)
            }
        }
        .formStyle(.grouped)
    }

    private var shortcutsTab: some View {
        Form {
            Section("双击修饰键唤起截图") {
                Picker("快捷双击修饰键", selection: $settings.doubleTapModifier) {
                    ForEach(PrismSettings.DoubleTapModifier.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
            }

            Section {
                ForEach(GlobalHotKeyCenter.Action.allCases) { action in
                    HStack {
                        Text(action.title)
                        Spacer()
                        ShortcutRecorderButton(action: action)
                    }
                }
            } header: {
                HStack {
                    Text("全局快捷键录制（自动冲突检测）")
                    Spacer()
                    Button("恢复全部默认") {
                        GlobalHotKeyCenter.shared.resetAllBindings()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var captureAndRecorderTab: some View {
        Form {
            Section("1Capture 风格截图偏好") {
                Picker("选区默认工具", selection: $settings.defaultCaptureTool) {
                    ForEach(CaptureInlineTool.allCases) { tool in
                        Text(tool.rawValue).tag(tool)
                    }
                }
                Picker("截图翻译目标语言", selection: $settings.translationTargetLanguage) {
                    ForEach(TranslationTargetLanguage.allCases) { lang in
                        Text(lang.label).tag(lang)
                    }
                }
                Toggle("选区时显示 5x 像素放大镜、坐标与色值 (C 键切换格式)", isOn: $settings.showCaptureMagnifierLoupe)
                Toggle("截图完成后左下角弹出可拖拽快速预览悬浮卡", isOn: $settings.showCaptureQuickAccessOverlay)
                Toggle("保留最近 50 张截图到本地 7 天防误丢画廊", isOn: $settings.keepCaptureHistoryGallery)
                Toggle("重启软件后自动恢复未关闭的置顶贴图会话", isOn: $settings.restorePinnedImagesOnLaunch)
                Toggle("纯净桌面截图模式（自动隐藏桌面图标与杂项窗口，仅保留目标窗口与壁纸）", isOn: $settings.captureCleanDesktopMode)
                Toggle("截图快门提示音", isOn: $settings.playCaptureShutterSound)
                Toggle("导出时默认附加 1px 描边", isOn: $settings.screenshotOnePixelBorder)
                TextField("截图文件名前缀", text: $settings.customScreenshotFilePrefix)
            }

            Section("防崩溃高清录屏偏好") {
                Picker("视频编码", selection: $settings.recorderCodec) {
                    ForEach(PrismSettings.RecorderVideoCodec.allCases) { codec in
                        Text(codec.rawValue).tag(codec)
                    }
                }
                Picker("录制帧率", selection: $settings.recorderFPS) {
                    Text("30 FPS").tag(30)
                    Text("60 FPS").tag(60)
                    Text("120 FPS (ProMotion)").tag(120)
                }
                Picker("无人值守自动停止上限", selection: $settings.recorderAutoStopMinutes) {
                    Text("不限制时长").tag(0)
                    Text("30 分钟自动停止").tag(30)
                    Text("60 分钟自动停止").tag(60)
                    Text("120 分钟自动停止").tag(120)
                }
                Toggle("免驱动系统内录音频", isOn: $settings.recordSystemAudio)
                Toggle("同步录制麦克风与实时电平表", isOn: $settings.recordMicrophone)
                Toggle("点击自动平滑缩放 (Auto-Zoom)", isOn: $settings.enableAutoZoomOnRecordingClick)
            }
        }
        .formStyle(.grouped)
    }

    @State private var backupStatusMessage: String?

    private var clipboardAndArchiveTab: some View {
        Form {
            Section("剪贴板加密、内联短语与保留策略") {
                Toggle("使用 AES-256-GCM 加密文本、图片与富文本落盘数据", isOn: $settings.clipboardLocalEncryptionEnabled)
                Toggle("开启全局 ;关键字 内联短语自动展开（在任意输入框键入 ;keyword 自动替换）", isOn: $settings.clipboardInlineSnippetExpansionEnabled)
                    .onChange(of: settings.clipboardInlineSnippetExpansionEnabled) { _, _ in
                        ClipboardService.shared.syncRunningState()
                    }
                Stepper("历史保留天数：\(settings.clipboardRetentionDays) 天", value: $settings.clipboardRetentionDays, in: 1...365)
                Stepper("最大保留条数：\(settings.clipboardMaxItems) 条", value: $settings.clipboardMaxItems, in: 50...5000, step: 50)
                HStack {
                    Text("系统粘贴免弹窗授权")
                    Spacer()
                    Button("打开系统粘贴隐私设置") {
                        permissions.openPasteboardSettings()
                    }
                    .controlSize(.small)
                }
            }

            Section("解压缩与清净打包") {
                Picker("Finder 双击压缩包行为", selection: $settings.archiveDoubleClickAction) {
                    ForEach(PrismSettings.ArchiveDoubleClickAction.allCases, id: \.rawValue) { act in
                        Text(act.title).tag(act)
                    }
                }
                Toggle("打包时自动剔除 .DS_Store 与 __MACOSX 隐藏元数据", isOn: $settings.stripMacMetadataOnCompress)
            }

            Section("加密配置备份与跨 Mac 迁移 (.prismbackup)") {
                HStack {
                    Button("导出加密配置备份...") {
                        backupStatusMessage = PrismBackupService.runInteractiveExport()
                    }
                    Button("从备份恢复配置...") {
                        backupStatusMessage = PrismBackupService.runInteractiveImport()
                    }
                    Spacer()
                }
                if let backupStatusMessage {
                    Text(backupStatusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var permissionsAndUpdatesTab: some View {
        Form {
            Section("GitHub Releases 自动检查与无感覆盖安装") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Prism v\(updater.currentVersion) (Build \(updater.currentBuildNumber))")
                            .font(.headline)
                        Text("支持 SHA-256 校验、独立守护脚本原子替换 .app 覆盖安装并自动重启")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("仅检查") {
                        Task { await updater.checkForUpdates(userInitiated: true, installImmediatelyIfFound: false) }
                    }
                    Button("检查并自动覆盖更新") {
                        Task { await updater.checkForUpdates(userInitiated: true, installImmediatelyIfFound: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                Toggle("启动及每 6 小时后台自动检查新版本", isOn: Bindable(updater).autoCheckEnabled)
                Toggle("发现新版本时自动下载、校验并覆盖安装重启（录屏中自动延后）", isOn: Bindable(updater).autoInstallEnabled)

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
                case .upToDate(let v):
                    Label("当前已是最新版本 (v\(v))", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .updateAvailable(let release):
                    HStack {
                        Text("发现新版本 \(release.tagName)")
                            .font(.subheadline.bold())
                            .foregroundStyle(.blue)
                        Spacer()
                        Button("一键覆盖更新并重启") {
                            Task { await updater.installUpdateAndRelaunch(for: release) }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("仅下载 DMG") {
                            Task { await updater.downloadAndMountDMG(for: release) }
                        }
                    }
                case .downloading(let progress, let release):
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: progress)
                        Text("正在下载 Prism-\(release.tagName).dmg (\(Int(progress * 100))%)...")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                case .verifying(let release):
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在校验 Prism \(release.tagName) SHA-256 完整性摘要...")
                            .font(.caption)
                    }
                case .installing(let release):
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在启动独立守护进程原子覆盖安装 Prism \(release.tagName)，即将自动重启...")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.blue)
                    }
                case .downloaded(let localDMG, let release):
                    HStack {
                        Label("安装包 \(release.tagName) 已就绪", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Spacer()
                        Button("立即覆盖安装并重启") {
                            Task { await updater.installUpdateAndRelaunch(localDMG: localDMG, for: release) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                case .failed(let msg):
                    Label(msg, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("系统权限快检与排障") {
                permissionStatusRow("屏幕录制与系统音频", granted: permissions.hasScreenCapture) {
                    permissions.requestScreenCaptureExplicitly()
                }
                permissionStatusRow("辅助功能（滚轮与自动粘贴）", granted: permissions.hasAccessibility) {
                    _ = permissions.requestAccessibilityIfNeeded(prompt: true)
                }
                permissionStatusRow("输入监控（按键回显与内联短语）", granted: permissions.hasInputMonitoring) {
                    if !permissions.requestInputMonitoringIfNeeded(prompt: true) {
                        permissions.openSystemSettingsPane("Privacy_ListenEvent")
                    }
                }
                permissionStatusRow("麦克风", granted: permissions.hasMicrophone) {
                    Task { _ = await permissions.requestMicrophoneIfNeeded() }
                }
                permissionStatusRow("摄像头", granted: permissions.hasCamera) {
                    Task { _ = await permissions.requestCameraIfNeeded() }
                }
                permissionStatusRow("系统通知", granted: permissions.hasNotifications) {
                    Task { _ = await permissions.requestNotificationsExplicitly() }
                }

                HStack {
                    Button("重启 Prism 生效") {
                        permissions.relaunchSelf()
                    }
                    Button("重置旧签名授权缓存并重启") {
                        permissions.resetStaleTCCAndRelaunch()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func permissionStatusRow(_ title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Label(title, systemImage: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Spacer()
            if granted {
                Text("已授权")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button("去授权", action: action)
                    .controlSize(.small)
            }
        }
    }
}
