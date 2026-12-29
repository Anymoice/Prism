import AppKit
import Carbon
import CoreGraphics
import CryptoKit
import Foundation
import Observation
import SQLite3

public struct ClipboardEntry: Identifiable, Sendable, Equatable {
    public enum Kind: String, CaseIterable, Sendable {
        case text = "text"
        case image = "image"
        case file = "file"
        case link = "link"
        case color = "color"

        public var label: String {
            switch self {
            case .text: return "文本"
            case .image: return "图片"
            case .file: return "文件"
            case .link: return "链接"
            case .color: return "色值"
            }
        }

        public var icon: String {
            switch self {
            case .text: return "doc.text.fill"
            case .image: return "photo.fill"
            case .file: return "folder.fill"
            case .link: return "link"
            case .color: return "paintpalette.fill"
            }
        }
    }

    public let id: String
    public let kind: Kind
    public let textContent: String?
    public let rtfPath: String?
    public let ocrText: String?
    public let previewTitle: String
    public let mediaPath: String?
    public let contentHash: String
    public let sourceBundleID: String?
    public let sourceAppName: String?
    public var isPinned: Bool
    public let createdAt: Date

    public init(
        id: String,
        kind: Kind,
        textContent: String?,
        rtfPath: String? = nil,
        ocrText: String? = nil,
        previewTitle: String,
        mediaPath: String?,
        contentHash: String,
        sourceBundleID: String?,
        sourceAppName: String?,
        isPinned: Bool,
        createdAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.textContent = textContent
        self.rtfPath = rtfPath
        self.ocrText = ocrText
        self.previewTitle = previewTitle
        self.mediaPath = mediaPath
        self.contentHash = contentHash
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.isPinned = isPinned
        self.createdAt = createdAt
    }

    public var hasRichFormat: Bool {
        rtfPath != nil
    }
}

public struct ClipboardSnippet: Identifiable, Sendable, Equatable {
    public let id: String
    public var title: String
    public var keyword: String
    public var content: String
    public var updatedAt: Date

    public init(id: String = UUID().uuidString, title: String, keyword: String, content: String, updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.keyword = keyword
        self.content = content
        self.updatedAt = updatedAt
    }
}

/// Pure, unit-testable template expander supporting `{{date}}`, `{{time}}`, `{{datetime}}`, `{{clipboard}}`, and `{{uuid}}`.
public enum SnippetVariableExpander {
    public static func expand(
        _ template: String,
        clipboardText: String?,
        now: Date = Date(),
        fixedUUID: String? = nil
    ) -> String {
        guard template.contains("{{") else { return template }

        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "en_US_POSIX")
        dateFmt.dateFormat = "yyyy-MM-dd"
        let dateStr = dateFmt.string(from: now)

        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.dateFormat = "HH:mm:ss"
        let timeStr = timeFmt.string(from: now)

        let dtStr = "\(dateStr) \(timeStr)"
        let clipStr = clipboardText ?? ""
        let uuidStr = fixedUUID ?? UUID().uuidString.lowercased()

        return template
            .replacingOccurrences(of: "{{date}}", with: dateStr)
            .replacingOccurrences(of: "{{time}}", with: timeStr)
            .replacingOccurrences(of: "{{datetime}}", with: dtStr)
            .replacingOccurrences(of: "{{clipboard}}", with: clipStr)
            .replacingOccurrences(of: "{{uuid}}", with: uuidStr)
    }
}

/// Low-power adaptive clipboard monitor with strict `nspasteboard.org` password & transient data filtering,
/// full AES-256-GCM SQLite + binary PNG/RTF disk encryption, background silent image Vision OCR indexing,
/// reusable Snippet templates with variable expansion, FIFO Paste Stack, and `CGEvent` direct paste.
@MainActor
@Observable
public final class ClipboardService {
    public static let shared = ClipboardService()

    public private(set) var items: [ClipboardEntry] = []
    public private(set) var snippets: [ClipboardSnippet] = []
    public private(set) var pasteStack: [ClipboardEntry] = []
    public private(set) var targetAppName: String = "当前应用"
    public private(set) var targetAppBundleID: String?
    public var isTemporarilyPaused: Bool = false
    public var onOpenSettings: (() -> Void)?

    private let db: PrismDatabase
    private let decodedImageCache = NSCache<NSString, NSImage>()
    private var pollTimer: DispatchSourceTimer?
    private var currentPollIntervalMs: Int = 350
    private var lastActivityUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var isSystemSleepingOrLocked: Bool = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var quickPanel: ClipboardKeyAwarePanel?
    private var suppressNextChangeCount: Int?
    private var previousFrontApp: NSRunningApplication?

    public static let sensitivePasteboardTypes: Set<String> = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
        "de.petermaurer.TransientPasteboardType",
        "Pasteboard generator type"
    ]

    public init(database: PrismDatabase = .shared) {
        self.db = database
        decodedImageCache.countLimit = 80
        ensureColumnsAndTables()
        seedDefaultSnippetsIfNeeded()
        reloadFromDatabase()
        reloadSnippets()
    }

    private func ensureColumnsAndTables() {
        db.execute("ALTER TABLE clipboard_items ADD COLUMN rtf_path TEXT;")
        db.execute("ALTER TABLE clipboard_items ADD COLUMN ocr_text TEXT;")
        db.execute("""
        CREATE TABLE IF NOT EXISTS clipboard_snippets (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            keyword TEXT NOT NULL,
            content TEXT NOT NULL,
            updated_at REAL NOT NULL
        );
        """)
    }

    private func seedDefaultSnippetsIfNeeded() {
        var count: Int32 = 0
        db.withConnection { conn in
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, "SELECT COUNT(*) FROM clipboard_snippets;", -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW {
                    count = sqlite3_column_int(stmt, 0)
                }
            }
            sqlite3_finalize(stmt)
        }
        guard count == 0, !UserDefaults.standard.bool(forKey: "prism.clipboard.snippetsSeeded.v1") else { return }
        UserDefaults.standard.set(true, forKey: "prism.clipboard.snippetsSeeded.v1")

        saveSnippet(
            title: "日期时间时间戳",
            keyword: ";now",
            content: "{{datetime}}"
        )
        saveSnippet(
            title: "引用剪贴板代码块",
            keyword: ";quote",
            content: "```\n{{clipboard}}\n```"
        )
        saveSnippet(
            title: "随机 UUID 标识",
            keyword: ";uuid",
            content: "{{uuid}}"
        )
    }

    public func syncRunningState() {
        if PrismSettings.shared.isClipboardEnabled {
            startMonitoring()
        } else {
            stopMonitoring()
            quickPanel?.close()
            quickPanel = nil
        }
    }

    public func startMonitoring() {
        guard pollTimer == nil else { return }
        lastChangeCount = NSPasteboard.general.changeCount
        lastActivityUptime = ProcessInfo.processInfo.systemUptime
        installSleepAndLockObserversIfNeeded()
        schedulePollTimer(intervalMs: 350)
        pruneExpiredItems()
    }

    public func stopMonitoring() {
        pollTimer?.cancel()
        pollTimer = nil
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers { nc.removeObserver(obs) }
        workspaceObservers.removeAll()
        let dnc = DistributedNotificationCenter.default()
        for obs in distributedObservers { dnc.removeObserver(obs) }
        distributedObservers.removeAll()
    }

    private func schedulePollTimer(intervalMs: Int) {
        currentPollIntervalMs = intervalMs
        pollTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + .milliseconds(intervalMs),
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(max(intervalMs / 3, 120))
        )
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handlePollTick()
            }
        }
        timer.resume()
        pollTimer = timer
    }

    private func installSleepAndLockObserversIfNeeded() {
        guard workspaceObservers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isSystemSleepingOrLocked = true }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSystemSleepingOrLocked = false
                    self?.lastActivityUptime = ProcessInfo.processInfo.systemUptime
                    if self?.currentPollIntervalMs != 350 {
                        self?.schedulePollTimer(intervalMs: 350)
                    }
                }
            }
        )
        let dnc = DistributedNotificationCenter.default()
        distributedObservers.append(
            dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isSystemSleepingOrLocked = true }
            }
        )
        distributedObservers.append(
            dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSystemSleepingOrLocked = false
                    self?.lastActivityUptime = ProcessInfo.processInfo.systemUptime
                    if self?.currentPollIntervalMs != 350 {
                        self?.schedulePollTimer(intervalMs: 350)
                    }
                }
            }
        )
    }

    private func handlePollTick() {
        guard !isSystemSleepingOrLocked else { return }
        let changed = checkPasteboardIfNeeded()
        let now = ProcessInfo.processInfo.systemUptime
        if changed {
            lastActivityUptime = now
            if currentPollIntervalMs != 350 {
                schedulePollTimer(intervalMs: 350)
            }
        } else {
            let systemIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
            if (now - lastActivityUptime > 35 || systemIdle > 30) && currentPollIntervalMs != 1500 {
                schedulePollTimer(intervalMs: 1500)
            } else if systemIdle < 5 && currentPollIntervalMs != 350 && (now - lastActivityUptime <= 35) {
                schedulePollTimer(intervalMs: 350)
            }
        }
    }

    public var distinctSourceApps: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for item in items {
            if let name = item.sourceAppName, !name.isEmpty, seen.insert(name).inserted {
                ordered.append(name)
            }
        }
        return ordered
    }

    public func toggleQuickPanel() {
        guard PrismSettings.shared.isClipboardEnabled else { return }
        if let panel = quickPanel, panel.isVisible {
            panel.orderOut(nil)
            return
        }

        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousFrontApp = front
            targetAppName = front.localizedName ?? "当前应用"
            targetAppBundleID = front.bundleIdentifier
        }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 880, height: 575)
        let rect = NSRect(
            x: screen.midX - size.width / 2,
            y: screen.midY - size.height / 2 + 20,
            width: size.width,
            height: size.height
        )

        if let panel = quickPanel {
            panel.setFrame(rect, display: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            let panel = ClipboardKeyAwarePanel(
                contentRect: rect,
                cornerRadius: 22,
                glassStyle: .regular,
                activatesApp: false,
                level: .statusBar
            ) {
                ClipboardQuickPanelView(
                    onSelectPaste: { [weak self] entry, plainOnly in
                        self?.quickPanel?.orderOut(nil)
                        self?.pasteToActiveApp(entry: entry, plainTextOnly: plainOnly)
                    },
                    onCopyOnly: { [weak self] entry in
                        self?.copyOnly(entry: entry)
                        self?.quickPanel?.orderOut(nil)
                    },
                    onOpenSettings: { [weak self] in
                        self?.quickPanel?.orderOut(nil)
                        self?.onOpenSettings?()
                    },
                    onClose: { [weak self] in
                        self?.quickPanel?.orderOut(nil)
                    }
                )
            }
            quickPanel = panel
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - Decrypted Media Loading & Temporary Image Export

    public func loadDecryptedImage(for entry: ClipboardEntry) -> NSImage? {
        guard let path = entry.mediaPath else { return nil }
        let cacheKey = path as NSString
        if let cached = decodedImageCache.object(forKey: cacheKey) {
            return cached
        }
        guard let raw = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        let plainData = PrismLocalCrypto.decryptData(raw)
        guard let img = NSImage(data: plainData) else { return nil }
        decodedImageCache.setObject(img, forKey: cacheKey)
        return img
    }

    public func exportTempPreviewImageURL(for entry: ClipboardEntry) -> URL? {
        guard let path = entry.mediaPath,
              let raw = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        let plainData = PrismLocalCrypto.decryptData(raw)
        let outURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PrismClipboardImg-\(entry.id.prefix(8)).png")
        try? plainData.write(to: outURL, options: .atomic)
        return outURL
    }

    // MARK: - Pasteboard Inspection & Privacy Guard

    public static func containsSensitiveMarker(typeIdentifiers: [String]) -> Bool {
        for raw in typeIdentifiers where sensitivePasteboardTypes.contains(raw) {
            return true
        }
        return false
    }

    public static func classifyTextKind(_ text: String) -> ClipboardEntry.Kind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: "^#([A-Fa-f0-9]{6}|[A-Fa-f0-9]{8})$", options: .regularExpression) != nil {
            return .color
        }
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           (scheme == "https" || scheme == "http"),
           url.host != nil {
            return .link
        }
        return .text
    }

    public static func appIcon(forBundleID bundleID: String?) -> NSImage? {
        guard let bundleID,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: appURL.path)
    }

    @discardableResult
    private func checkPasteboardIfNeeded() -> Bool {
        let pb = NSPasteboard.general
        let currentCount = pb.changeCount
        guard currentCount != lastChangeCount else { return false }
        lastChangeCount = currentCount

        if suppressNextChangeCount == currentCount || isTemporarilyPaused {
            return false
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        if let bundleID = frontApp?.bundleIdentifier,
           PrismSettings.shared.ignoredClipboardBundleIDs.contains(bundleID) {
            return false
        }

        let typeStrings = (pb.types ?? []).map(\.rawValue)
        if Self.containsSensitiveMarker(typeIdentifiers: typeStrings) {
            return false
        }

        let sourceBundle = frontApp?.bundleIdentifier
        let sourceName = frontApp?.localizedName
        let encryptEnabled = PrismSettings.shared.clipboardLocalEncryptionEnabled

        // 1. File URLs
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let paths = urls.map(\.path).joined(separator: "\n")
            let title = urls.count == 1
                ? urls[0].lastPathComponent
                : "\(urls[0].lastPathComponent) 等 \(urls.count) 个文件"
            _ = recordEntry(
                kind: .file,
                textContent: paths,
                rtfPath: nil,
                previewTitle: title,
                mediaPath: urls.first?.path,
                hashInput: Data(paths.utf8),
                sourceBundleID: sourceBundle,
                sourceAppName: sourceName
            )
            return true
        }

        // 2. Copied Images (Encrypted at rest + Background Silent Vision OCR Indexing)
        if let image = NSImage(pasteboard: pb),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let pngData = rep.representation(using: .png, properties: [:]) {
            let digest = sha256Hex(pngData)
            let targetFile = db.clipboardMediaDirectory.appendingPathComponent("\(digest).png")
            if !FileManager.default.fileExists(atPath: targetFile.path) {
                let payload = encryptEnabled ? PrismLocalCrypto.encryptData(pngData) : pngData
                try? payload.write(to: targetFile, options: .atomic)
            }
            decodedImageCache.setObject(image, forKey: targetFile.path as NSString)
            let title = "图像 \(rep.pixelsWide) × \(rep.pixelsHigh)"
            let insertedID = recordEntry(
                kind: .image,
                textContent: nil,
                rtfPath: nil,
                previewTitle: title,
                mediaPath: targetFile.path,
                hashInput: pngData,
                sourceBundleID: sourceBundle,
                sourceAppName: sourceName
            )
            if let insertedID, let cg = rep.cgImage {
                indexImageOCRInBackground(entryID: insertedID, cgImage: cg)
            }
            return true
        }

        // 3. Text / Rich Text / URLs / HEX Color
        if let text = pb.string(forType: .string) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            let kind = Self.classifyTextKind(trimmed)
            let preview = String(trimmed.replacingOccurrences(of: "\n", with: " ").prefix(140))

            var savedRTFPath: String? = nil
            if kind == .text, let rtfData = pb.data(forType: .rtf) {
                let rtfHash = sha256Hex(rtfData)
                let rtfURL = db.clipboardMediaDirectory.appendingPathComponent("\(rtfHash).rtf")
                if !FileManager.default.fileExists(atPath: rtfURL.path) {
                    let payload = encryptEnabled ? PrismLocalCrypto.encryptData(rtfData) : rtfData
                    try? payload.write(to: rtfURL, options: .atomic)
                }
                savedRTFPath = rtfURL.path
            }

            _ = recordEntry(
                kind: kind,
                textContent: text,
                rtfPath: savedRTFPath,
                previewTitle: preview,
                mediaPath: nil,
                hashInput: Data(text.utf8),
                sourceBundleID: sourceBundle,
                sourceAppName: sourceName
            )
            return true
        }
        return false
    }

    private func indexImageOCRInBackground(entryID: String, cgImage: CGImage) {
        Task(priority: .utility) { [weak self] in
            guard let res = try? await VisionOCRService.recognizeTextAndCodes(from: cgImage) else { return }
            let clean = res.fullText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return }
            self?.updateEntryOCRText(entryID: entryID, ocrText: clean)
        }
    }

    public func updateEntryOCRText(entryID: String, ocrText: String) {
        let encryptEnabled = PrismSettings.shared.clipboardLocalEncryptionEnabled
        let stored = encryptEnabled ? PrismLocalCrypto.encrypt(ocrText) : ocrText
        db.withConnection { conn in
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, "UPDATE clipboard_items SET ocr_text = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (stored as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 2, (entryID as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadFromDatabase()
    }

    @discardableResult
    public func recordEntry(
        kind: ClipboardEntry.Kind,
        textContent: String?,
        rtfPath: String? = nil,
        ocrText: String? = nil,
        previewTitle: String,
        mediaPath: String?,
        hashInput: Data,
        sourceBundleID: String?,
        sourceAppName: String?
    ) -> String? {
        let hash = sha256Hex(hashInput)
        let now = Date().timeIntervalSince1970

        if let existing = items.first(where: { $0.contentHash == hash }) {
            db.withConnection { conn in
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(conn, "UPDATE clipboard_items SET created_at = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_double(stmt, 1, now)
                    sqlite3_bind_text(stmt, 2, (existing.id as NSString).utf8String, -1, nil)
                    sqlite3_step(stmt)
                }
                sqlite3_finalize(stmt)
            }
            reloadFromDatabase()
            return existing.id
        }

        let id = UUID().uuidString
        db.withConnection { conn in
            let sql = """
            INSERT INTO clipboard_items
            (id, kind, text_content, rtf_path, ocr_text, preview_title, media_path, content_hash, source_bundle_id, source_app_name, is_pinned, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?);
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 2, (kind.rawValue as NSString).utf8String, -1, nil)
                let encryptEnabled = PrismSettings.shared.clipboardLocalEncryptionEnabled
                if let textContent {
                    let storedText = encryptEnabled ? PrismLocalCrypto.encrypt(textContent) : textContent
                    sqlite3_bind_text(stmt, 3, (storedText as NSString).utf8String, -1, nil)
                } else {
                    sqlite3_bind_null(stmt, 3)
                }
                if let rtfPath {
                    sqlite3_bind_text(stmt, 4, (rtfPath as NSString).utf8String, -1, nil)
                } else {
                    sqlite3_bind_null(stmt, 4)
                }
                if let ocrText {
                    let storedOCR = encryptEnabled ? PrismLocalCrypto.encrypt(ocrText) : ocrText
                    sqlite3_bind_text(stmt, 5, (storedOCR as NSString).utf8String, -1, nil)
                } else {
                    sqlite3_bind_null(stmt, 5)
                }
                let storedPreview = encryptEnabled ? PrismLocalCrypto.encrypt(previewTitle) : previewTitle
                sqlite3_bind_text(stmt, 6, (storedPreview as NSString).utf8String, -1, nil)
                if let mediaPath {
                    sqlite3_bind_text(stmt, 7, (mediaPath as NSString).utf8String, -1, nil)
                } else {
                    sqlite3_bind_null(stmt, 7)
                }
                sqlite3_bind_text(stmt, 8, (hash as NSString).utf8String, -1, nil)
                if let sourceBundleID {
                    sqlite3_bind_text(stmt, 9, (sourceBundleID as NSString).utf8String, -1, nil)
                } else {
                    sqlite3_bind_null(stmt, 9)
                }
                if let sourceAppName {
                    sqlite3_bind_text(stmt, 10, (sourceAppName as NSString).utf8String, -1, nil)
                } else {
                    sqlite3_bind_null(stmt, 10)
                }
                sqlite3_bind_double(stmt, 11, now)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }

        pruneOverflowItems()
        reloadFromDatabase()
        return id
    }

    public func togglePin(_ entry: ClipboardEntry) {
        let newVal = entry.isPinned ? 0 : 1
        db.withConnection { conn in
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, "UPDATE clipboard_items SET is_pinned = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, Int32(newVal))
                sqlite3_bind_text(stmt, 2, (entry.id as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadFromDatabase()
    }

    public func delete(_ entry: ClipboardEntry) {
        if entry.kind == .image, let path = entry.mediaPath {
            decodedImageCache.removeObject(forKey: path as NSString)
            try? FileManager.default.removeItem(atPath: path)
        }
        if let rtf = entry.rtfPath {
            try? FileManager.default.removeItem(atPath: rtf)
        }
        db.withConnection { conn in
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, "DELETE FROM clipboard_items WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (entry.id as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadFromDatabase()
    }

    public func clearUnpinned() {
        for item in items where !item.isPinned {
            if item.kind == .image, let path = item.mediaPath {
                decodedImageCache.removeObject(forKey: path as NSString)
                try? FileManager.default.removeItem(atPath: path)
            }
            if let rtf = item.rtfPath {
                try? FileManager.default.removeItem(atPath: rtf)
            }
        }
        db.execute("DELETE FROM clipboard_items WHERE is_pinned = 0;")
        reloadFromDatabase()
    }

    // MARK: - Snippets CRUD & Variable Expansion Paste

    public func reloadSnippets() {
        var loaded: [ClipboardSnippet] = []
        db.withConnection { conn in
            let sql = "SELECT id, title, keyword, content, updated_at FROM clipboard_snippets ORDER BY updated_at DESC;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let id = Self.columnString(stmt, 0) ?? UUID().uuidString
                    let title = PrismLocalCrypto.decrypt(Self.columnString(stmt, 1) ?? "")
                    let keyword = PrismLocalCrypto.decrypt(Self.columnString(stmt, 2) ?? "")
                    let content = PrismLocalCrypto.decrypt(Self.columnString(stmt, 3) ?? "")
                    let ts = sqlite3_column_double(stmt, 4)
                    loaded.append(
                        ClipboardSnippet(
                            id: id,
                            title: title,
                            keyword: keyword,
                            content: content,
                            updatedAt: Date(timeIntervalSince1970: ts)
                        )
                    )
                }
            }
            sqlite3_finalize(stmt)
        }
        snippets = loaded
    }

    public func saveSnippet(id: String = UUID().uuidString, title: String, keyword: String, content: String) {
        let encryptEnabled = PrismSettings.shared.clipboardLocalEncryptionEnabled
        let sTitle = encryptEnabled ? PrismLocalCrypto.encrypt(title) : title
        let sKey = encryptEnabled ? PrismLocalCrypto.encrypt(keyword) : keyword
        let sBody = encryptEnabled ? PrismLocalCrypto.encrypt(content) : content
        let now = Date().timeIntervalSince1970

        db.withConnection { conn in
            let sql = """
            INSERT OR REPLACE INTO clipboard_snippets (id, title, keyword, content, updated_at)
            VALUES (?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 2, (sTitle as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 3, (sKey as NSString).utf8String, -1, nil)
                sqlite3_bind_text(stmt, 4, (sBody as NSString).utf8String, -1, nil)
                sqlite3_bind_double(stmt, 5, now)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadSnippets()
    }

    public func deleteSnippet(_ id: String) {
        db.withConnection { conn in
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, "DELETE FROM clipboard_snippets WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, (id as NSString).utf8String, -1, nil)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
        reloadSnippets()
    }

    public func expandAndPasteSnippet(_ snippet: ClipboardSnippet) {
        let currentClip = NSPasteboard.general.string(forType: .string)
        let expanded = SnippetVariableExpander.expand(snippet.content, clipboardText: currentClip)
        pastePlainString(expanded)
    }

    // MARK: - Copy & Paste Dispatch

    public func copyOnly(entry: ClipboardEntry, plainTextOnly: Bool = false) {
        let pb = NSPasteboard.general
        pb.clearContents()

        switch entry.kind {
        case .image:
            if !plainTextOnly, let img = loadDecryptedImage(for: entry) {
                pb.writeObjects([img])
            } else if let ocr = entry.ocrText, !ocr.isEmpty {
                pb.setString(ocr, forType: .string)
            } else if let path = entry.mediaPath {
                pb.setString(path, forType: .string)
            }
        case .file:
            if !plainTextOnly, let text = entry.textContent {
                let urls = text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) as NSURL }
                pb.writeObjects(urls)
            } else if let text = entry.textContent {
                pb.setString(text, forType: .string)
            }
        case .text, .link, .color:
            if !plainTextOnly,
               let rtfPath = entry.rtfPath,
               let rawRTF = try? Data(contentsOf: URL(fileURLWithPath: rtfPath)) {
                pb.setData(PrismLocalCrypto.decryptData(rawRTF), forType: .rtf)
            }
            if let text = entry.textContent {
                pb.setString(text, forType: .string)
            }
        }

        suppressNextChangeCount = pb.changeCount
    }

    public func pasteToActiveApp(entry: ClipboardEntry, plainTextOnly: Bool) {
        copyOnly(entry: entry, plainTextOnly: plainTextOnly)
        triggerCommandVPaste()
    }

    public func pastePlainString(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        suppressNextChangeCount = pb.changeCount
        triggerCommandVPaste()
    }

    public func enqueueToPasteStack(_ entry: ClipboardEntry) {
        pasteStack.append(entry)
    }

    public func removeFromPasteStack(at index: Int) {
        guard index >= 0 && index < pasteStack.count else { return }
        pasteStack.remove(at: index)
    }

    public func clearPasteStack() {
        pasteStack.removeAll()
    }

    @discardableResult
    public func pasteNextFromStack() -> ClipboardEntry? {
        guard !pasteStack.isEmpty else { return nil }
        let next = pasteStack.removeFirst()
        pasteToActiveApp(entry: next, plainTextOnly: false)
        return next
    }

    public func pasteMergedText(entries: [ClipboardEntry], separator: String = "\n") {
        let joined = entries.compactMap { $0.textContent ?? $0.ocrText ?? $0.previewTitle }.joined(separator: separator)
        guard !joined.isEmpty else { return }
        quickPanel?.orderOut(nil)
        pastePlainString(joined)
    }

    private func triggerCommandVPaste() {
        if let target = previousFrontApp, !target.isTerminated {
            target.activate(options: [])
        }

        guard PermissionsCenter.shared.hasAccessibility else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(75))
            let src = CGEventSource(stateID: .combinedSessionState)
            let keyV = CGKeyCode(kVK_ANSI_V)
            let down = CGEvent(keyboardEventSource: src, virtualKey: keyV, keyDown: true)
            down?.flags = .maskCommand
            let up = CGEvent(keyboardEventSource: src, virtualKey: keyV, keyDown: false)
            up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
        }
    }

    public func reloadFromDatabase() {
        var loaded: [ClipboardEntry] = []
        db.withConnection { conn in
            let sql = """
            SELECT id, kind, text_content, rtf_path, ocr_text, preview_title, media_path, content_hash,
                   source_bundle_id, source_app_name, is_pinned, created_at
            FROM clipboard_items
            ORDER BY is_pinned DESC, created_at DESC
            LIMIT 500;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let id = Self.columnString(stmt, 0) ?? UUID().uuidString
                    let kindRaw = Self.columnString(stmt, 1) ?? "text"
                    let textContent = Self.columnString(stmt, 2).map { PrismLocalCrypto.decrypt($0) }
                    let rtfPath = Self.columnString(stmt, 3)
                    let ocrText = Self.columnString(stmt, 4).map { PrismLocalCrypto.decrypt($0) }
                    let preview = PrismLocalCrypto.decrypt(Self.columnString(stmt, 5) ?? "")
                    let mediaPath = Self.columnString(stmt, 6)
                    let hash = Self.columnString(stmt, 7) ?? ""
                    let bundleID = Self.columnString(stmt, 8)
                    let appName = Self.columnString(stmt, 9)
                    let pinned = sqlite3_column_int(stmt, 10) != 0
                    let ts = sqlite3_column_double(stmt, 11)

                    loaded.append(
                        ClipboardEntry(
                            id: id,
                            kind: ClipboardEntry.Kind(rawValue: kindRaw) ?? .text,
                            textContent: textContent,
                            rtfPath: rtfPath,
                            ocrText: ocrText,
                            previewTitle: preview,
                            mediaPath: mediaPath,
                            contentHash: hash,
                            sourceBundleID: bundleID,
                            sourceAppName: appName,
                            isPinned: pinned,
                            createdAt: Date(timeIntervalSince1970: ts)
                        )
                    )
                }
            }
            sqlite3_finalize(stmt)
        }
        items = loaded
    }

    private func pruneExpiredItems() {
        let days = max(PrismSettings.shared.clipboardRetentionDays, 1)
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400).timeIntervalSince1970
        db.withConnection { conn in
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, "DELETE FROM clipboard_items WHERE is_pinned = 0 AND created_at < ?;", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, cutoff)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        }
    }

    private func pruneOverflowItems() {
        let maxItems = max(PrismSettings.shared.clipboardMaxItems, 50)
        db.execute("""
        DELETE FROM clipboard_items
        WHERE is_pinned = 0 AND id NOT IN (
            SELECT id FROM clipboard_items ORDER BY is_pinned DESC, created_at DESC LIMIT \(maxItems)
        );
        """)
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func columnString(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }
}

@MainActor
private final class ClipboardKeyAwarePanel: LiquidGlassPanel {
    override func cancelOperation(_ sender: Any?) {
        orderOut(nil)
    }
}
