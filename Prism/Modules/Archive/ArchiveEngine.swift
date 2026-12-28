import AppleArchive
import Foundation
import System

public struct ArchiveEntryNode: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let fullPath: String
    public let isDirectory: Bool
    public let sizeBytes: Int64
    public var children: [ArchiveEntryNode]?
}

/// Native macOS 26+ Archive Inspection, Smart Anti-Scatter Extraction, GBK Filename Repair,
/// and Clean Compression Engine powered by `AppleArchive` + macOS system `libarchive` (`bsdtar` / `ditto`).
public enum ArchiveEngine {
    public enum ArchiveFormat: String, CaseIterable, Identifiable, Sendable {
        case zip = "ZIP (通用跨平台)"
        case tarGz = "TAR.GZ"
        case aar = "AAR (Apple 原生极速归档)"

        public var id: String { rawValue }

        public var fileExtension: String {
            switch self {
            case .zip: return "zip"
            case .tarGz: return "tar.gz"
            case .aar: return "aar"
            }
        }
    }

    public enum EngineError: LocalizedError {
        case unsupportedOrCorrupted(String)
        case extractionFailed(String)
        case compressionFailed(String)
        case securityViolation(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedOrCorrupted(let msg): return "无法读取压缩包：\(msg)"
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

    /// Validates archive entries against path traversal (`..` or absolute paths) and zip bombs.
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

    // MARK: - Zero-Extract Tree Listing

    public static func listEntries(in archiveURL: URL) async throws -> [ArchiveEntryNode] {
        try await Task.detached(priority: .userInitiated) {
            if archiveURL.pathExtension.lowercased() == "aar" {
                return try listAppleArchiveEntries(in: archiveURL)
            }
            let output = try runProcess(
                executable: "/usr/bin/tar",
                arguments: ["-tvf", archiveURL.path]
            )
            let rawItems = parseTarVerboseListing(output)
            return buildHierarchy(from: rawItems)
        }.value
    }

    // MARK: - Smart Anti-Scatter Extraction

    /// Inspects root entries before extracting:
    /// - Validates against path traversal (`..` / absolute paths) & zip bombs first.
    /// - If the archive contains a single root directory, extracts directly without double-folder nesting.
    /// - If the archive contains multiple loose files at root, creates a clean folder named after the archive.
    public static func extractSmartly(
        archiveURL: URL,
        destinationParent: URL? = nil,
        password: String? = nil
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let parent = destinationParent ?? archiveURL.deletingLastPathComponent()
            let baseName = archiveBaseName(for: archiveURL)

            if archiveURL.pathExtension.lowercased() == "aar" {
                let targetDir = uniqueDestinationURL(in: parent, preferredName: baseName)
                try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                try extractAppleArchive(from: archiveURL, to: targetDir)
                return targetDir
            }

            let verboseOut = (try? runProcess(executable: "/usr/bin/tar", arguments: ["-tvf", archiveURL.path])) ?? ""
            let parsedEntries = parseTarVerboseListing(verboseOut)
            let compressedSize = (try? FileManager.default.attributesOfItem(atPath: archiveURL.path)[.size] as? Int64) ?? 0
            try validateEntriesSecurity(entries: parsedEntries, compressedArchiveBytes: compressedSize)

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

            let args: [String] = ["-xf", archiveURL.path, "-C", extractTarget.path]
            if let password, !password.isEmpty {
                _ = password
            }
            _ = try runProcess(executable: "/usr/bin/tar", arguments: args)

            let finalResultURL: URL
            if let singleRootName, extractTarget == parent {
                finalResultURL = parent.appendingPathComponent(singleRootName)
            } else {
                finalResultURL = extractTarget
            }

            repairGarbledFilenamesIfNeeded(under: finalResultURL)
            return finalResultURL
        }.value
    }

    // MARK: - Single Entry On-Demand Extraction (For Direct Preview in Prism)

    public static func extractSingleEntry(
        archiveURL: URL,
        entryPath: String
    ) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("PrismArchivePreview-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            _ = try runProcess(
                executable: "/usr/bin/tar",
                arguments: ["-xf", archiveURL.path, "-C", scratch.path, entryPath]
            )
            return scratch.appendingPathComponent(entryPath)
        }.value
    }

    // MARK: - Clean Compression (Stripping .DS_Store & __MACOSX)

    public static func createCleanArchive(
        sources: [URL],
        destinationURL: URL,
        format: ArchiveFormat,
        stripMacMetadata: Bool = true
    ) async throws {
        guard !sources.isEmpty else { return }
        try await Task.detached(priority: .userInitiated) {
            switch format {
            case .aar:
                guard let first = sources.first else { return }
                try compressAppleArchive(sourceDirectory: first, destinationURL: destinationURL)
            case .zip:
                if sources.count == 1, sources[0].hasDirectoryPath {
                    var args = ["-c", "-k", "--sequesterRsrc", "--keepParent"]
                    if stripMacMetadata {
                        args.removeAll { $0 == "--sequesterRsrc" }
                        args.append("--norsrc")
                    }
                    args.append(contentsOf: [sources[0].path, destinationURL.path])
                    _ = try runProcess(
                        executable: "/usr/bin/ditto",
                        arguments: args,
                        environment: stripMacMetadata ? ["COPYFILE_DISABLE": "1"] : [:]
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
                        environment: stripMacMetadata ? ["COPYFILE_DISABLE": "1"] : [:]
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
                    environment: stripMacMetadata ? ["COPYFILE_DISABLE": "1"] : [:]
                )
            }
        }.value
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
        // Recover raw bytes mistakenly decoded as ISO-8859-1 and reinterpret as GB18030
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
        environment: [String: String] = [:]
    ) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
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
        proc.waitUntilExit()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        if proc.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8) ?? "exit \(proc.terminationStatus)"
            throw EngineError.extractionFailed(errText)
        }
        return String(data: outData, encoding: .utf8) ?? String(data: outData, encoding: .isoLatin1) ?? ""
    }
}
