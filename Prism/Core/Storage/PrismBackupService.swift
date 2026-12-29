import AppKit
import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Exports and imports `.prismbackup` AES-256-GCM encrypted configuration archives
/// containing all `prism.*` UserDefaults preferences, custom global shortcuts,
/// per-app/per-device mouse profiles, clipboard snippets, and pinned clipboard text items.
@MainActor
public enum PrismBackupService {
    private static let magicHeader = Data("PRISMBKP1".utf8)

    public struct BackupPayload: Codable, Sendable {
        public var schemaVersion: Int = 1
        public var exportedAt: Date
        public var appVersion: String
        public var defaultsEntries: [String: CodableDefaultValue]
        public var snippets: [SnippetDTO]
        public var pinnedTexts: [PinnedTextDTO]
    }

    public enum CodableDefaultValue: Codable, Sendable, Equatable {
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
        case stringArray([String])
        case dataBase64(String)
    }

    public struct SnippetDTO: Codable, Sendable, Equatable {
        public let id: String
        public let title: String
        public let keyword: String
        public let content: String
        public let updatedAt: TimeInterval
    }

    public struct PinnedTextDTO: Codable, Sendable, Equatable {
        public let id: String
        public let kind: String
        public let text: String
        public let previewTitle: String
        public let createdAt: TimeInterval
    }

    // MARK: - Deterministic Crypto With Passphrase (HKDF-SHA256 + AES-256-GCM)

    public static func deriveKey(passphrase: String, salt: Data) -> SymmetricKey {
        let inputKey = SymmetricKey(data: Data(passphrase.utf8))
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKey,
            salt: salt,
            info: Data("com.anymoice.Prism.backup.v1".utf8),
            outputByteCount: 32
        )
    }

    public static func encodeEncryptedBackup(_ payload: BackupPayload, passphrase: String) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let jsonData = try encoder.encode(payload)

        var saltBytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes)
        let salt = Data(saltBytes)
        let key = passphrase.isEmpty ? PrismLocalCrypto.loadOrCreateKey() : deriveKey(passphrase: passphrase, salt: salt)
        let sealed = try AES.GCM.seal(jsonData, using: key)
        guard let combined = sealed.combined else {
            throw NSError(domain: "PrismBackup", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法生成加密备份密文"])
        }

        var out = Data()
        out.append(magicHeader)
        out.append(passphrase.isEmpty ? 0x00 : 0x01)
        out.append(salt)
        out.append(combined)
        return out
    }

    public static func decodeEncryptedBackup(_ rawData: Data, passphrase: String) throws -> BackupPayload {
        let minLen = magicHeader.count + 1 + 16 + 28
        guard rawData.count >= minLen, rawData.prefix(magicHeader.count) == magicHeader else {
            throw NSError(domain: "PrismBackup", code: 2, userInfo: [NSLocalizedDescriptionKey: "不是有效的 .prismbackup 备份文件"])
        }

        let flagIndex = magicHeader.count
        let usesPassphrase = rawData[flagIndex] == 0x01
        let saltStart = flagIndex + 1
        let saltEnd = saltStart + 16
        let salt = rawData.subdata(in: saltStart..<saltEnd)
        let ciphertext = rawData.subdata(in: saltEnd..<rawData.count)

        let key = usesPassphrase ? deriveKey(passphrase: passphrase, salt: salt) : PrismLocalCrypto.loadOrCreateKey()
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        let decryptedJSON: Data
        do {
            decryptedJSON = try AES.GCM.open(box, using: key)
        } catch {
            throw NSError(
                domain: "PrismBackup",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: usesPassphrase ? "备份口令错误或文件已损坏" : "跨设备恢复需导出时设置备份口令"]
            )
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(BackupPayload.self, from: decryptedJSON)
    }

    // MARK: - Snapshot & Restore Live App State

    public static func captureCurrentSnapshot() -> BackupPayload {
        let dict = UserDefaults.standard.dictionaryRepresentation()
        var entries: [String: CodableDefaultValue] = [:]
        for (key, val) in dict where key.hasPrefix("prism.") {
            if let b = val as? Bool {
                entries[key] = .bool(b)
            } else if let n = val as? NSNumber {
                if CFGetTypeID(n) == CFBooleanGetTypeID() {
                    entries[key] = .bool(n.boolValue)
                } else if String(cString: n.objCType) == "d" || String(cString: n.objCType) == "f" {
                    entries[key] = .double(n.doubleValue)
                } else {
                    entries[key] = .int(n.intValue)
                }
            } else if let s = val as? String {
                entries[key] = .string(s)
            } else if let arr = val as? [String] {
                entries[key] = .stringArray(arr)
            } else if let d = val as? Data {
                entries[key] = .dataBase64(d.base64EncodedString())
            }
        }

        let snippets = ClipboardService.shared.snippets.map {
            SnippetDTO(id: $0.id, title: $0.title, keyword: $0.keyword, content: $0.content, updatedAt: $0.updatedAt.timeIntervalSince1970)
        }

        let pinnedTexts: [PinnedTextDTO] = ClipboardService.shared.items.compactMap { item in
            guard item.isPinned, let fullText = ClipboardService.shared.loadFullText(for: item), !fullText.isEmpty else {
                return nil
            }
            return PinnedTextDTO(
                id: item.id,
                kind: item.kind.rawValue,
                text: fullText,
                previewTitle: item.previewTitle,
                createdAt: item.createdAt.timeIntervalSince1970
            )
        }

        return BackupPayload(
            exportedAt: Date(),
            appVersion: GitHubUpdateChecker.shared.currentVersion,
            defaultsEntries: entries,
            snippets: snippets,
            pinnedTexts: pinnedTexts
        )
    }

    public static func applyRestoredPayload(_ payload: BackupPayload) {
        let defaults = UserDefaults.standard
        for (key, value) in payload.defaultsEntries where key.hasPrefix("prism.") {
            switch value {
            case .bool(let v): defaults.set(v, forKey: key)
            case .int(let v): defaults.set(v, forKey: key)
            case .double(let v): defaults.set(v, forKey: key)
            case .string(let v): defaults.set(v, forKey: key)
            case .stringArray(let v): defaults.set(v, forKey: key)
            case .dataBase64(let b64):
                if let d = Data(base64Encoded: b64) { defaults.set(d, forKey: key) }
            }
        }

        for s in payload.snippets {
            ClipboardService.shared.saveSnippet(id: s.id, title: s.title, keyword: s.keyword, content: s.content)
        }

        for p in payload.pinnedTexts {
            let kind = ClipboardEntry.Kind(rawValue: p.kind) ?? .text
            ClipboardService.shared.recordEntry(
                kind: kind,
                textContent: p.text,
                previewTitle: p.previewTitle,
                mediaPath: nil,
                hashInput: Data(p.text.utf8),
                sourceBundleID: "com.anymoice.Prism.backup",
                sourceAppName: "Prism Backup"
            )
            if let inserted = ClipboardService.shared.items.first, !inserted.isPinned {
                ClipboardService.shared.togglePin(inserted)
            }
        }
    }

    // MARK: - Interactive Export / Import Dialogs

    public static func runInteractiveExport() -> String? {
        let pass = promptPassphrase(
            title: "导出 Prism 加密配置备份 (.prismbackup)",
            message: "请输入用于跨 Mac 迁移的加密口令（留空则使用本机硬件密钥加密）："
        )
        guard let pass else { return nil }

        let save = NSSavePanel()
        save.nameFieldStringValue = "Prism-Backup-\(Int(Date().timeIntervalSince1970)).prismbackup"
        guard save.runModal() == .OK, let outURL = save.url else { return nil }

        do {
            let payload = captureCurrentSnapshot()
            let encrypted = try encodeEncryptedBackup(payload, passphrase: pass)
            try encrypted.write(to: outURL, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([outURL])
            return "已导出加密备份 \(outURL.lastPathComponent)（含 \(payload.defaultsEntries.count) 项设置与 \(payload.snippets.count) 条短语）"
        } catch {
            return "导出失败：\(error.localizedDescription)"
        }
    }

    public static func runInteractiveImport() -> String? {
        let open = NSOpenPanel()
        open.canChooseFiles = true
        open.canChooseDirectories = false
        open.allowsMultipleSelection = false
        guard open.runModal() == .OK, let inURL = open.url else { return nil }

        let pass = promptPassphrase(
            title: "恢复 Prism 加密配置备份",
            message: "如果导出时设置了跨设备口令，请输入该口令（本机无口令备份可直接留空）："
        )
        guard let pass else { return nil }

        do {
            let raw = try Data(contentsOf: inURL)
            let payload = try decodeEncryptedBackup(raw, passphrase: pass)
            applyRestoredPayload(payload)
            return "已恢复 \(payload.defaultsEntries.count) 项配置与 \(payload.snippets.count) 条短语（重启 Prism 后全部快捷键与偏好完全生效）"
        } catch {
            return "恢复备份失败：\(error.localizedDescription)"
        }
    }

    private static func promptPassphrase(title: String, message: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "确认")
        alert.addButton(withTitle: "取消")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "可选加密口令"
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
}
