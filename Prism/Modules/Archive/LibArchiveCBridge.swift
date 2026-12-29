import CoreFoundation
import Darwin
import Foundation

/// Pure-Swift dynamic C bridge to macOS system `/usr/lib/libarchive.2.dylib`.
/// Provides zero-subprocess streaming inspection, byte-exact extraction with instant mid-file cancellation,
/// native UTF-8 + GB18030 filename decoding, encrypted entry detection, and on-demand single-file QuickLook extraction.
public enum LibArchiveCBridge {
    public struct InspectedEntry: Sendable, Equatable {
        public let path: String
        public let sizeBytes: Int64
        public let isDirectory: Bool
        public let isEncrypted: Bool
    }

    private static let archiveEOF: CInt = 1
    private static let archiveOK: CInt = 0
    private static let archiveWarn: CInt = -20

    private struct Symbols: @unchecked Sendable {
        let handle: UnsafeMutableRawPointer

        let readNew: @convention(c) () -> OpaquePointer?
        let supportFilterAll: @convention(c) (OpaquePointer) -> CInt
        let supportFormatAll: @convention(c) (OpaquePointer) -> CInt
        let addPassphrase: (@convention(c) (OpaquePointer, UnsafePointer<CChar>) -> CInt)?
        let openFilename: @convention(c) (OpaquePointer, UnsafePointer<CChar>, Int) -> CInt
        let nextHeader: @convention(c) (OpaquePointer, UnsafeMutablePointer<OpaquePointer?>) -> CInt
        let readData: @convention(c) (OpaquePointer, UnsafeMutableRawPointer, Int) -> Int
        let readDataSkip: @convention(c) (OpaquePointer) -> CInt
        let readFree: @convention(c) (OpaquePointer) -> CInt
        let errorString: @convention(c) (OpaquePointer) -> UnsafePointer<CChar>?
        let hasEncryptedEntries: (@convention(c) (OpaquePointer) -> CInt)?

        let entryPathnameUTF8: (@convention(c) (OpaquePointer) -> UnsafePointer<CChar>?)?
        let entryPathname: @convention(c) (OpaquePointer) -> UnsafePointer<CChar>?
        let entrySymlink: (@convention(c) (OpaquePointer) -> UnsafePointer<CChar>?)?
        let entrySize: @convention(c) (OpaquePointer) -> Int64
        let entryFiletype: @convention(c) (OpaquePointer) -> mode_t
        let entryPerm: (@convention(c) (OpaquePointer) -> mode_t)?
        let entryIsEncrypted: (@convention(c) (OpaquePointer) -> CInt)?

        static let shared: Symbols? = load()

        private static func load() -> Symbols? {
            guard let h = dlopen("/usr/lib/libarchive.2.dylib", RTLD_LAZY)
                ?? dlopen("libarchive.2.dylib", RTLD_LAZY) else {
                return nil
            }

            func req<T>(_ name: String, as _: T.Type) -> T? {
                guard let sym = dlsym(h, name) else { return nil }
                return unsafeBitCast(sym, to: T.self)
            }

            guard
                let readNew = req("archive_read_new", as: (@convention(c) () -> OpaquePointer?).self),
                let supportFilterAll = req("archive_read_support_filter_all", as: (@convention(c) (OpaquePointer) -> CInt).self),
                let supportFormatAll = req("archive_read_support_format_all", as: (@convention(c) (OpaquePointer) -> CInt).self),
                let openFilename = req("archive_read_open_filename", as: (@convention(c) (OpaquePointer, UnsafePointer<CChar>, Int) -> CInt).self),
                let nextHeader = req("archive_read_next_header", as: (@convention(c) (OpaquePointer, UnsafeMutablePointer<OpaquePointer?>) -> CInt).self),
                let readData = req("archive_read_data", as: (@convention(c) (OpaquePointer, UnsafeMutableRawPointer, Int) -> Int).self),
                let readDataSkip = req("archive_read_data_skip", as: (@convention(c) (OpaquePointer) -> CInt).self),
                let readFree = req("archive_read_free", as: (@convention(c) (OpaquePointer) -> CInt).self),
                let errorString = req("archive_error_string", as: (@convention(c) (OpaquePointer) -> UnsafePointer<CChar>?).self),
                let entryPathname = req("archive_entry_pathname", as: (@convention(c) (OpaquePointer) -> UnsafePointer<CChar>?).self),
                let entrySize = req("archive_entry_size", as: (@convention(c) (OpaquePointer) -> Int64).self),
                let entryFiletype = req("archive_entry_filetype", as: (@convention(c) (OpaquePointer) -> mode_t).self)
            else {
                return nil
            }

            return Symbols(
                handle: h,
                readNew: readNew,
                supportFilterAll: supportFilterAll,
                supportFormatAll: supportFormatAll,
                addPassphrase: req("archive_read_add_passphrase", as: (@convention(c) (OpaquePointer, UnsafePointer<CChar>) -> CInt).self),
                openFilename: openFilename,
                nextHeader: nextHeader,
                readData: readData,
                readDataSkip: readDataSkip,
                readFree: readFree,
                errorString: errorString,
                hasEncryptedEntries: req("archive_read_has_encrypted_entries", as: (@convention(c) (OpaquePointer) -> CInt).self),
                entryPathnameUTF8: req("archive_entry_pathname_utf8", as: (@convention(c) (OpaquePointer) -> UnsafePointer<CChar>?).self),
                entryPathname: entryPathname,
                entrySymlink: req("archive_entry_symlink", as: (@convention(c) (OpaquePointer) -> UnsafePointer<CChar>?).self),
                entrySize: entrySize,
                entryFiletype: entryFiletype,
                entryPerm: req("archive_entry_perm", as: (@convention(c) (OpaquePointer) -> mode_t).self),
                entryIsEncrypted: req("archive_entry_is_encrypted", as: (@convention(c) (OpaquePointer) -> CInt).self)
            )
        }
    }

    public static var isAvailable: Bool {
        Symbols.shared != nil
    }

    // MARK: - Streaming Inspection & Encryption Probe

    public static func inspectArchive(
        path: String,
        passphrase: String? = nil
    ) throws -> (entries: [InspectedEntry], anyEncrypted: Bool) {
        guard let sym = Symbols.shared else {
            throw ArchiveEngine.EngineError.unsupportedOrCorrupted("系统 libarchive 动态库不可用")
        }
        guard let archive = sym.readNew() else {
            throw ArchiveEngine.EngineError.unsupportedOrCorrupted("无法分配 libarchive 读取上下文")
        }
        defer { _ = sym.readFree(archive) }

        _ = sym.supportFilterAll(archive)
        _ = sym.supportFormatAll(archive)
        if let passphrase, !passphrase.isEmpty, let addPass = sym.addPassphrase {
            _ = passphrase.withCString { addPass(archive, $0) }
        }

        let openRC = path.withCString { sym.openFilename(archive, $0, 65_536) }
        guard openRC >= archiveWarn else {
            throw mapArchiveError(archive, sym: sym, hasPassword: passphrase?.isEmpty == false)
        }

        var list: [InspectedEntry] = []
        var sawEncrypted = false
        var entryPtr: OpaquePointer?

        while true {
            let rc = sym.nextHeader(archive, &entryPtr)
            if rc == archiveEOF { break }
            if rc < archiveWarn {
                throw mapArchiveError(archive, sym: sym, hasPassword: passphrase?.isEmpty == false)
            }
            guard let entry = entryPtr else { continue }

            let rawDecoded = decodePathname(entry: entry, sym: sym)
            let hasTrailingSlash = rawDecoded.hasSuffix("/")
            let cleaned = rawDecoded.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if cleaned.isEmpty {
                _ = sym.readDataSkip(archive)
                continue
            }

            let ftype = sym.entryFiletype(entry) & S_IFMT
            let isDir = (ftype == S_IFDIR) || hasTrailingSlash
            let size = max(sym.entrySize(entry), 0)
            let entryEnc = (sym.entryIsEncrypted?(entry) ?? 0) != 0
            if entryEnc { sawEncrypted = true }

            list.append(
                InspectedEntry(
                    path: cleaned,
                    sizeBytes: size,
                    isDirectory: isDir,
                    isEncrypted: entryEnc
                )
            )
            _ = sym.readDataSkip(archive)
        }

        if let hasEncFn = sym.hasEncryptedEntries, hasEncFn(archive) > 0 {
            sawEncrypted = true
        }
        return (list, sawEncrypted)
    }

    public static func hasEncryptedEntries(path: String) -> Bool {
        do {
            let (_, encrypted) = try inspectArchive(path: path, passphrase: nil)
            return encrypted
        } catch ArchiveEngine.EngineError.passwordRequired, ArchiveEngine.EngineError.wrongPassword {
            return true
        } catch {
            return false
        }
    }

    // MARK: - Streaming Extraction (Full, Selective, or Single-File QuickLook)

    public static func extractArchiveStreaming(
        path: String,
        destinationDir: URL,
        onlyEntryPaths: Set<String>? = nil,
        totalUncompressedBytesHint: Int64 = 0,
        passphrase: String? = nil,
        token: ArchiveCancellationToken? = nil,
        onProgress: (@Sendable (Double, String) -> Void)? = nil
    ) throws {
        guard let sym = Symbols.shared else {
            throw ArchiveEngine.EngineError.unsupportedOrCorrupted("系统 libarchive 动态库不可用")
        }
        if token?.isCancelled == true { throw ArchiveEngine.EngineError.cancelled }

        guard let archive = sym.readNew() else {
            throw ArchiveEngine.EngineError.unsupportedOrCorrupted("无法初始化 libarchive 解压器")
        }
        defer { _ = sym.readFree(archive) }

        _ = sym.supportFilterAll(archive)
        _ = sym.supportFormatAll(archive)
        if let passphrase, !passphrase.isEmpty, let addPass = sym.addPassphrase {
            _ = passphrase.withCString { addPass(archive, $0) }
        }

        let openRC = path.withCString { sym.openFilename(archive, $0, 131_072) }
        guard openRC >= archiveWarn else {
            throw mapArchiveError(archive, sym: sym, hasPassword: passphrase?.isEmpty == false)
        }

        let rootCanonical = destinationDir.standardizedFileURL.path
        var entryPtr: OpaquePointer?
        var bytesWrittenTotal: Int64 = 0
        var entriesExtracted = 0
        var lastProgressTick: CFAbsoluteTime = 0

        let bufferSize = 131_072
        let rawBuffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { rawBuffer.deallocate() }

        while true {
            if token?.isCancelled == true { throw ArchiveEngine.EngineError.cancelled }

            let rc = sym.nextHeader(archive, &entryPtr)
            if rc == archiveEOF { break }
            if rc < archiveWarn {
                throw mapArchiveError(archive, sym: sym, hasPassword: passphrase?.isEmpty == false)
            }
            guard let entry = entryPtr else { continue }

            let rawPath = decodePathname(entry: entry, sym: sym)
            let hasTrailingSlash = rawPath.hasSuffix("/")
            let normalized = rawPath
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

            if normalized.isEmpty {
                _ = sym.readDataSkip(archive)
                continue
            }

            // Enforce path traversal defense on every entry
            let parts = normalized.split(separator: "/")
            if parts.contains("..") {
                throw ArchiveEngine.EngineError.securityViolation("拦截到路径穿越条目：\(normalized)")
            }

            if let filterSet = onlyEntryPaths {
                let matches = filterSet.contains(normalized) || filterSet.contains(where: { sel in
                    let cleanSel = sel.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    return normalized.hasPrefix(cleanSel + "/")
                })
                if !matches {
                    _ = sym.readDataSkip(archive)
                    continue
                }
            }

            if (sym.entryIsEncrypted?(entry) ?? 0) != 0 && (passphrase == nil || passphrase?.isEmpty == true) {
                throw ArchiveEngine.EngineError.passwordRequired
            }

            let targetURL = destinationDir.appendingPathComponent(normalized).standardizedFileURL
            guard targetURL.path == rootCanonical || targetURL.path.hasPrefix(rootCanonical + "/") else {
                throw ArchiveEngine.EngineError.securityViolation("目标路径越界已拦截：\(normalized)")
            }

            let ftype = sym.entryFiletype(entry) & S_IFMT
            let isDir = (ftype == S_IFDIR) || hasTrailingSlash

            if isDir {
                try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
                _ = sym.readDataSkip(archive)
            } else if ftype == S_IFLNK, let symlinkFn = sym.entrySymlink, let linkCStr = symlinkFn(entry) {
                let linkTarget = String(cString: linkCStr)
                let resolvedLink = targetURL.deletingLastPathComponent()
                    .appendingPathComponent(linkTarget)
                    .standardizedFileURL
                if resolvedLink.path.hasPrefix(rootCanonical + "/") {
                    try FileManager.default.createDirectory(
                        at: targetURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try? FileManager.default.removeItem(at: targetURL)
                    try FileManager.default.createSymbolicLink(atPath: targetURL.path, withDestinationPath: linkTarget)
                }
                _ = sym.readDataSkip(archive)
            } else {
                try FileManager.default.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                FileManager.default.createFile(atPath: targetURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: targetURL)
                var writeError: Error?

                while true {
                    if token?.isCancelled == true {
                        try? handle.close()
                        try? FileManager.default.removeItem(at: targetURL)
                        throw ArchiveEngine.EngineError.cancelled
                    }
                    let n = sym.readData(archive, rawBuffer, bufferSize)
                    if n == 0 { break }
                    if n < 0 {
                        writeError = mapArchiveError(archive, sym: sym, hasPassword: passphrase?.isEmpty == false)
                        break
                    }
                    let chunk = Data(bytesNoCopy: rawBuffer, count: n, deallocator: .none)
                    do {
                        try handle.write(contentsOf: chunk)
                    } catch {
                        writeError = ArchiveEngine.EngineError.extractionFailed(error.localizedDescription)
                        break
                    }

                    bytesWrittenTotal &+= Int64(n)
                    if bytesWrittenTotal > ArchiveEngine.maxAllowedUncompressedBytes {
                        try? handle.close()
                        throw ArchiveEngine.EngineError.securityViolation("解压体积超过 20 GB 安全上限，已紧急中止")
                    }

                    let now = CFAbsoluteTimeGetCurrent()
                    if let onProgress, now - lastProgressTick >= 0.04 {
                        lastProgressTick = now
                        let frac = totalUncompressedBytesHint > 0
                            ? min(0.98, Double(bytesWrittenTotal) / Double(totalUncompressedBytesHint))
                            : min(0.95, 0.1 + Double(entriesExtracted) * 0.02)
                        onProgress(frac, targetURL.lastPathComponent)
                    }
                }

                try? handle.close()
                if let writeError {
                    try? FileManager.default.removeItem(at: targetURL)
                    throw writeError
                }

                if let permFn = sym.entryPerm {
                    let perm = permFn(entry) & 0o777
                    if (perm & 0o111) != 0 {
                        _ = Darwin.chmod(targetURL.path, perm)
                    }
                }
            }

            entriesExtracted += 1
            let now = CFAbsoluteTimeGetCurrent()
            if let onProgress, now - lastProgressTick >= 0.04 {
                lastProgressTick = now
                let frac = totalUncompressedBytesHint > 0
                    ? min(0.99, Double(bytesWrittenTotal) / Double(totalUncompressedBytesHint))
                    : min(0.95, 0.1 + Double(entriesExtracted) * 0.03)
                onProgress(frac, targetURL.lastPathComponent)
            }
        }
    }

    // MARK: - Internal Helpers

    private static func decodePathname(entry: OpaquePointer, sym: Symbols) -> String {
        if let utf8Fn = sym.entryPathnameUTF8, let ptr = utf8Fn(entry) {
            let str = String(cString: ptr)
            if !str.isEmpty {
                if let repaired = ArchiveEngine.repairMojibakeFilename(str) {
                    return repaired
                }
                return str
            }
        }

        guard let rawPtr = sym.entryPathname(entry) else { return "" }
        let len = strlen(rawPtr)
        guard len > 0 else { return "" }
        let rawData = Data(bytes: rawPtr, count: len)

        if let utf8 = String(data: rawData, encoding: .utf8), !utf8.isEmpty {
            if let repaired = ArchiveEngine.repairMojibakeFilename(utf8) {
                return repaired
            }
            return utf8
        }

        // Direct GB18030 / GBK decode for Windows Chinese ZIP/RAR/7z headers
        let cfEnc = CFStringEncodings.GB_18030_2000
        let nsEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEnc.rawValue))
        let gbEncoding = String.Encoding(rawValue: nsEnc)
        if let gbk = String(data: rawData, encoding: gbEncoding), !gbk.isEmpty {
            return gbk
        }

        return String(cString: rawPtr)
    }

    private static func mapArchiveError(
        _ archive: OpaquePointer,
        sym: Symbols,
        hasPassword: Bool
    ) -> ArchiveEngine.EngineError {
        let msg: String
        if let errPtr = sym.errorString(archive) {
            msg = String(cString: errPtr)
        } else {
            msg = "未知归档格式或文件已损坏"
        }
        let lower = msg.lowercased()
        if lower.contains("passphrase") || lower.contains("password") || lower.contains("encrypted") || lower.contains("incorrect") {
            return hasPassword ? .wrongPassword : .passwordRequired
        }
        return .extractionFailed(msg)
    }
}
