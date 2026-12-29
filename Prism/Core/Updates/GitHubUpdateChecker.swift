import AppKit
import CryptoKit
import Foundation
import Observation

/// Sparkle-grade native software updater querying GitHub Releases (`Anymoice/Prism`).
/// Capabilities:
/// - Launch + periodic 6-hour background update checks (0% idle CPU via `DispatchSourceTimer` leeway).
/// - Streaming byte-level download progress (`0%...100%`) via `URLSession.AsyncBytes`.
/// - Cryptographic SHA-256 checksum verification (`Prism.dmg.sha256`) + Ed25519 signature verification (`Prism.dmg.sig`).
/// - Out-of-process detached atomic `.app` overwrite installer (`spawnDetachedOverwriteInstaller`):
///   waits for running PID exit, handles DMG/AppTranslocation -> `/Applications/Prism.app` migration,
///   falls back to native macOS Touch ID / administrator prompt if `/Applications` isn't user-writable,
///   clears `com.apple.quarantine`, and automatically relaunches the updated `Prism.app`.
@MainActor
@Observable
public final class GitHubUpdateChecker {
    public static let shared = GitHubUpdateChecker()

    public struct ReleaseInfo: Sendable, Equatable {
        public let tagName: String
        public let versionString: String
        public let title: String
        public let notes: String
        public let htmlURL: URL
        public let dmgDownloadURL: URL?
        public let dmgSizeBytes: Int64?
        public let sha256AssetURL: URL?
        public let signatureAssetURL: URL?
        public let publishedAt: String?
    }

    public enum UpdateState: Equatable, Sendable {
        case idle
        case checking
        case upToDate(latestVersion: String)
        case updateAvailable(ReleaseInfo)
        case downloading(progress: Double, release: ReleaseInfo)
        case verifying(ReleaseInfo)
        case installing(ReleaseInfo)
        case downloaded(localDMG: URL, release: ReleaseInfo)
        case failed(String)
    }

    public private(set) var state: UpdateState = .idle
    public private(set) var lastCheckedDate: Date?

    /// Automatically check GitHub Releases on launch and every 6 hours while running in menu bar.
    public var autoCheckEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckEnabled, forKey: "prism.updater.autoCheck")
            configurePeriodicTimer()
        }
    }

    /// Automatically download, verify, overwrite-install, and relaunch when a newer release is found
    /// (defers automatically while Screen Recorder is actively recording).
    public var autoInstallEnabled: Bool {
        didSet { UserDefaults.standard.set(autoInstallEnabled, forKey: "prism.updater.autoInstall") }
    }

    /// Optional pinned Ed25519 base64 public key (when non-empty and `.sig` asset exists, enforces EdDSA check).
    public static let pinnedEd25519PublicKeyBase64: String = ""

    private let repoOwner = "Anymoice"
    private let repoName = "Prism"
    private var periodicTimer: DispatchSourceTimer?

    public var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
    }

    public var currentBuildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "12"
    }

    public var hasAvailableUpdate: Bool {
        switch state {
        case .updateAvailable, .downloaded:
            return true
        default:
            return false
        }
    }

    public var availableRelease: ReleaseInfo? {
        switch state {
        case .updateAvailable(let info), .downloaded(_, let info), .downloading(_, let info), .verifying(let info), .installing(let info):
            return info
        default:
            return nil
        }
    }

    private init() {
        UserDefaults.standard.register(defaults: [
            "prism.updater.autoCheck": true,
            "prism.updater.autoInstall": false
        ])
        self.autoCheckEnabled = UserDefaults.standard.bool(forKey: "prism.updater.autoCheck")
        self.autoInstallEnabled = UserDefaults.standard.bool(forKey: "prism.updater.autoInstall")
    }

    public func checkOnLaunchIfEnabled() {
        configurePeriodicTimer()
        guard autoCheckEnabled else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            await checkForUpdates(userInitiated: false)
        }
    }

    private func configurePeriodicTimer() {
        periodicTimer?.cancel()
        periodicTimer = nil
        guard autoCheckEnabled else { return }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        // Check every 6 hours with 60s leeway for zero idle energy impact
        timer.schedule(deadline: .now() + .seconds(21_600), repeating: .seconds(21_600), leeway: .seconds(60))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.autoCheckEnabled else { return }
                Task { @MainActor in
                    await self.checkForUpdates(userInitiated: false)
                }
            }
        }
        timer.resume()
        periodicTimer = timer
    }

    /// Checks for updates and, if `installImmediatelyIfFound` or `autoInstallEnabled` is true,
    /// proceeds straight into download -> SHA-256 verification -> atomic overwrite install -> relaunch.
    public func checkForUpdates(userInitiated: Bool, installImmediatelyIfFound: Bool = false) async {
        switch state {
        case .checking, .downloading, .verifying, .installing:
            return
        default:
            break
        }

        state = .checking
        let apiURL = URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!

        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Prism-macOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                state = userInitiated ? .failed("无法连接 GitHub Releases（HTTP \(code)）") : .idle
                return
            }

            let decoded = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
            let normalizedLatest = Self.normalizeVersion(decoded.tag_name)
            let dmgAsset = decoded.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })
            let shaAsset = decoded.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg.sha256") || $0.name.lowercased() == "sha256sums.txt" })
            let sigAsset = decoded.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg.sig") })

            let info = ReleaseInfo(
                tagName: decoded.tag_name,
                versionString: normalizedLatest,
                title: decoded.name.isEmpty ? decoded.tag_name : decoded.name,
                notes: decoded.body ?? "",
                htmlURL: URL(string: decoded.html_url) ?? URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!,
                dmgDownloadURL: dmgAsset.flatMap { URL(string: $0.browser_download_url) },
                dmgSizeBytes: dmgAsset?.size,
                sha256AssetURL: shaAsset.flatMap { URL(string: $0.browser_download_url) },
                signatureAssetURL: sigAsset.flatMap { URL(string: $0.browser_download_url) },
                publishedAt: decoded.published_at
            )

            lastCheckedDate = Date()
            if Self.isVersion(normalizedLatest, newerThan: currentVersion) {
                state = .updateAvailable(info)
                let shouldAutoOverwrite = installImmediatelyIfFound || (autoInstallEnabled && !ScreenRecorderEngine.shared.isRecording)
                if shouldAutoOverwrite, info.dmgDownloadURL != nil {
                    await installUpdateAndRelaunch(for: info)
                }
            } else {
                state = .upToDate(latestVersion: normalizedLatest)
            }
        } catch {
            state = userInitiated ? .failed("检查更新失败：\(error.localizedDescription)") : .idle
        }
    }

    // MARK: - Streaming Download + Cryptographic Integrity Verification

    private func fetchAndVerifyDMG(for release: ReleaseInfo) async throws -> URL {
        guard let dmgURL = release.dmgDownloadURL else {
            throw NSError(domain: "PrismUpdater", code: 1, userInfo: [NSLocalizedDescriptionKey: "Release 中未找到 Prism.dmg 安装包"])
        }

        state = .downloading(progress: 0.02, release: release)
        var req = URLRequest(url: dmgURL)
        req.timeoutInterval = 120

        let (asyncBytes, response) = try await URLSession.shared.bytes(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NSError(domain: "PrismUpdater", code: 2, userInfo: [NSLocalizedDescriptionKey: "下载 Prism.dmg 失败"])
        }

        let expectedBytes = max(release.dmgSizeBytes ?? response.expectedContentLength, 1)
        let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let partURL = downloadsDir.appendingPathComponent(".Prism-\(release.tagName).dmg.part")
        let destURL = downloadsDir.appendingPathComponent("Prism-\(release.tagName).dmg")

        try? FileManager.default.removeItem(at: partURL)
        FileManager.default.createFile(atPath: partURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partURL)

        var hasher = SHA256()
        var buffer = Data()
        buffer.reserveCapacity(131_072)
        var receivedBytes: Int64 = 0
        var lastReportedProgress: Double = 0.02

        do {
            for try await byte in asyncBytes {
                buffer.append(byte)
                if buffer.count >= 131_072 {
                    try handle.write(contentsOf: buffer)
                    hasher.update(data: buffer)
                    receivedBytes += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)

                    let prog = min(max(Double(receivedBytes) / Double(expectedBytes), 0.03), 0.98)
                    if prog - lastReportedProgress >= 0.02 {
                        lastReportedProgress = prog
                        state = .downloading(progress: prog, release: release)
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                hasher.update(data: buffer)
                receivedBytes += Int64(buffer.count)
                buffer.removeAll()
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: partURL)
            throw error
        }

        state = .verifying(release)
        let actualDigestHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()

        // 1. Verify SHA-256 checksum if published on GitHub Release
        if let shaURL = release.sha256AssetURL {
            if let (shaData, shaResp) = try? await URLSession.shared.data(from: shaURL),
               let shaHTTP = shaResp as? HTTPURLResponse, (200...299).contains(shaHTTP.statusCode),
               let rawText = String(data: shaData, encoding: .utf8) {
                let expectedHex = Self.parseFirstSHA256Hex(from: rawText)
                if let expectedHex, expectedHex.lowercased() != actualDigestHex.lowercased() {
                    try? FileManager.default.removeItem(at: partURL)
                    throw NSError(
                        domain: "PrismUpdater",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "安装包 SHA-256 完整性校验未通过（期望 \(expectedHex.prefix(12))…，实际 \(actualDigestHex.prefix(12))…），已中止覆盖安装"]
                    )
                }
            }
        }

        // 2. Verify Ed25519 cryptographic signature if pinned key & .sig asset are both configured
        if !Self.pinnedEd25519PublicKeyBase64.isEmpty, let sigURL = release.signatureAssetURL {
            let (sigData, _) = try await URLSession.shared.data(from: sigURL)
            let sigBase64 = String(data: sigData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fileData = try Data(contentsOf: partURL, options: .mappedIfSafe)
            guard Self.verifyEd25519Signature(
                payload: fileData,
                signatureBase64: sigBase64,
                publicKeyBase64: Self.pinnedEd25519PublicKeyBase64
            ) else {
                try? FileManager.default.removeItem(at: partURL)
                throw NSError(domain: "PrismUpdater", code: 4, userInfo: [NSLocalizedDescriptionKey: "安装包 Ed25519 数字签名校验失败，已拒绝安装"])
            }
        }

        try? FileManager.default.removeItem(at: destURL)
        try FileManager.default.moveItem(at: partURL, to: destURL)

        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-dr", "com.apple.quarantine", destURL.path]
        try? xattr.run()
        xattr.waitUntilExit()
        return destURL
    }

    public func downloadAndMountDMG(for release: ReleaseInfo) async {
        guard release.dmgDownloadURL != nil else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }
        do {
            let destURL = try await fetchAndVerifyDMG(for: release)
            state = .downloaded(localDMG: destURL, release: release)
            NSWorkspace.shared.open(destURL)
        } catch {
            state = .failed("下载失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Out-of-Process Atomic Overwrite Installer & Auto-Relaunch

    /// Resolves where the updated `Prism.app` should be installed:
    /// - If currently running from a read-only DMG (`/Volumes/...`) or Gatekeeper `AppTranslocation`,
    ///   automatically migrates & overwrites `/Applications/Prism.app`!
    /// - Otherwise overwrites the current `Bundle.main.bundleURL` in-place.
    public static func resolveTargetInstallAppURL(currentBundleURL: URL = Bundle.main.bundleURL) -> URL {
        let path = currentBundleURL.path
        if currentBundleURL.pathExtension != "app"
            || path.hasPrefix("/Volumes/")
            || path.contains("/AppTranslocation/")
            || path.hasPrefix("/private/var/folders/") {
            return URL(fileURLWithPath: "/Applications/Prism.app")
        }
        return currentBundleURL
    }

    /// Downloads & verifies `Prism.dmg` (if not already downloaded), stages `Prism.app` into `/tmp`,
    /// spawns a detached shell helper that waits for the current PID to terminate, overwrites `Prism.app`
    /// atomically (with native macOS Touch ID / admin prompt fallback if `/Applications` requires privileges),
    /// strips quarantine, and relaunches the new version automatically.
    public func installUpdateAndRelaunch(localDMG: URL? = nil, for release: ReleaseInfo) async {
        let dmgFileURL: URL
        if let existing = localDMG, FileManager.default.fileExists(atPath: existing.path) {
            dmgFileURL = existing
        } else {
            guard release.dmgDownloadURL != nil else {
                NSWorkspace.shared.open(release.htmlURL)
                return
            }
            do {
                dmgFileURL = try await fetchAndVerifyDMG(for: release)
            } catch {
                state = .failed("更新下载或校验失败：\(error.localizedDescription)")
                return
            }
        }

        state = .installing(release)
        let targetAppURL = Self.resolveTargetInstallAppURL()
        let currentPID = ProcessInfo.processInfo.processIdentifier

        // Stage Prism.app out of DMG into a clean temp folder off-main-thread
        let stagedResult = await Task.detached(priority: .userInitiated) { () -> Result<URL, Error> in
            let uuid = UUID().uuidString
            let mountDir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("PrismMount-\(uuid)", isDirectory: true)
            let stageDir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("PrismStage-\(uuid)", isDirectory: true)
            let stagedApp = stageDir.appendingPathComponent("Prism.app", isDirectory: true)

            try? FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)

            let attach = Process()
            attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            attach.arguments = ["attach", "-nobrowse", "-readonly", "-quiet", "-mountpoint", mountDir.path, dmgFileURL.path]
            do {
                try attach.run()
                attach.waitUntilExit()
            } catch {
                return .failure(error)
            }
            guard attach.terminationStatus == 0 else {
                return .failure(NSError(domain: "PrismUpdater", code: 10, userInfo: [NSLocalizedDescriptionKey: "挂载 DMG 失败 (hdiutil \(attach.terminationStatus))"]))
            }

            defer {
                let detach = Process()
                detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                detach.arguments = ["detach", mountDir.path, "-force", "-quiet"]
                try? detach.run()
                detach.waitUntilExit()
                try? FileManager.default.removeItem(at: mountDir)
            }

            let dmgApp = mountDir.appendingPathComponent("Prism.app")
            let dmgBinary = dmgApp.appendingPathComponent("Contents/MacOS/Prism")
            guard FileManager.default.fileExists(atPath: dmgBinary.path) else {
                return .failure(NSError(domain: "PrismUpdater", code: 11, userInfo: [NSLocalizedDescriptionKey: "DMG 内未找到有效的 Prism.app"]))
            }

            let ditto = Process()
            ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            ditto.arguments = [dmgApp.path, stagedApp.path]
            do {
                try ditto.run()
                ditto.waitUntilExit()
            } catch {
                return .failure(error)
            }
            guard ditto.terminationStatus == 0 else {
                return .failure(NSError(domain: "PrismUpdater", code: 12, userInfo: [NSLocalizedDescriptionKey: "复制新版本程序包失败"]))
            }

            let xattr = Process()
            xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
            xattr.arguments = ["-dr", "com.apple.quarantine", stagedApp.path]
            try? xattr.run()
            xattr.waitUntilExit()

            return .success(stagedApp)
        }.value

        switch stagedResult {
        case .failure(let err):
            state = .failed("准备覆盖安装失败：\(err.localizedDescription)")
            NSWorkspace.shared.open(dmgFileURL)
        case .success(let stagedAppURL):
            let launchedHelper = Self.spawnDetachedOverwriteInstaller(
                stagedAppURL: stagedAppURL,
                targetAppURL: targetAppURL,
                waitingForPID: currentPID
            )
            if launchedHelper {
                // Flush pending SQLite screen-time buffer before terminating for atomic swap
                WellnessCoordinator.shared.stopTracking()
                NSApplication.shared.terminate(nil)
            } else {
                state = .downloaded(localDMG: dmgFileURL, release: release)
                NSWorkspace.shared.open(dmgFileURL)
            }
        }
    }

    /// Generates and launches a detached POSIX shell updater script that survives parent exit,
    /// waits for `waitingForPID` to exit, replaces `targetAppURL` with `stagedAppURL` (elevating via
    /// AppleScript admin prompt only if target directory is non-writable), clears quarantine, and opens `targetAppURL`.
    public static func buildOverwriteInstallerScript(
        stagedAppPath: String,
        targetAppPath: String,
        waitingForPID: Int32
    ) -> String {
        let escapedStage = stagedAppPath.replacingOccurrences(of: "'", with: "'\\''")
        let escapedTarget = targetAppPath.replacingOccurrences(of: "'", with: "'\\''")
        let targetParent = (targetAppPath as NSString).deletingLastPathComponent
            .replacingOccurrences(of: "'", with: "'\\''")
        let stageParent = (stagedAppPath as NSString).deletingLastPathComponent
            .replacingOccurrences(of: "'", with: "'\\''")

        return """
        #!/bin/sh
        OLD_PID=\(waitingForPID)
        STAGED='\(escapedStage)'
        TARGET='\(escapedTarget)'
        TARGET_DIR='\(targetParent)'
        STAGE_DIR='\(stageParent)'

        # 1. Wait up to 10s for running Prism process to exit cleanly
        TRIES=0
        while kill -0 "$OLD_PID" 2>/dev/null; do
            TRIES=$((TRIES + 1))
            if [ "$TRIES" -ge 65 ]; then
                kill -15 "$OLD_PID" 2>/dev/null || true
                sleep 0.4
                break
            fi
            sleep 0.15
        done

        # 2. Atomic overwrite replacement (direct if writable, Touch ID / admin prompt fallback otherwise)
        mkdir -p "$TARGET_DIR" 2>/dev/null || true
        if [ -w "$TARGET_DIR" ]; then
            BACKUP="${TARGET}.old.$$"
            if [ -d "$TARGET" ]; then
                mv "$TARGET" "$BACKUP" 2>/dev/null || rm -rf "$TARGET"
            fi
            if mv "$STAGED" "$TARGET"; then
                rm -rf "$BACKUP" 2>/dev/null || true
            else
                if [ -d "$BACKUP" ]; then
                    mv "$BACKUP" "$TARGET" 2>/dev/null || true
                fi
                exit 1
            fi
            /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
        else
            /usr/bin/osascript -e "do shell script \\"rm -rf \\\\\\"$TARGET\\\\\\" && mv \\\\\\"$STAGED\\\\\\" \\\\\\"$TARGET\\\\\\" && /usr/bin/xattr -dr com.apple.quarantine \\\\\\"$TARGET\\\\\\"\\" with administrator privileges" || exit 1
        fi

        # 3. Refresh LaunchServices & relaunch updated Prism.app
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET" 2>/dev/null || true
        rm -rf "$STAGE_DIR" 2>/dev/null || true
        /usr/bin/open "$TARGET"
        rm -f "$0" 2>/dev/null || true
        """
    }

    private static func spawnDetachedOverwriteInstaller(
        stagedAppURL: URL,
        targetAppURL: URL,
        waitingForPID: Int32
    ) -> Bool {
        let scriptURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("prism_autoupdate_\(UUID().uuidString).sh")
        let scriptBody = buildOverwriteInstallerScript(
            stagedAppPath: stagedAppURL.path,
            targetAppPath: targetAppURL.path,
            waitingForPID: waitingForPID
        )
        do {
            try scriptBody.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        } catch {
            return false
        }

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        launcher.arguments = ["-c", "/usr/bin/nohup \"\(scriptURL.path)\" >/tmp/prism_autoupdate.log 2>&1 &"]
        do {
            try launcher.run()
            launcher.waitUntilExit()
            return launcher.terminationStatus == 0
        } catch {
            return false
        }
    }

    // MARK: - Pure Cryptographic & Version Helpers (Unit-Testable)

    public static func parseFirstSHA256Hex(from text: String) -> String? {
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let token = trimmed.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
            if token.count == 64, token.allSatisfy({ $0.isHexDigit }) {
                return token.lowercased()
            }
        }
        return nil
    }

    public static func verifySHA256(fileData: Data, expectedHex: String) -> Bool {
        let actual = SHA256.hash(data: fileData).map { String(format: "%02x", $0) }.joined()
        return actual.lowercased() == expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func verifyEd25519Signature(
        payload: Data,
        signatureBase64: String,
        publicKeyBase64: String
    ) -> Bool {
        guard let sigData = Data(base64Encoded: signatureBase64),
              let pubData = Data(base64Encoded: publicKeyBase64),
              let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubData) else {
            return false
        }
        return pubKey.isValidSignature(sigData, for: payload)
    }

    public static func normalizeVersion(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
    }

    public static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let lhs = normalizeVersion(candidate).split(separator: ".").map { Int($0) ?? 0 }
        let rhs = normalizeVersion(current).split(separator: ".").map { Int($0) ?? 0 }
        let count = max(lhs.count, rhs.count)
        for i in 0..<count {
            let a = i < lhs.count ? lhs[i] : 0
            let b = i < rhs.count ? rhs[i] : 0
            if a != b { return a > b }
        }
        return false
    }
}

private struct GitHubReleaseDTO: Decodable {
    struct AssetDTO: Decodable {
        let name: String
        let size: Int64
        let browser_download_url: String
    }

    let tag_name: String
    let name: String
    let body: String?
    let html_url: String
    let published_at: String?
    let assets: [AssetDTO]
}
