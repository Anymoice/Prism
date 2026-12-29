import AppleArchive
import Foundation
import Observation
import System

public struct ArchiveEntryNode: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let fullPath: String
    public let isDirectory: Bool
    public let sizeBytes: Int64
    public var children: [ArchiveEntryNode]?
}

/// Thread-safe cancellation & active `Process` handle for long-running archive jobs.
public final class ArchiveCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var activeProcess: Process?
    public private(set) var isCancelled: Bool = false

    public init() {}

    public func bind(_ process: Process) {
        let shouldTerminate = lock.withLock { () -> Bool in
            if isCancelled { return true }
            activeProcess = process
            return false
        }
        if shouldTerminate, process.isRunning {
            process.terminate()
        }
    }

    public func cancel() {
        let proc = lock.withLock { () -> Process? in
            isCancelled = true
            return activeProcess
        }
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }
}

/// Observable progress & cancellation coordinator shared between `MenuBarHubView`, `PrismWorkspaceView`, and `ArchiveWorkspaceView`.
@MainActor
@Observable
public final class ArchiveJobProgress {
    public static let shared = ArchiveJobProgress()

    public private(set) var isRunning: Bool = false
    public private(set) var fractionCompleted: Double = 0.0
    public private(set) var statusText: String = ""
    private var activeToken: ArchiveCancellationToken?

    private init() {}

    public func beginJob(title: String) -> ArchiveCancellationToken {
        let token = ArchiveCancellationToken()
        activeToken = token
        isRunning = true
        fractionCompleted = 0.05
        statusText = title
        return token
    }

    public func update(fraction: Double, text: String? = nil) {
        fractionCompleted = min(max(fraction, 0.0), 1.0)
        if let text { statusText = text }
    }

    public func finishJob(finalText: String = "") {
        isRunning = false
        fractionCompleted = 1.0
        statusText = finalText
        activeToken = nil
    }

    public func cancelCurrentJob() {
        activeToken?.cancel()
        isRunning = false
        statusText = "已取消归档任务"
        activeToken = nil
    }
}

/// Native macOS 26+ Archive Inspection, Smart Anti-Scatter Extraction, Password-Protected ZIP Unlock & Create,
/// Selective Entry Extraction, Multi-Part `.001` Volume Reassembly, GBK Filename Repair, and Security Guard.
public enum ArchiveEngine {
    public enum ArchiveFormat: String, CaseIterable, Identifiable, Sendable {
        case zip = "ZIP (通用 / 支持密码加密)"
        case tarGz = "TAR.GZ"
        case tarXz = "TAR.XZ (高压缩率)"
        case sevenZip = "7Z (高压缩归档)"
        case aar = "AAR (Apple 原生极速归档)"

        public var id: String { rawValue }

        public var fileExtension: String {
            switch self {
            case .zip: return "zip"
            case .tarGz: return "tar.gz"
            case .tarXz: return "tar.xz"
            case .sevenZip: return "7z"
            case .aar: return "aar"
            }
        }
    }

    public enum EngineError: LocalizedError, Equatable {
        case unsupportedOrCorrupted(String)
        case passwordRequired
        case wrongPassword
        case cancelled
        case extractionFailed(String)
        case compressionFailed(String)
        case securityViolation(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedOrCorrupted(let msg): return "无法读取压缩包：\(msg)"
            case .passwordRequired: return "此压缩包受密码保护，请输入密码解锁"
            case .wrongPassword: return "压缩包密码错误，请重新输入"
            case .cancelled: return "操作已取消"
            case .extractionFailed(let msg): return "解压失败：\(msg)"
            case .compressionFailed(let msg): return "压缩打包失败：\(msg)"
            case .securityViolation(let msg): return "安全拦截：\(msg)"
            }
        }
    }

    // MARK: - Path Traversal & Zip Bomb Security Guard

    public static let maxAllowedEntries: Int = 100_000
    public static let maxAllowedUncompressedBytes: Int64 = 20 * 1024 * 1024 * 1024 // 20 GB
    public static let maxSafeCompressionRatio: Double = 120.0

    public static func validateEntriesSecurity(
        entries: [(path: String, size: Int64, isDir: Bool)],
        compressedArchiveBytes: Int64
    ) throws {
        if entries.count > maxAllowedEntries {
            throw EngineError.securityViolation("压缩包内文件数量异常（\(entries.count) 项），疑似解压炸弹已阻止")
        }

        var totalUncompressed: Int64 = 0
        for item in entries {
            let normalized = item.path.replacingOccurrences(of: "\\", with: "/")
            if normalized.hasPrefix("/") {
                throw EngineError.securityViolation("检测到绝对路径穿越风险：\(item.path)")
            }
            let components = normalized.split(separator: "/")
            if components.contains("..") {
                throw EngineError.securityViolation("检测到相对路径穿越风险（..）：\(item.path)")
            }
            totalUncompressed = totalUncompressed &+ max(item.size, 0)
            if totalUncompressed > maxAllowedUncompressedBytes {
                throw EngineError.securityViolation("压缩包解压总体积超过 20 GB 安全上限，疑似解压炸弹已阻止")
            }
        }

        if compressedArchiveBytes > 0 && totalUncompressed > 200 * 1024 * 1024 {
            let ratio = Double(totalUncompressed) / Double(compressedArchiveBytes)
            if ratio > maxSafeCompressionRatio {
                throw EngineError.securityViolation("压缩率异常（\(Int(ratio))x），疑似解压炸弹已阻止")
            }
        }
    }

    // MARK: - Multi-Part Split Volume Detection (`.001`, `.002`, ...)

    /// Detects `.001` / `.002` numeric split archive volumes in the same directory.
    public static func detectNumericSplitVolumes(for url: URL) -> [URL] {
        let ext = url.pathExtension
        guard ext.count == 3, ext.allSatisfy(\.isNumber) else { return [] }
        let stem = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent()
        var parts: [URL] = []
        for idx in 1...999 {
            let candidate = dir.appendingPathComponent(String(format: "%@.%03d", stem, idx))
            if FileManager.default.fileExists(atPath: candidate.path) {
                parts.append(candidate)
            } else if idx > 1 {
                break
            }
        }
        return parts.count >= 2 ? parts : []
    }

    private static func resolveWorkingArchiveURL(
        for url: URL,
        token: ArchiveCancellationToken?
    ) throws -> (workingURL: URL, isTemporaryCombined: Bool) {
        let parts = detectNumericSplitVolumes(for: url)
        guard parts.count >= 2 else { return (url, false) }

        let stem = url.deletingPathExtension().lastPathComponent
        let combined = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PrismCombined-\(UUID().uuidString.prefix(8))-\(stem)")
        FileManager.default.createFile(atPath: combined.path, contents: nil)
        guard let outHandle = try? FileHandle(forWritingTo: combined) else {
            return (url, false)
        }
        defer { try? outHandle.close() }

        for part in parts {
            if token?.isCancelled == true {
                try? FileManager.default.removeItem(at: combined)
                throw EngineError.cancelled
            }
            guard let inHandle = try? FileHandle(forReadingFrom: part) else { continue }
            defer { try? inHandle.close() }
            while autoreleasepool(invoking: {
                let chunk = (try? inHandle.read(upToCount: 4 * 1024 * 1024)) ?? nil
                if let chunk, !chunk.isEmpty {
                    try? outHandle.write(contentsOf: chunk)
                    return true
                }
                return false
            }) {}
        }
        return (combined, true)
    }

    // MARK: - Encrypted ZIP / 7z / RAR5 Inspection

    private static func findOptional7zzExecutable() -> String? {
        for path in ["/opt/homebrew/bin/7zz", "/usr/local/bin/7zz", "/opt/homebrew/bin/7z", "/usr/local/bin/7z"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    private static func findOptionalUnarExecutable() -> String? {
        for path in ["/opt/homebrew/bin/unar", "/usr/local/bin/unar"] {
            if FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    public static func isArchiveEncrypted(_ archiveURL: URL) -> Bool {
        if archiveURL.pathExtension.lowercased() == "aar" { return false }
        if LibArchiveCBridge.isAvailable && LibArchiveCBridge.hasEncryptedEntries(path: archiveURL.path) {
            return true
        }
        if archiveURL.pathExtension.lowercased() == "zip" {
            if let out = try? runProcess(executable: "/usr/bin/zipinfo", arguments: ["-l", archiveURL.path]) {
                for line in out.split(whereSeparator: \.isNewline) {
                    let s = String(line).trimmingCharacters(in: .whitespaces)
                    guard s.hasPrefix("-") || s.hasPrefix("d") else { continue }
                    let cols = s.split(whereSeparator: \.isWhitespace)
                    if cols.count >= 5 {
                        let attr = String(cols[4])
                        if attr.contains("T") || attr.contains("B") {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    // MARK: - Zero-Extract Tree Listing (libarchive C direct)

    public static func listEntries(in archiveURL: URL, password: String? = nil) async throws -> [ArchiveEntryNode] {
        try await Task.detached(priority: .userInitiated) {
            let (workingURL, isTemp) = try resolveWorkingArchiveURL(for: archiveURL, token: nil)
            defer { if isTemp { try? FileManager.default.removeItem(at: workingURL) } }

            if workingURL.pathExtension.lowercased() == "aar" {
                return try listAppleArchiveEntries(in: workingURL)
            }

            if LibArchiveCBridge.isAvailable {
                do {
                    let (entries, _) = try LibArchiveCBridge.inspectArchive(
                        path: workingURL.path,
                        passphrase: password
                    )
                    let rawItems = entries.map { (path: $0.path, size: $0.sizeBytes, isDir: $0.isDirectory) }
                    return buildHierarchy(from: rawItems)
                } catch EngineError.passwordRequired, EngineError.wrongPassword {
                    throw (password?.isEmpty == false) ? EngineError.wrongPassword : EngineError.passwordRequired
                } catch {
                    // Fallback to system tar if an exotic filter requires external tool
                }
            }

            let output = try runProcess(
                executable: "/usr/bin/tar",
                arguments: ["-tvf", workingURL.path]
            )
            let rawItems = parseTarVerboseListing(output)
            return buildHierarchy(from: rawItems)
        }.value
    }

    private static func inspectRawEntries(
        workingURL: URL,
        password: String?,
        token: ArchiveCancellationToken?
    ) throws -> [(path: String, size: Int64, isDir: Bool)] {
        if LibArchiveCBridge.isAvailable,
           let (entries, _) = try? LibArchiveCBridge.inspectArchive(path: workingURL.path, passphrase: password),
           !entries.isEmpty {
            return entries.map { (path: $0.path, size: $0.sizeBytes, isDir: $0.isDirectory) }
        }
        let verboseOut = (try? runProcess(executable: "/usr/bin/tar", arguments: ["-tvf", workingURL.path], token: token)) ?? ""
        return parseTarVerboseListing(verboseOut)
    }

    // MARK: - Smart Anti-Scatter Extraction (With Progress, Cancel & Password Support)

    public static func extractSmartly(
        archiveURL: URL,
        destinationParent: URL? = nil,
        password: String? = nil
    ) async throws -> URL {
        let token = await ArchiveJobProgress.shared.beginJob(title: "正在解压 \(archiveURL.lastPathComponent)...")
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let (workingURL, isTemp) = try resolveWorkingArchiveURL(for: archiveURL, token: token)
                defer { if isTemp { try? FileManager.default.removeItem(at: workingURL) } }

                let parent = destinationParent ?? archiveURL.deletingLastPathComponent()
                let baseName = archiveBaseName(for: workingURL)

                if workingURL.pathExtension.lowercased() == "aar" {
                    let targetDir = uniqueDestinationURL(in: parent, preferredName: baseName)
                    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                    try extractAppleArchive(from: workingURL, to: targetDir)
                    return targetDir
                }

                if isArchiveEncrypted(workingURL) && (password == nil || password?.isEmpty == true) {
                    throw EngineError.passwordRequired
                }

                let parsedEntries = try inspectRawEntries(workingURL: workingURL, password: password, token: token)
                let compressedSize = (try? FileManager.default.attributesOfItem(atPath: workingURL.path)[.size] as? Int64) ?? 0
                try validateEntriesSecurity(entries: parsedEntries, compressedArchiveBytes: compressedSize)
                let totalEntries = max(parsedEntries.count, 1)
                let totalBytes = parsedEntries.reduce(Int64(0)) { $0 &+ max($1.size, 0) }

                let topLevelNames = Set(
                    parsedEntries
                        .map { $0.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
                        .filter { !$0.isEmpty && !$0.hasPrefix("__MACOSX") && $0 != ".DS_Store" }
                        .compactMap { $0.split(separator: "/").first.map(String.init) }
                )

                let extractTarget: URL
                let singleRootName = topLevelNames.count == 1 ? topLevelNames.first : nil

                if let singleRootName {
                    let candidate = parent.appendingPathComponent(singleRootName)
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        extractTarget = uniqueDestinationURL(in: parent, preferredName: baseName)
                        try FileManager.default.createDirectory(at: extractTarget, withIntermediateDirectories: true)
                    } else {
                        extractTarget = parent
                    }
                } else {
                    extractTarget = uniqueDestinationURL(in: parent, preferredName: baseName)
                    try FileManager.default.createDirectory(at: extractTarget, withIntermediateDirectories: true)
                }

                try executeExtraction(
                    workingURL: workingURL,
                    extractTarget: extractTarget,
                    selectedPaths: nil,
                    password: password,
                    totalExpectedEntries: totalEntries,
                    totalExpectedBytes: totalBytes,
                    token: token
                )

                let finalResultURL: URL
                if let singleRootName, extractTarget == parent {
                    finalResultURL = parent.appendingPathComponent(singleRootName)
                } else {
                    finalResultURL = extractTarget
                }

                repairGarbledFilenamesIfNeeded(under: finalResultURL)
                return finalResultURL
            }.value
            await ArchiveJobProgress.shared.finishJob(finalText: "已解压 \(result.lastPathComponent)")
            return result
        } catch {
            await ArchiveJobProgress.shared.finishJob()
            throw error
        }
    }

    // MARK: - Selective Multi-Entry Extraction

    public static func extractSelectedEntries(
        archiveURL: URL,
        entryPaths: [String],
        destinationDir: URL,
        password: String? = nil
    ) async throws -> URL {
        guard !entryPaths.isEmpty else { return destinationDir }
        let token = await ArchiveJobProgress.shared.beginJob(title: "正在局部解压 \(entryPaths.count) 项...")
        do {
            let out = try await Task.detached(priority: .userInitiated) {
                let (workingURL, isTemp) = try resolveWorkingArchiveURL(for: archiveURL, token: token)
                defer { if isTemp { try? FileManager.default.removeItem(at: workingURL) } }

                if isArchiveEncrypted(workingURL) && (password == nil || password?.isEmpty == true) {
                    throw EngineError.passwordRequired
                }
                let pseudoEntries = entryPaths.map { (path: $0, size: Int64(0), isDir: false) }
                try validateEntriesSecurity(entries: pseudoEntries, compressedArchiveBytes: 0)
                try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

                try executeExtraction(
                    workingURL: workingURL,
                    extractTarget: destinationDir,
                    selectedPaths: entryPaths,
                    password: password,
                    totalExpectedEntries: max(entryPaths.count, 1),
                    totalExpectedBytes: 0,
                    token: token
                )
                repairGarbledFilenamesIfNeeded(under: destinationDir)
                return destinationDir
            }.value
            await ArchiveJobProgress.shared.finishJob(finalText: "已局部解压 \(entryPaths.count) 项")
            return out
        } catch {
            await ArchiveJobProgress.shared.finishJob()
            throw error
        }
    }

    private static func executeExtraction(
        workingURL: URL,
        extractTarget: URL,
        selectedPaths: [String]?,
        password: String?,
        totalExpectedEntries: Int,
        totalExpectedBytes: Int64,
        token: ArchiveCancellationToken
    ) throws {
        // Primary path: Zero-subprocess native libarchive C streaming engine
        if LibArchiveCBridge.isAvailable {
            do {
                let filterSet = selectedPaths.map(Set.init)
                try LibArchiveCBridge.extractArchiveStreaming(
                    path: workingURL.path,
                    destinationDir: extractTarget,
                    onlyEntryPaths: filterSet,
                    totalUncompressedBytesHint: totalExpectedBytes,
                    passphrase: password,
                    token: token,
                    onProgress: { frac, fileName in
                        Task { @MainActor in
                            ArchiveJobProgress.shared.update(fraction: frac, text: "正在解压 \(fileName)")
                        }
                    }
                )
                return
            } catch EngineError.cancelled {
                throw EngineError.cancelled
            } catch let EngineError.securityViolation(reason) {
                throw EngineError.securityViolation(reason)
            } catch EngineError.passwordRequired, EngineError.wrongPassword {
                // If ZIP/7z/RAR encrypted with an algorithm libarchive couldn't decrypt (e.g. AES-256 7z/RAR5),
                // allow falling through ONLY when a password IS provided so 7zz/unar/unzip can decrypt it;
                // otherwise immediately request password from user.
                if password == nil || password?.isEmpty == true {
                    throw EngineError.passwordRequired
                }
            } catch {
                // Fall through to specialized password/CLI tools if a proprietary encrypted 7z/RAR5 header requires 7zz/unar/unzip
            }
        }

        let ext = workingURL.pathExtension.lowercased()
        if let pwd = password, !pwd.isEmpty, (ext == "7z" || ext == "rar") {
            if let sevenZ = findOptional7zzExecutable() {
                var args = ["x", "-y", "-p\(pwd)", "-o\(extractTarget.path)", workingURL.path]
                if let selectedPaths, !selectedPaths.isEmpty {
                    args.append(contentsOf: selectedPaths)
                }
                _ = try runStreamingProcess(
                    executable: sevenZ,
                    arguments: args,
                    totalLinesEstimate: totalExpectedEntries,
                    token: token
                )
                return
            } else if let unar = findOptionalUnarExecutable() {
                var args = ["-f", "-p", pwd, "-o", extractTarget.path, workingURL.path]
                if let selectedPaths, !selectedPaths.isEmpty {
                    args.append(contentsOf: selectedPaths)
                }
                _ = try runStreamingProcess(
                    executable: unar,
                    arguments: args,
                    totalLinesEstimate: totalExpectedEntries,
                    token: token
                )
                return
            }
        }

        if let pwd = password, !pwd.isEmpty, ext == "zip" {
            var args = ["-o", "-P", pwd, workingURL.path]
            if let selectedPaths, !selectedPaths.isEmpty {
                args.append(contentsOf: selectedPaths)
            }
            args.append(contentsOf: ["-d", extractTarget.path])
            do {
                _ = try runStreamingProcess(
                    executable: "/usr/bin/unzip",
                    arguments: args,
                    totalLinesEstimate: totalExpectedEntries,
                    token: token
                )
            } catch let EngineError.extractionFailed(msg) {
                if msg.localizedCaseInsensitiveContains("incorrect password") || msg.localizedCaseInsensitiveContains("password") {
                    throw EngineError.wrongPassword
                }
                throw EngineError.extractionFailed(msg)
            }
        } else {
            var args = ["-xvf", workingURL.path, "-C", extractTarget.path]
            if let selectedPaths, !selectedPaths.isEmpty {
                args.append(contentsOf: selectedPaths)
            }
            do {
                _ = try runStreamingProcess(
                    executable: "/usr/bin/tar",
                    arguments: args,
                    totalLinesEstimate: totalExpectedEntries,
                    token: token
                )
            } catch let EngineError.extractionFailed(msg) {
                let lower = msg.lowercased()
                if lower.contains("passphrase") || lower.contains("encrypted") || lower.contains("password") {
                    throw (password?.isEmpty == false) ? EngineError.wrongPassword : EngineError.passwordRequired
                }
                throw EngineError.extractionFailed(msg)
            }
        }
    }

    // MARK: - Single Entry On-Demand Extraction (For Spacebar QuickLook & Direct Preview)

    public static func extractSingleEntry(
        archiveURL: URL,
        entryPath: String,
        password: String? = nil
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let cleanEntry = entryPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let pseudo = [(path: cleanEntry, size: Int64(0), isDir: false)]
            try validateEntriesSecurity(entries: pseudo, compressedArchiveBytes: 0)

            let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("PrismArchivePreview-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

            if LibArchiveCBridge.isAvailable {
                do {
                    try LibArchiveCBridge.extractArchiveStreaming(
                        path: archiveURL.path,
                        destinationDir: scratch,
                        onlyEntryPaths: [cleanEntry],
                        passphrase: password
                    )
                    let candidate = scratch.appendingPathComponent(cleanEntry)
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        return candidate
                    }
                } catch EngineError.passwordRequired, EngineError.wrongPassword {
                    throw (password?.isEmpty == false) ? EngineError.wrongPassword : EngineError.passwordRequired
                } catch {
                    // Fall back to CLI tool below
                }
            }

            if let pwd = password, !pwd.isEmpty, archiveURL.pathExtension.lowercased() == "zip" {
                _ = try runProcess(
                    executable: "/usr/bin/unzip",
                    arguments: ["-o", "-P", pwd, archiveURL.path, cleanEntry, "-d", scratch.path]
                )
            } else {
                _ = try runProcess(
                    executable: "/usr/bin/tar",
                    arguments: ["-xf", archiveURL.path, "-C", scratch.path, cleanEntry]
                )
            }
            return scratch.appendingPathComponent(cleanEntry)
        }.value
    }

    // MARK: - Clean & Encrypted Compression (Stripping .DS_Store & __MACOSX)

    public static func createCleanArchive(
        sources: [URL],
        destinationURL: URL,
        format: ArchiveFormat,
        stripMacMetadata: Bool = true,
        password: String? = nil
    ) async throws {
        guard !sources.isEmpty else { return }
        let token = await ArchiveJobProgress.shared.beginJob(title: "正在打包 \(destinationURL.lastPathComponent)...")
        do {
            try await Task.detached(priority: .userInitiated) {
                try? FileManager.default.removeItem(at: destinationURL)
                switch format {
                case .aar:
                    guard let first = sources.first else { return }
                    try compressAppleArchive(sourceDirectory: first, destinationURL: destinationURL)

                case .zip:
                    if let pwd = password, !pwd.isEmpty {
                        let parent = sources[0].deletingLastPathComponent()
                        var args = ["-r", "-q", "-P", pwd, destinationURL.path]
                        for src in sources {
                            args.append(src.lastPathComponent)
                        }
                        if stripMacMetadata {
                            args.append(contentsOf: ["-x", "*.DS_Store", "*__MACOSX*", "*/._*", "._*"])
                        }
                        _ = try runProcess(
                            executable: "/usr/bin/zip",
                            arguments: args,
                            workingDirectory: parent,
                            environment: stripMacMetadata ? ["COPYFILE_DISABLE": "1"] : [:],
                            token: token
                        )
                    } else if sources.count == 1, sources[0].hasDirectoryPath {
                        var args = ["-c", "-k", "--sequesterRsrc", "--keepParent"]
                        if stripMacMetadata {
                            args.removeAll { $0 == "--sequesterRsrc" }
                            args.append("--norsrc")
                        }
                        args.append(contentsOf: [sources[0].path, destinationURL.path])
                        _ = try runProcess(
                            executable: "/usr/bin/ditto",
                            arguments: args,
                            environment: stripMacMetadata ? ["COPYFILE_DISABLE": "1"] : [:],
                            token: token
                        )
                    } else {
                        let parent = sources[0].deletingLastPathComponent()
                        var args = ["-a", "-cf", destinationURL.path, "-C", parent.path]
                        if stripMacMetadata {
                            args.append(contentsOf: ["--exclude", ".DS_Store", "--exclude", "__MACOSX", "--exclude", "._*"])
                        }
                        for src in sources {
                            args.append(src.lastPathComponent)
                        }
                        _ = try runProcess(
                            executable: "/usr/bin/tar",
                            arguments: args,
                            environment: stripMacMetadata ? ["COPYFILE_DISABLE": "1"] : [:],
                            token: token
                        )
                    }

                case .tarGz:
                    let parent = sources[0].deletingLastPathComponent()
                    var args = ["-czf", destinationURL.path, "-C", parent.path]
                    if stripMacMetadata {
                        args.append(contentsOf: ["--exclude", ".DS_Store", "--exclude", "__MACOSX", "--exclude", "._*"])
                    }
                    for src in sources {
                        args.append(src.lastPathComponent)
                    }
                    _ = try runProcess(
                        executable: "/usr/bin/tar",
                        arguments: args,
                        environment: stripMacMetadata ? ["COPYFILE_DISABLE": "1"] : [:],
                        token: token
                    )

                case .tarXz:
                    let parent = sources[0].deletingLastPathComponent()
                    var args = ["-cJf", destinationURL.path, "-C", parent.path]
                    if stripMacMetadata {
                        args.append(contentsOf: ["--exclude", ".DS_Store", "--exclude", "__MACOSX", "--exclude", "._*"])
                    }
                    for src in sources {
                        args.append(src.lastPathComponent)
                    }
                    _ = try runProcess(
                        executable: "/usr/bin/tar",
                        arguments: args,
                        environment: stripMacMetadata ? ["COPYFILE_DISABLE": "1"] : [:],
                        token: token
                    )

                case .sevenZip:
                    let parent = sources[0].deletingLastPathComponent()
                    if let pwd = password, !pwd.isEmpty, let sevenZ = findOptional7zzExecutable() {
                        var args = ["a", "-t7z", "-p\(pwd)", "-mhe=on", destinationURL.path]
                        for src in sources {
                            args.append(src.lastPathComponent)
                        }
                        if stripMacMetadata {
                            args.append(contentsOf: ["-xr!.DS_Store", "-xr!__MACOSX", "-xr!._*"])
                        }
                        _ = try runProcess(
                            executable: sevenZ,
                            arguments: args,
                            workingDirectory: parent,
                            environment: stripMacMetadata ? ["COPYFILE_DISABLE": "1"] : [:],
                            token: token
                        )
                    } else {
                        var args = ["--format", "7zip", "-cf", destinationURL.path, "-C", parent.path]
                        if stripMacMetadata {
                            args.append(contentsOf: ["--exclude", ".DS_Store", "--exclude", "__MACOSX", "--exclude", "._*"])
                        }
                        for src in sources {
                            args.append(src.lastPathComponent)
                        }
                        _ = try runProcess(
                            executable: "/usr/bin/tar",
                            arguments: args,
                            environment: stripMacMetadata ? ["COPYFILE_DISABLE": "1"] : [:],
                            token: token
                        )
                    }
                }
            }.value
            await ArchiveJobProgress.shared.finishJob(finalText: "已完成打包 \(destinationURL.lastPathComponent)")
        } catch {
            await ArchiveJobProgress.shared.finishJob()
            throw error
        }
    }

    // MARK: - Native AppleArchive (.aar) Streaming Implementation

    private static func listAppleArchiveEntries(in archiveURL: URL) throws -> [ArchiveEntryNode] {
        guard let readFileStream = ArchiveByteStream.fileStream(
            path: FilePath(archiveURL.path),
            mode: .readOnly,
            options: [],
            permissions: FilePermissions(rawValue: 0o644)
        ) else {
            throw EngineError.unsupportedOrCorrupted("无法打开 AAR 文件流")
        }
        defer { try? readFileStream.close() }

        guard let decompressStream = ArchiveByteStream.decompressionStream(readingFrom: readFileStream) else {
            throw EngineError.unsupportedOrCorrupted("无法初始化 AppleArchive 解压流")
        }
        defer { try? decompressStream.close() }

        guard let decodeStream = ArchiveStream.decodeStream(readingFrom: decompressStream) else {
            throw EngineError.unsupportedOrCorrupted("无法解码 AAR 归档头")
        }
        defer { try? decodeStream.close() }

        var rawItems: [(path: String, size: Int64, isDir: Bool)] = []
        while let header = try decodeStream.readHeader() {
            if let pathField = header.field(forKey: ArchiveHeader.FieldKey("PAT")),
               case .string(let entryPayload) = pathField {
                var size: Int64 = 0
                if let sizeField = header.field(forKey: ArchiveHeader.FieldKey("SIZ")),
                   case .uint(let bytesPayload) = sizeField {
                    size = Int64(bytesPayload.value)
                }
                var isDir = false
                if let typeField = header.field(forKey: ArchiveHeader.FieldKey("TYP")),
                   case .uint(let typPayload) = typeField {
                    isDir = (typPayload.value == UInt64(UnicodeScalar("D").value))
                }
                rawItems.append((entryPayload.value, size, isDir))
            }
        }
        return buildHierarchy(from: rawItems)
    }

    private static func extractAppleArchive(from archiveURL: URL, to destinationDir: URL) throws {
        guard let readStream = ArchiveByteStream.fileStream(
            path: FilePath(archiveURL.path),
            mode: .readOnly,
            options: [],
            permissions: FilePermissions(rawValue: 0o644)
        ) else { throw EngineError.extractionFailed("无法打开 AAR 文件") }
        defer { try? readStream.close() }

        guard let decomp = ArchiveByteStream.decompressionStream(readingFrom: readStream) else {
            throw EngineError.extractionFailed("无法解压 AAR 数据流")
        }
        defer { try? decomp.close() }

        guard let decode = ArchiveStream.decodeStream(readingFrom: decomp) else {
            throw EngineError.extractionFailed("无法解码 AAR 条目")
        }
        defer { try? decode.close() }

        guard let extract = ArchiveStream.extractStream(
            extractingTo: FilePath(destinationDir.path),
            flags: [.ignoreOperationNotPermitted]
        ) else {
            throw EngineError.extractionFailed("无法写入目标解压目录")
        }
        defer { try? extract.close() }

        _ = try ArchiveStream.process(readingFrom: decode, writingTo: extract)
    }

    private static func compressAppleArchive(sourceDirectory: URL, destinationURL: URL) throws {
        guard let writeStream = ArchiveByteStream.fileStream(
            path: FilePath(destinationURL.path),
            mode: .writeOnly,
            options: [.create, .truncate],
            permissions: FilePermissions(rawValue: 0o644)
        ) else { throw EngineError.compressionFailed("无法创建目标 AAR 文件") }
        defer { try? writeStream.close() }

        guard let compressStream = ArchiveByteStream.compressionStream(
            using: .lzfse,
            writingTo: writeStream
        ) else { throw EngineError.compressionFailed("无法初始化 LZFSE 硬件压缩流") }
        defer { try? compressStream.close() }

        guard let encodeStream = ArchiveStream.encodeStream(writingTo: compressStream) else {
            throw EngineError.compressionFailed("无法初始化 AAR 编码流")
        }
        defer { try? encodeStream.close() }

        guard let keySet = ArchiveHeader.FieldKeySet("TYP,PAT,LNK,DEV,DAT,UID,GID,MOD,FLG,MTM,BTM,CTM") else {
            throw EngineError.compressionFailed("无效的字段集")
        }
        try encodeStream.writeDirectoryContents(
            archiveFrom: FilePath(sourceDirectory.path),
            keySet: keySet
        )
    }

    // MARK: - Helpers & GBK Filename Repair

    public static func repairMojibakeFilename(_ garbled: String) -> String? {
        guard let rawBytes = garbled.data(using: .isoLatin1) else { return nil }
        if UTF8Validator.isValidUTF8(rawBytes) { return nil }
        let cfEnc = CFStringEncodings.GB_18030_2000
        let nsEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cfEnc.rawValue))
        let encoding = String.Encoding(rawValue: nsEnc)
        if let decoded = String(data: rawBytes, encoding: encoding), !decoded.isEmpty, decoded != garbled {
            return decoded
        }
        return nil
    }

    private static func repairGarbledFilenamesIfNeeded(under directory: URL) {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        let allURLs = (enumerator.allObjects as? [URL] ?? []).sorted { $0.path.count > $1.path.count }
        for url in allURLs {
            if let repairedName = repairMojibakeFilename(url.lastPathComponent) {
                let target = url.deletingLastPathComponent().appendingPathComponent(repairedName)
                if !FileManager.default.fileExists(atPath: target.path) {
                    try? FileManager.default.moveItem(at: url, to: target)
                }
            }
        }
    }

    private enum UTF8Validator {
        static func isValidUTF8(_ data: Data) -> Bool {
            String(data: data, encoding: .utf8) != nil && data.allSatisfy { $0 < 0x80 }
        }
    }

    internal static func parseTarVerboseListing(_ output: String) -> [(path: String, size: Int64, isDir: Bool)] {
        var items: [(path: String, size: Int64, isDir: Bool)] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let text = String(line).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            let isDir = text.first == "d" || text.hasSuffix("/")
            let tokens = text.split(whereSeparator: \.isWhitespace)
            guard tokens.count >= 9 else { continue }
            let size = Int64(tokens[4]) ?? 0
            let path = tokens.dropFirst(8).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !path.isEmpty else { continue }
            items.append((path, size, isDir))
        }
        return items
    }

    public static func buildHierarchy(from flat: [(path: String, size: Int64, isDir: Bool)]) -> [ArchiveEntryNode] {
        final class BuilderNode {
            let name: String
            let fullPath: String
            var isDir: Bool
            var size: Int64
            var childrenMap: [String: BuilderNode] = [:]

            init(name: String, fullPath: String, isDir: Bool, size: Int64) {
                self.name = name
                self.fullPath = fullPath
                self.isDir = isDir
                self.size = size
            }

            func toNode() -> ArchiveEntryNode {
                let sortedKids = childrenMap.values
                    .sorted { lhs, rhs in
                        if lhs.isDir != rhs.isDir { return lhs.isDir && !rhs.isDir }
                        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                    }
                    .map { $0.toNode() }
                let totalSize = isDir ? sortedKids.reduce(Int64(0)) { $0 + $1.sizeBytes } : size
                return ArchiveEntryNode(
                    id: fullPath,
                    name: name,
                    fullPath: fullPath,
                    isDirectory: isDir,
                    sizeBytes: totalSize,
                    children: sortedKids.isEmpty ? nil : sortedKids
                )
            }
        }

        let root = BuilderNode(name: "/", fullPath: "", isDir: true, size: 0)
        for entry in flat {
            let components = entry.path.split(separator: "/").map(String.init)
            guard !components.isEmpty else { continue }
            var cursor = root
            var runningPath = ""
            for (idx, part) in components.enumerated() {
                runningPath = runningPath.isEmpty ? part : "\(runningPath)/\(part)"
                let isLast = (idx == components.count - 1)
                if let existing = cursor.childrenMap[part] {
                    if isLast && entry.isDir { existing.isDir = true }
                    if isLast && !entry.isDir { existing.size = entry.size }
                    cursor = existing
                } else {
                    let created = BuilderNode(
                        name: part,
                        fullPath: runningPath,
                        isDir: isLast ? entry.isDir : true,
                        size: isLast ? entry.size : 0
                    )
                    cursor.childrenMap[part] = created
                    cursor = created
                }
            }
        }

        return root.toNode().children ?? []
    }

    private static func archiveBaseName(for url: URL) -> String {
        let filename = url.lastPathComponent
        for compound in [".tar.gz", ".tar.bz2", ".tar.xz"] where filename.lowercased().hasSuffix(compound) {
            return String(filename.dropLast(compound.count))
        }
        return url.deletingPathExtension().lastPathComponent
    }

    private static func uniqueDestinationURL(in parent: URL, preferredName: String) -> URL {
        var candidate = parent.appendingPathComponent(preferredName)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = parent.appendingPathComponent("\(preferredName) \(suffix)")
            suffix += 1
        }
        return candidate
    }

    private static func runProcess(
        executable: String,
        arguments: [String],
        workingDirectory: URL? = nil,
        environment: [String: String] = [:],
        token: ArchiveCancellationToken? = nil
    ) throws -> String {
        if token?.isCancelled == true { throw EngineError.cancelled }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if let workingDirectory {
            proc.currentDirectoryURL = workingDirectory
        }
        if !environment.isEmpty {
            var merged = ProcessInfo.processInfo.environment
            for (k, v) in environment { merged[k] = v }
            proc.environment = merged
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        token?.bind(proc)
        proc.waitUntilExit()

        if token?.isCancelled == true { throw EngineError.cancelled }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        if proc.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw EngineError.extractionFailed(errText)
        }
        return String(data: outData, encoding: .utf8) ?? String(data: outData, encoding: .isoLatin1) ?? ""
    }

    private final class StreamProgressAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var processedLines: Int = 0
        private var errChunks = Data()
        private let totalEstimate: Int

        init(totalEstimate: Int) {
            self.totalEstimate = max(totalEstimate, 1)
        }

        func record(data: Data, isError: Bool) -> Double? {
            guard !data.isEmpty else { return nil }
            let newlines = data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
            return lock.withLock {
                if isError { errChunks.append(data) }
                processedLines += max(newlines, 1)
                return min(0.1 + 0.85 * (Double(processedLines) / Double(totalEstimate)), 0.96)
            }
        }

        func collectedErrorData() -> Data {
            lock.withLock { errChunks }
        }
    }

    private static func runStreamingProcess(
        executable: String,
        arguments: [String],
        totalLinesEstimate: Int,
        token: ArchiveCancellationToken
    ) throws -> String {
        if token.isCancelled { throw EngineError.cancelled }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let accumulator = StreamProgressAccumulator(totalEstimate: totalLinesEstimate)

        outPipe.fileHandleForReading.readabilityHandler = { h in
            if let fraction = accumulator.record(data: h.availableData, isError: false) {
                Task { @MainActor in
                    ArchiveJobProgress.shared.update(fraction: fraction)
                }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            if let fraction = accumulator.record(data: h.availableData, isError: true) {
                Task { @MainActor in
                    ArchiveJobProgress.shared.update(fraction: fraction)
                }
            }
        }

        try proc.run()
        token.bind(proc)
        proc.waitUntilExit()

        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil

        if token.isCancelled { throw EngineError.cancelled }
        if proc.terminationStatus != 0 {
            let finalErr = accumulator.collectedErrorData() + errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: finalErr, encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw EngineError.extractionFailed(errText)
        }
        return ""
    }
}
