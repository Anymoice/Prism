import Foundation
import Observation
import ServiceManagement

/// Central user configuration & modular feature switchboard for Prism.
/// Disabling any module immediately notifies its service to release timers and memory.
@MainActor
@Observable
public final class PrismSettings {
    public static let shared = PrismSettings()

    private let defaults = UserDefaults.standard

    // MARK: - System Launch at Login (SMAppService)

    public var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
            applyLaunchAtLogin(launchAtLogin)
        }
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Non-fatal in dev/ad-hoc environments without Login Items approval
        }
    }

    // MARK: - 7 Modular Feature Switches

    public var isCaptureEnabled: Bool {
        didSet { defaults.set(isCaptureEnabled, forKey: Keys.captureEnabled); onModuleToggle?() }
    }
    public var isRecorderEnabled: Bool {
        didSet { defaults.set(isRecorderEnabled, forKey: Keys.recorderEnabled); onModuleToggle?() }
    }
    public var isClipboardEnabled: Bool {
        didSet { defaults.set(isClipboardEnabled, forKey: Keys.clipboardEnabled); onModuleToggle?() }
    }
    public var isArchiveEnabled: Bool {
        didSet { defaults.set(isArchiveEnabled, forKey: Keys.archiveEnabled); onModuleToggle?() }
    }
    public var isImageViewerEnabled: Bool {
        didSet { defaults.set(isImageViewerEnabled, forKey: Keys.imageViewerEnabled); onModuleToggle?() }
    }
    public var isPDFToolkitEnabled: Bool {
        didSet { defaults.set(isPDFToolkitEnabled, forKey: Keys.pdfToolkitEnabled); onModuleToggle?() }
    }
    public var isWellnessEnabled: Bool {
        didSet { defaults.set(isWellnessEnabled, forKey: Keys.wellnessEnabled); onModuleToggle?() }
    }
    public var isMouseScrollEnabled: Bool {
        didSet { defaults.set(isMouseScrollEnabled, forKey: Keys.mouseScrollEnabled); onModuleToggle?() }
    }

    // MARK: - Mouse Wheel Enhancer Preferences (Mos-Style Independent CGEventTap)

    public struct MouseScrollAppProfile: Codable, Identifiable, Equatable, Sendable {
        public var id: String { bundleID }
        public var bundleID: String
        public var appName: String
        public var isExcluded: Bool
        public var speedMultiplier: Double
        public var smoothOverride: Bool?

        public init(
            bundleID: String,
            appName: String,
            isExcluded: Bool = false,
            speedMultiplier: Double = 1.0,
            smoothOverride: Bool? = nil
        ) {
            self.bundleID = bundleID
            self.appName = appName
            self.isExcluded = isExcluded
            self.speedMultiplier = speedMultiplier
            self.smoothOverride = smoothOverride
        }
    }

    public enum MouseSideButtonMode: String, CaseIterable, Identifiable, Codable, Sendable {
        case passthrough = "系统默认（不改写）"
        case browserBackForward = "后退 / 前进 (⌘[ / ⌘])"
        case prismCaptureAndClipboard = "侧键4截图 / 侧键5剪贴板"

        public var id: String { rawValue }
    }

    public var mouseScrollReverseVertical: Bool {
        didSet { defaults.set(mouseScrollReverseVertical, forKey: Keys.mouseReverseVertical) }
    }
    public var mouseScrollReverseHorizontal: Bool {
        didSet { defaults.set(mouseScrollReverseHorizontal, forKey: Keys.mouseReverseHorizontal) }
    }
    public var mouseScrollSmoothEnabled: Bool {
        didSet { defaults.set(mouseScrollSmoothEnabled, forKey: Keys.mouseSmoothEnabled) }
    }
    public var mouseScrollStepSize: Double {
        didSet { defaults.set(mouseScrollStepSize, forKey: Keys.mouseStepSize) }
    }
    public var mouseScrollSpeed: Double {
        didSet { defaults.set(mouseScrollSpeed, forKey: Keys.mouseSpeed) }
    }
    public var mouseScrollInertiaDuration: Double {
        didSet { defaults.set(mouseScrollInertiaDuration, forKey: Keys.mouseInertiaDuration) }
    }
    public var mouseScrollExcludedBundleIDs: [String] {
        didSet { defaults.set(mouseScrollExcludedBundleIDs, forKey: Keys.mouseExcludedBundleIDs) }
    }
    public var mouseScrollShiftHorizontalEnabled: Bool {
        didSet { defaults.set(mouseScrollShiftHorizontalEnabled, forKey: Keys.mouseShiftHorizontal) }
    }
    public var mouseScrollOptionFlywheelEnabled: Bool {
        didSet { defaults.set(mouseScrollOptionFlywheelEnabled, forKey: Keys.mouseOptionFlywheel) }
    }
    public var mouseScrollSideButtonMode: MouseSideButtonMode {
        didSet { defaults.set(mouseScrollSideButtonMode.rawValue, forKey: Keys.mouseSideButtonMode) }
    }
    public struct MouseHIDDeviceProfile: Codable, Identifiable, Equatable, Sendable {
        public var id: String { deviceKey }
        public var deviceKey: String // "vendorID:productID"
        public var productName: String
        public var reverseVertical: Bool
        public var speedMultiplier: Double

        public init(
            deviceKey: String,
            productName: String,
            reverseVertical: Bool = true,
            speedMultiplier: Double = 1.0
        ) {
            self.deviceKey = deviceKey
            self.productName = productName
            self.reverseVertical = reverseVertical
            self.speedMultiplier = speedMultiplier
        }
    }

    public var mouseScrollAppProfiles: [MouseScrollAppProfile] {
        didSet {
            if let data = try? JSONEncoder().encode(mouseScrollAppProfiles) {
                defaults.set(data, forKey: Keys.mouseAppProfiles)
            }
        }
    }
    public var mouseDeviceProfiles: [MouseHIDDeviceProfile] {
        didSet {
            if let data = try? JSONEncoder().encode(mouseDeviceProfiles) {
                defaults.set(data, forKey: Keys.mouseDeviceProfiles)
            }
        }
    }
    public var mouseMiddleClickDragScrollEnabled: Bool {
        didSet { defaults.set(mouseMiddleClickDragScrollEnabled, forKey: Keys.mouseMiddleDragScroll) }
    }

    // MARK: - Onboarding & File Takeover

    public var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.completedOnboarding) }
    }
    public var archiveDoubleClickAction: ArchiveDoubleClickAction {
        didSet { defaults.set(archiveDoubleClickAction.rawValue, forKey: Keys.archiveAction) }
    }
    public var stripMacMetadataOnCompress: Bool {
        didSet { defaults.set(stripMacMetadataOnCompress, forKey: Keys.stripMacMetadata) }
    }

    // MARK: - Clipboard Preferences

    public var clipboardRetentionDays: Int {
        didSet { defaults.set(clipboardRetentionDays, forKey: Keys.clipboardRetentionDays) }
    }
    public var clipboardMaxItems: Int {
        didSet { defaults.set(clipboardMaxItems, forKey: Keys.clipboardMaxItems) }
    }
    public var clipboardLocalEncryptionEnabled: Bool {
        didSet { defaults.set(clipboardLocalEncryptionEnabled, forKey: Keys.clipboardLocalEncryption) }
    }
    public var ignoredClipboardBundleIDs: [String] {
        didSet { defaults.set(ignoredClipboardBundleIDs, forKey: Keys.ignoredBundleIDs) }
    }

    // MARK: - Recorder Preferences

    public enum RecorderVideoCodec: String, CaseIterable, Identifiable, Sendable {
        case hevc = "HEVC (H.265)"
        case h264 = "H.264 (高兼容)"

        public var id: String { rawValue }
    }

    public var recorderCodec: RecorderVideoCodec {
        didSet { defaults.set(recorderCodec.rawValue, forKey: Keys.recorderCodec) }
    }
    public var recorderFPS: Int {
        didSet { defaults.set(recorderFPS, forKey: Keys.recorderFPS) }
    }
    public var recordSystemAudio: Bool {
        didSet { defaults.set(recordSystemAudio, forKey: Keys.recordSystemAudio) }
    }
    public var recordMicrophone: Bool {
        didSet { defaults.set(recordMicrophone, forKey: Keys.recordMicrophone) }
    }
    public var showKeystrokeHUDDuringRecording: Bool {
        didSet { defaults.set(showKeystrokeHUDDuringRecording, forKey: Keys.showKeystrokeHUD) }
    }
    public var recorderCountdownSeconds: Int {
        didSet { defaults.set(recorderCountdownSeconds, forKey: Keys.recorderCountdown) }
    }
    public var showMouseClickEffects: Bool {
        didSet { defaults.set(showMouseClickEffects, forKey: Keys.showClickEffects) }
    }
    public var showCursorHaloDuringRecording: Bool {
        didSet { defaults.set(showCursorHaloDuringRecording, forKey: Keys.showCursorHalo) }
    }
    public var enableAutoZoomOnRecordingClick: Bool {
        didSet { defaults.set(enableAutoZoomOnRecordingClick, forKey: Keys.autoZoomOnClick) }
    }
    public var autoZoomScale: Double {
        didSet { defaults.set(autoZoomScale, forKey: Keys.autoZoomScale) }
    }
    public var liveDrawingLaserMode: Bool {
        didSet { defaults.set(liveDrawingLaserMode, forKey: Keys.liveLaserMode) }
    }
    public var pdfSmartDarkMode: Bool {
        didSet { defaults.set(pdfSmartDarkMode, forKey: Keys.pdfSmartDarkMode) }
    }

    // MARK: - 1Capture Unified Capture Preferences

    public enum DoubleTapModifier: String, CaseIterable, Identifiable, Sendable {
        case disabled = "off"
        case option = "option"
        case command = "command"
        case control = "control"

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .disabled: return "关闭"
            case .option: return "双击 Option (⌥)"
            case .command: return "双击 Command (⌘)"
            case .control: return "双击 Control (⌃)"
            }
        }
    }

    public var doubleTapModifier: DoubleTapModifier {
        didSet { defaults.set(doubleTapModifier.rawValue, forKey: Keys.doubleTapModifier); onModuleToggle?() }
    }
    public var screenshotOnePixelBorder: Bool {
        didSet { defaults.set(screenshotOnePixelBorder, forKey: Keys.onePixelBorder) }
    }
    public var defaultWatermarkText: String {
        didSet { defaults.set(defaultWatermarkText, forKey: Keys.watermarkText) }
    }
    public var defaultCaptureTool: CaptureInlineTool {
        didSet { defaults.set(defaultCaptureTool.rawValue, forKey: Keys.defaultCaptureTool) }
    }
    public var showCaptureMagnifierLoupe: Bool {
        didSet { defaults.set(showCaptureMagnifierLoupe, forKey: Keys.showCaptureMagnifier) }
    }
    public var playCaptureShutterSound: Bool {
        didSet { defaults.set(playCaptureShutterSound, forKey: Keys.playShutterSound) }
    }
    public var customScreenshotFilePrefix: String {
        didSet { defaults.set(customScreenshotFilePrefix, forKey: Keys.screenshotFilePrefix) }
    }
    public var translationTargetLanguage: TranslationTargetLanguage {
        didSet { defaults.set(translationTargetLanguage.rawValue, forKey: Keys.translationTargetLang) }
    }
    public var captureCleanDesktopMode: Bool {
        didSet { defaults.set(captureCleanDesktopMode, forKey: Keys.captureCleanDesktopMode) }
    }
    public var showCaptureQuickAccessOverlay: Bool {
        didSet { defaults.set(showCaptureQuickAccessOverlay, forKey: Keys.captureQuickAccessOverlay) }
    }
    public var keepCaptureHistoryGallery: Bool {
        didSet { defaults.set(keepCaptureHistoryGallery, forKey: Keys.captureHistoryGallery) }
    }
    public var restorePinnedImagesOnLaunch: Bool {
        didSet { defaults.set(restorePinnedImagesOnLaunch, forKey: Keys.restorePinnedSessions) }
    }
    public var recorderAutoStopMinutes: Int {
        didSet { defaults.set(recorderAutoStopMinutes, forKey: Keys.recorderAutoStopMins) }
    }
    public var clipboardInlineSnippetExpansionEnabled: Bool {
        didSet { defaults.set(clipboardInlineSnippetExpansionEnabled, forKey: Keys.clipboardInlineSnippets); onModuleToggle?() }
    }
    public var wellnessTrackWindowDomainDetail: Bool {
        didSet { defaults.set(wellnessTrackWindowDomainDetail, forKey: Keys.wellnessTrackDomains) }
    }

    // MARK: - Wellness & Break Reminder Preferences

    public var microBreakIntervalMinutes: Int {
        didSet { defaults.set(microBreakIntervalMinutes, forKey: Keys.microBreakInterval) }
    }
    public var microBreakDurationSeconds: Int {
        didSet { defaults.set(microBreakDurationSeconds, forKey: Keys.microBreakDuration) }
    }
    public var macroBreakIntervalMinutes: Int {
        didSet { defaults.set(macroBreakIntervalMinutes, forKey: Keys.macroBreakInterval) }
    }
    public var macroBreakDurationMinutes: Int {
        didSet { defaults.set(macroBreakDurationMinutes, forKey: Keys.macroBreakDuration) }
    }
    public var strictBreakMode: Bool {
        didSet { defaults.set(strictBreakMode, forKey: Keys.strictBreakMode) }
    }
    public var autoDeferBreaksDuringMeetings: Bool {
        didSet { defaults.set(autoDeferBreaksDuringMeetings, forKey: Keys.autoDeferMeetings) }
    }
    public var appDailyLimitMinutes: [String: Int] {
        didSet {
            if let data = try? JSONEncoder().encode(appDailyLimitMinutes) {
                defaults.set(data, forKey: Keys.appDailyLimits)
            }
        }
    }
    public var idleThresholdSeconds: Int {
        didSet { defaults.set(idleThresholdSeconds, forKey: Keys.idleThreshold) }
    }
    public var pomodoroDurationMinutes: Int {
        didSet { defaults.set(pomodoroDurationMinutes, forKey: Keys.pomodoroDuration) }
    }

    public var saveDirectoryURL: URL {
        didSet { defaults.set(saveDirectoryURL.path, forKey: Keys.saveDirectory) }
    }

    public var onModuleToggle: (() -> Void)?

    public enum ArchiveDoubleClickAction: String, CaseIterable, Sendable {
        case previewBrowser = "preview"
        case smartExtract = "extract"

        public var title: String {
            switch self {
            case .previewBrowser: return "打开免解压目录预览器"
            case .smartExtract: return "直接智能防散落解压到同目录"
            }
        }
    }

    private enum Keys {
        static let launchAtLogin = "prism.general.launchAtLogin"
        static let captureEnabled = "prism.module.capture"
        static let recorderEnabled = "prism.module.recorder"
        static let clipboardEnabled = "prism.module.clipboard"
        static let archiveEnabled = "prism.module.archive"
        static let imageViewerEnabled = "prism.module.imageViewer"
        static let pdfToolkitEnabled = "prism.module.pdfToolkit"
        static let wellnessEnabled = "prism.module.wellness"
        static let mouseScrollEnabled = "prism.module.mouseScroll"
        static let mouseReverseVertical = "prism.mouseScroll.reverseVertical"
        static let mouseReverseHorizontal = "prism.mouseScroll.reverseHorizontal"
        static let mouseSmoothEnabled = "prism.mouseScroll.smoothEnabled"
        static let mouseStepSize = "prism.mouseScroll.stepSize"
        static let mouseSpeed = "prism.mouseScroll.speed"
        static let mouseInertiaDuration = "prism.mouseScroll.inertiaDuration"
        static let mouseExcludedBundleIDs = "prism.mouseScroll.excludedBundleIDs"
        static let mouseShiftHorizontal = "prism.mouseScroll.shiftHorizontal"
        static let mouseOptionFlywheel = "prism.mouseScroll.optionFlywheel"
        static let mouseSideButtonMode = "prism.mouseScroll.sideButtonMode"
        static let mouseAppProfiles = "prism.mouseScroll.appProfiles"
        static let mouseDeviceProfiles = "prism.mouseScroll.deviceProfiles"
        static let mouseMiddleDragScroll = "prism.mouseScroll.middleDragScroll"
        static let completedOnboarding = "prism.onboarding.completed"
        static let archiveAction = "prism.archive.doubleClickAction"
        static let stripMacMetadata = "prism.archive.stripMacMetadata"
        static let clipboardRetentionDays = "prism.clipboard.retentionDays"
        static let clipboardMaxItems = "prism.clipboard.maxItems"
        static let clipboardLocalEncryption = "prism.clipboard.localEncryption"
        static let clipboardInlineSnippets = "prism.clipboard.inlineSnippets"
        static let ignoredBundleIDs = "prism.clipboard.ignoredBundleIDs"
        static let recorderCodec = "prism.recorder.codec"
        static let recorderFPS = "prism.recorder.fps"
        static let recordSystemAudio = "prism.recorder.systemAudio"
        static let recordMicrophone = "prism.recorder.microphone"
        static let showKeystrokeHUD = "prism.recorder.keystrokeHUD"
        static let recorderCountdown = "prism.recorder.countdown"
        static let showClickEffects = "prism.recorder.clickEffects"
        static let showCursorHalo = "prism.recorder.cursorHalo"
        static let autoZoomOnClick = "prism.recorder.autoZoomOnClick"
        static let autoZoomScale = "prism.recorder.autoZoomScale"
        static let liveLaserMode = "prism.recorder.liveLaserMode"
        static let recorderAutoStopMins = "prism.recorder.autoStopMins"
        static let pdfSmartDarkMode = "prism.pdf.smartDarkMode"
        static let doubleTapModifier = "prism.capture.doubleTapModifier"
        static let onePixelBorder = "prism.capture.onePixelBorder"
        static let watermarkText = "prism.capture.watermarkText"
        static let defaultCaptureTool = "prism.capture.defaultTool"
        static let showCaptureMagnifier = "prism.capture.showMagnifier"
        static let playShutterSound = "prism.capture.playShutterSound"
        static let screenshotFilePrefix = "prism.capture.filePrefix"
        static let translationTargetLang = "prism.capture.translationTargetLang"
        static let captureCleanDesktopMode = "prism.capture.cleanDesktopMode"
        static let captureQuickAccessOverlay = "prism.capture.quickAccessOverlay"
        static let captureHistoryGallery = "prism.capture.historyGallery"
        static let restorePinnedSessions = "prism.capture.restorePinnedSessions"
        static let microBreakInterval = "prism.wellness.microInterval"
        static let microBreakDuration = "prism.wellness.microDuration"
        static let macroBreakInterval = "prism.wellness.macroInterval"
        static let macroBreakDuration = "prism.wellness.macroDuration"
        static let strictBreakMode = "prism.wellness.strictMode"
        static let autoDeferMeetings = "prism.wellness.autoDeferMeetings"
        static let appDailyLimits = "prism.wellness.appDailyLimits"
        static let idleThreshold = "prism.wellness.idleThreshold"
        static let pomodoroDuration = "prism.wellness.pomodoroDuration"
        static let wellnessTrackDomains = "prism.wellness.trackDomains"
        static let saveDirectory = "prism.general.saveDirectory"
    }

    private init() {
        defaults.register(defaults: [
            Keys.launchAtLogin: false,
            Keys.captureEnabled: true,
            Keys.recorderEnabled: true,
            Keys.clipboardEnabled: true,
            Keys.archiveEnabled: true,
            Keys.imageViewerEnabled: true,
            Keys.pdfToolkitEnabled: true,
            Keys.wellnessEnabled: true,
            Keys.mouseScrollEnabled: false,
            Keys.mouseReverseVertical: true,
            Keys.mouseReverseHorizontal: false,
            Keys.mouseSmoothEnabled: true,
            Keys.mouseStepSize: 36.0,
            Keys.mouseSpeed: 1.0,
            Keys.mouseInertiaDuration: 0.28,
            Keys.mouseExcludedBundleIDs: [],
            Keys.mouseShiftHorizontal: true,
            Keys.mouseOptionFlywheel: true,
            Keys.mouseSideButtonMode: MouseSideButtonMode.passthrough.rawValue,
            Keys.mouseMiddleDragScroll: true,
            Keys.completedOnboarding: false,
            Keys.archiveAction: ArchiveDoubleClickAction.previewBrowser.rawValue,
            Keys.stripMacMetadata: true,
            Keys.clipboardRetentionDays: 30,
            Keys.clipboardMaxItems: 500,
            Keys.clipboardLocalEncryption: true,
            Keys.clipboardInlineSnippets: false,
            Keys.ignoredBundleIDs: [
                "com.apple.Passwords",
                "com.apple.keychainaccess",
                "com.1password.1password",
                "com.bitwarden.desktop"
            ],
            Keys.recorderCodec: RecorderVideoCodec.hevc.rawValue,
            Keys.recorderFPS: 60,
            Keys.recordSystemAudio: true,
            Keys.recordMicrophone: false,
            Keys.showKeystrokeHUD: true,
            Keys.recorderCountdown: 3,
            Keys.showClickEffects: true,
            Keys.showCursorHalo: false,
            Keys.autoZoomOnClick: true,
            Keys.autoZoomScale: 1.65,
            Keys.liveLaserMode: false,
            Keys.recorderAutoStopMins: 0,
            Keys.pdfSmartDarkMode: false,
            Keys.doubleTapModifier: DoubleTapModifier.option.rawValue,
            Keys.onePixelBorder: false,
            Keys.watermarkText: "Captured with Prism",
            Keys.defaultCaptureTool: CaptureInlineTool.select.rawValue,
            Keys.showCaptureMagnifier: true,
            Keys.playShutterSound: true,
            Keys.screenshotFilePrefix: "Prism",
            Keys.translationTargetLang: TranslationTargetLanguage.zhCN.rawValue,
            Keys.captureCleanDesktopMode: false,
            Keys.captureQuickAccessOverlay: true,
            Keys.captureHistoryGallery: true,
            Keys.restorePinnedSessions: true,
            Keys.microBreakInterval: 20,
            Keys.microBreakDuration: 20,
            Keys.macroBreakInterval: 45,
            Keys.macroBreakDuration: 5,
            Keys.strictBreakMode: false,
            Keys.autoDeferMeetings: true,
            Keys.idleThreshold: 180,
            Keys.pomodoroDuration: 25,
            Keys.wellnessTrackDomains: false
        ])

        self.launchAtLogin = (SMAppService.mainApp.status == .enabled) || defaults.bool(forKey: Keys.launchAtLogin)
        self.isCaptureEnabled = defaults.bool(forKey: Keys.captureEnabled)
        self.isRecorderEnabled = defaults.bool(forKey: Keys.recorderEnabled)
        self.isClipboardEnabled = defaults.bool(forKey: Keys.clipboardEnabled)
        self.isArchiveEnabled = defaults.bool(forKey: Keys.archiveEnabled)
        self.isImageViewerEnabled = defaults.bool(forKey: Keys.imageViewerEnabled)
        self.isPDFToolkitEnabled = defaults.bool(forKey: Keys.pdfToolkitEnabled)
        self.isWellnessEnabled = defaults.bool(forKey: Keys.wellnessEnabled)
        self.isMouseScrollEnabled = defaults.bool(forKey: Keys.mouseScrollEnabled)
        self.mouseScrollReverseVertical = defaults.bool(forKey: Keys.mouseReverseVertical)
        self.mouseScrollReverseHorizontal = defaults.bool(forKey: Keys.mouseReverseHorizontal)
        self.mouseScrollSmoothEnabled = defaults.bool(forKey: Keys.mouseSmoothEnabled)
        self.mouseScrollStepSize = defaults.double(forKey: Keys.mouseStepSize)
        self.mouseScrollSpeed = defaults.double(forKey: Keys.mouseSpeed)
        self.mouseScrollInertiaDuration = defaults.double(forKey: Keys.mouseInertiaDuration)
        self.mouseScrollExcludedBundleIDs = defaults.stringArray(forKey: Keys.mouseExcludedBundleIDs) ?? []
        self.mouseScrollShiftHorizontalEnabled = defaults.bool(forKey: Keys.mouseShiftHorizontal)
        self.mouseScrollOptionFlywheelEnabled = defaults.bool(forKey: Keys.mouseOptionFlywheel)
        self.mouseScrollSideButtonMode = MouseSideButtonMode(
            rawValue: defaults.string(forKey: Keys.mouseSideButtonMode) ?? ""
        ) ?? .passthrough
        if let profileData = defaults.data(forKey: Keys.mouseAppProfiles),
           let decodedProfiles = try? JSONDecoder().decode([MouseScrollAppProfile].self, from: profileData) {
            self.mouseScrollAppProfiles = decodedProfiles
        } else {
            self.mouseScrollAppProfiles = []
        }
        if let devData = defaults.data(forKey: Keys.mouseDeviceProfiles),
           let decodedDevs = try? JSONDecoder().decode([MouseHIDDeviceProfile].self, from: devData) {
            self.mouseDeviceProfiles = decodedDevs
        } else {
            self.mouseDeviceProfiles = []
        }
        self.mouseMiddleClickDragScrollEnabled = defaults.bool(forKey: Keys.mouseMiddleDragScroll)
        self.hasCompletedOnboarding = defaults.bool(forKey: Keys.completedOnboarding)
        self.archiveDoubleClickAction = ArchiveDoubleClickAction(
            rawValue: defaults.string(forKey: Keys.archiveAction) ?? ""
        ) ?? .previewBrowser
        self.stripMacMetadataOnCompress = defaults.bool(forKey: Keys.stripMacMetadata)
        self.clipboardRetentionDays = defaults.integer(forKey: Keys.clipboardRetentionDays)
        self.clipboardMaxItems = defaults.integer(forKey: Keys.clipboardMaxItems)
        self.clipboardLocalEncryptionEnabled = defaults.bool(forKey: Keys.clipboardLocalEncryption)
        self.clipboardInlineSnippetExpansionEnabled = defaults.bool(forKey: Keys.clipboardInlineSnippets)
        self.ignoredClipboardBundleIDs = defaults.stringArray(forKey: Keys.ignoredBundleIDs) ?? []
        self.recorderCodec = RecorderVideoCodec(
            rawValue: defaults.string(forKey: Keys.recorderCodec) ?? ""
        ) ?? .hevc
        self.recorderFPS = defaults.integer(forKey: Keys.recorderFPS)
        self.recordSystemAudio = defaults.bool(forKey: Keys.recordSystemAudio)
        self.recordMicrophone = defaults.bool(forKey: Keys.recordMicrophone)
        self.showKeystrokeHUDDuringRecording = defaults.bool(forKey: Keys.showKeystrokeHUD)
        self.recorderCountdownSeconds = defaults.integer(forKey: Keys.recorderCountdown)
        self.showMouseClickEffects = defaults.bool(forKey: Keys.showClickEffects)
        self.showCursorHaloDuringRecording = defaults.bool(forKey: Keys.showCursorHalo)
        self.enableAutoZoomOnRecordingClick = defaults.bool(forKey: Keys.autoZoomOnClick)
        self.autoZoomScale = defaults.double(forKey: Keys.autoZoomScale)
        self.liveDrawingLaserMode = defaults.bool(forKey: Keys.liveLaserMode)
        self.recorderAutoStopMinutes = defaults.integer(forKey: Keys.recorderAutoStopMins)
        self.pdfSmartDarkMode = defaults.bool(forKey: Keys.pdfSmartDarkMode)
        self.doubleTapModifier = DoubleTapModifier(
            rawValue: defaults.string(forKey: Keys.doubleTapModifier) ?? ""
        ) ?? .option
        self.screenshotOnePixelBorder = defaults.bool(forKey: Keys.onePixelBorder)
        self.defaultWatermarkText = defaults.string(forKey: Keys.watermarkText) ?? "Captured with Prism"
        self.defaultCaptureTool = CaptureInlineTool(
            rawValue: defaults.string(forKey: Keys.defaultCaptureTool) ?? ""
        ) ?? .select
        self.showCaptureMagnifierLoupe = defaults.bool(forKey: Keys.showCaptureMagnifier)
        self.playCaptureShutterSound = defaults.bool(forKey: Keys.playShutterSound)
        self.customScreenshotFilePrefix = defaults.string(forKey: Keys.screenshotFilePrefix) ?? "Prism"
        self.translationTargetLanguage = TranslationTargetLanguage(
            rawValue: defaults.string(forKey: Keys.translationTargetLang) ?? ""
        ) ?? .zhCN
        self.captureCleanDesktopMode = defaults.bool(forKey: Keys.captureCleanDesktopMode)
        self.showCaptureQuickAccessOverlay = defaults.bool(forKey: Keys.captureQuickAccessOverlay)
        self.keepCaptureHistoryGallery = defaults.bool(forKey: Keys.captureHistoryGallery)
        self.restorePinnedImagesOnLaunch = defaults.bool(forKey: Keys.restorePinnedSessions)
        self.microBreakIntervalMinutes = defaults.integer(forKey: Keys.microBreakInterval)
        self.microBreakDurationSeconds = defaults.integer(forKey: Keys.microBreakDuration)
        self.macroBreakIntervalMinutes = defaults.integer(forKey: Keys.macroBreakInterval)
        self.macroBreakDurationMinutes = defaults.integer(forKey: Keys.macroBreakDuration)
        self.strictBreakMode = defaults.bool(forKey: Keys.strictBreakMode)
        self.autoDeferBreaksDuringMeetings = defaults.bool(forKey: Keys.autoDeferMeetings)
        if let limitData = defaults.data(forKey: Keys.appDailyLimits),
           let decoded = try? JSONDecoder().decode([String: Int].self, from: limitData) {
            self.appDailyLimitMinutes = decoded
        } else {
            self.appDailyLimitMinutes = [:]
        }
        self.idleThresholdSeconds = defaults.integer(forKey: Keys.idleThreshold)
        self.pomodoroDurationMinutes = max(defaults.integer(forKey: Keys.pomodoroDuration), 5)
        self.wellnessTrackWindowDomainDetail = defaults.bool(forKey: Keys.wellnessTrackDomains)

        if let savedPath = defaults.string(forKey: Keys.saveDirectory) {
            self.saveDirectoryURL = URL(fileURLWithPath: savedPath)
        } else {
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
            self.saveDirectoryURL = desktop.appendingPathComponent("Prism Captures", isDirectory: true)
        }
    }
}
