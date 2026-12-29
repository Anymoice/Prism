import CryptoKit
import Foundation
import Security

/// Local-only AES-256-GCM encryption helper for protecting sensitive clipboard text, images, and RTF data at rest.
/// Stores a randomly generated 256-bit symmetric key in the user's macOS Keychain (with an app-support 0600 fallback
/// for unsigned/ad-hoc environments where Keychain prompts might interrupt background capture).
public enum PrismLocalCrypto {
    private static let prefix = "PRISM_ENC_V1:"
    private static let binaryMagic = Data("PRSMENC1".utf8) // 8-byte magic header for encrypted .png / .rtf payloads
    private static let keyAccount = "com.anymoice.Prism.clipboard.aes256.v1"

    /// Encrypts plaintext UTF-8 string into a prefixed base64 AES-256-GCM ciphertext.
    public static func encrypt(_ plaintext: String, using key: SymmetricKey = loadOrCreateKey()) -> String {
        guard !plaintext.isEmpty else { return plaintext }
        guard let data = plaintext.data(using: .utf8),
              let sealed = try? AES.GCM.seal(data, using: key),
              let combined = sealed.combined else {
            return plaintext
        }
        return prefix + combined.base64EncodedString()
    }

    /// Decrypts a prefixed AES-256-GCM ciphertext back to UTF-8 plaintext.
    /// Legacy unencrypted strings (without prefix) are returned as-is for seamless migration.
    public static func decrypt(_ stored: String, using key: SymmetricKey = loadOrCreateKey()) -> String {
        guard stored.hasPrefix(prefix) else { return stored }
        let b64 = String(stored.dropFirst(prefix.count))
        guard let combined = Data(base64Encoded: b64),
              let box = try? AES.GCM.SealedBox(combined: combined),
              let decrypted = try? AES.GCM.open(box, using: key),
              let text = String(data: decrypted, encoding: .utf8) else {
            return stored
        }
        return text
    }

    public static func isEncrypted(_ stored: String) -> Bool {
        stored.hasPrefix(prefix)
    }

    /// Encrypts raw binary data (`.png`, `.rtf`, etc.) with AES-256-GCM prefixed by `PRSMENC1`.
    public static func encryptData(_ plaintext: Data, using key: SymmetricKey = loadOrCreateKey()) -> Data {
        guard !plaintext.isEmpty else { return plaintext }
        guard let sealed = try? AES.GCM.seal(plaintext, using: key),
              let combined = sealed.combined else {
            return plaintext
        }
        var out = Data(capacity: binaryMagic.count + combined.count)
        out.append(binaryMagic)
        out.append(combined)
        return out
    }

    /// Decrypts binary data encrypted by `encryptData(_:using:)`.
    /// Unencrypted legacy files without the `PRSMENC1` header are returned untouched.
    public static func decryptData(_ stored: Data, using key: SymmetricKey = loadOrCreateKey()) -> Data {
        guard isDataEncrypted(stored) else { return stored }
        let payload = stored.dropFirst(binaryMagic.count)
        guard let box = try? AES.GCM.SealedBox(combined: payload),
              let opened = try? AES.GCM.open(box, using: key) else {
            return stored
        }
        return opened
    }

    public static func isDataEncrypted(_ stored: Data) -> Bool {
        stored.count > binaryMagic.count && stored.starts(with: binaryMagic)
    }

    public static func loadOrCreateKey() -> SymmetricKey {
        if let kcData = readKeychainData() {
            return SymmetricKey(data: kcData)
        }
        if let fileData = readFallbackKeyFile() {
            return SymmetricKey(data: fileData)
        }

        let newKey = SymmetricKey(size: .bits256)
        let raw = newKey.withUnsafeBytes { Data($0) }
        if !writeKeychainData(raw) {
            writeFallbackKeyFile(raw)
        }
        return newKey
    }

    private static func readKeychainData() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyAccount,
            kSecAttrAccount as String: keyAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else { return nil }
        return data
    }

    private static func writeKeychainData(_ data: Data) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyAccount,
            kSecAttrAccount as String: keyAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        SecItemDelete(query as CFDictionary)
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    private static func fallbackKeyURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("Prism", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(".prism_local.key")
    }

    private static func readFallbackKeyFile() -> Data? {
        let url = fallbackKeyURL()
        guard let data = try? Data(contentsOf: url), data.count == 32 else { return nil }
        return data
    }

    private static func writeFallbackKeyFile(_ data: Data) {
        let url = fallbackKeyURL()
        try? data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
