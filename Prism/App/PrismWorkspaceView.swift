import AppKit
import SwiftUI

public enum PrismWorkspaceSection: String, CaseIterable, Identifiable, Sendable {
    case wellness = "屏幕时间与护眼"
    case clipboard = "剪贴板历史库"
    case archive = "解压缩与打包"
    case imageViewer = "极速 HDR 看图"
    case pdfToolkit = "PDF 阅读与工具"
    case captureAndRecord = "截图与高清录屏"
    case takeover = "文件关联引导接管"
    case settings = "模块开关与偏好"

    public var id: String { rawValue }

    public var icon: String {
        switch self {
        case .wellness: return "hourglass.badge.eye"
        case .clipboard: return "doc.on.clipboard"
        case .archive: return "doc.zipper"
        case .imageViewer: return "photo.on.rectangle.angled"
        case .pdfToolkit: return "doc.richtext"
        case .captureAndRecord: return "camera.viewfinder"
        case .takeover: return "checkmark.seal"
        case .settings: return "switch.2"
        }
    }
}

/// Unified native macOS 26 `NavigationSplitView` main workspace window hosting all 7 modules,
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

                    HStack(spacing: 18) {
                        Picker("快捷双击唤起", selection: $settings.doubleTapModifier) {
                            ForEach(PrismSettings.DoubleTapModifier.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .frame(width: 240)

                        Toggle("截图默认附加 1px 精致描边", isOn: $settings.screenshotOnePixelBorder)
                    }
                    .font(.subheadline)

                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            Button {
                                ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
                            } label: {
                                Label("全能框选 (标注/长截图/录屏/抠图)", systemImage: "crop")
                            }
                            .buttonStyle(.glassProminent)

                            Button {
                                ScreenshotCoordinator.shared.startCapture(mode: .interactiveOCR)
                            } label: {
                                Label("框选离线 OCR (⌥O)", systemImage: "text.viewfinder")
                            }
                            .buttonStyle(.glass)

                            Button {
                                PinnedImageManager.shared.pinCurrentClipboardImage()
                            } label: {
                                Label("剪贴板图片贴图", systemImage: "pin.fill")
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

                    HStack(spacing: 18) {
                        Picker("导出格式", selection: Bindable(recorder).selectedFormat) {
                            ForEach(ScreenRecorderEngine.OutputFormat.allCases, id: \.rawValue) { fmt in
                                Text(fmt.rawValue).tag(fmt)
                            }
                        }
                        .frame(width: 210)

                        Picker("录制帧率", selection: $settings.recorderFPS) {
                            Text("30 FPS").tag(30)
                            Text("60 FPS").tag(60)
                            Text("120 FPS (ProMotion)").tag(120)
                        }
                        .frame(width: 200)

                        Picker("录制前倒计时", selection: $settings.recorderCountdownSeconds) {
                            Text("无倒计时").tag(0)
                            Text("3 秒倒计时").tag(3)
                            Text("5 秒倒计时").tag(5)
                        }
                        .frame(width: 190)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("七大原生模块独立启停开关（关闭即彻底卸载对应后台监听与内存）")
                    .font(.headline)

                VStack(spacing: 10) {
                    moduleSwitchRow("1. 截图、置顶贴图、标注与离线 OCR", subtitle: "快捷键 ⌥A / ⌥W / ⌥O", isOn: $settings.isCaptureEnabled)
                    moduleSwitchRow("2. 高清录屏、系统内录与按键回显", subtitle: "快捷键 ⌥R", isOn: $settings.isRecorderEnabled)
                    moduleSwitchRow("3. 剪贴板历史中心（自动过滤密码）", subtitle: "快捷键 ⌥V · 关闭后停止剪贴板定时器", isOn: $settings.isClipboardEnabled)
                    moduleSwitchRow("4. 原生解压缩与清净归档器", subtitle: "支持 ZIP / 7Z / RAR / TAR / AAR", isOn: $settings.isArchiveEnabled)
                    moduleSwitchRow("5. 极速 EDR / HDR 看图与实况文本", subtitle: "支持双击图片极速打开", isOn: $settings.isImageViewerEnabled)
                    moduleSwitchRow("6. 原生 PDFKit 阅读批注与工具箱", subtitle: "合并 / 拆分 / 离线压缩 / 加密 / OCR", isOn: $settings.isPDFToolkitEnabled)
                    moduleSwitchRow("7. 屏幕使用时间统计与护眼休息遮罩", subtitle: "快捷键 ⌥B · 关闭后停止活跃统计计时", isOn: $settings.isWellnessEnabled)
                }
                .padding(16)
                .prismGlassCard(cornerRadius: 18)

                VStack(alignment: .leading, spacing: 12) {
                    Text("解压缩与打包偏好")
                        .font(.headline)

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
