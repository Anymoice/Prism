import AppKit
import Foundation
import Observation

/// Native in-app software update checker querying GitHub Releases (`Anymoice/Prism`).
/// Supports manual & automatic checks, semantic version comparison, release notes display,
/// and 1-click download + auto-mount of `Prism.dmg`.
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
        public let publishedAt: String?
    }

    public enum UpdateState: Equatable, Sendable {
        case idle
        case checking
        case upToDate(latestVersion: String)
        case updateAvailable(ReleaseInfo)
        case downloading(progress: Double, release: ReleaseInfo)
        case installing(ReleaseInfo)
        case downloaded(localDMG: URL, release: ReleaseInfo)
        case failed(String)
    }

    public private(set) var state: UpdateState = .idle
    public private(set) var lastCheckedDate: Date?
    public var autoCheckEnabled: Bool {
        didSet { UserDefaults.standard.set(autoCheckEnabled, forKey: "prism.updater.autoCheck") }
    }

    private let repoOwner = "Anymoice"
    private let repoName = "Prism"

    public var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
    }

    public var currentBuildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "11"
    }

    public var hasAvailableUpdate: Bool {
        if case .updateAvailable = state { return true }
        if case .downloaded = state { return true }
        return false
    }

    private init() {
        UserDefaults.standard.register(defaults: ["prism.updater.autoCheck": true])
        self.autoCheckEnabled = UserDefaults.standard.bool(forKey: "prism.updater.autoCheck")
    }

    public func checkOnLaunchIfEnabled() {
        guard autoCheckEnabled else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            await checkForUpdates(userInitiated: false)
        }
    }

    public func checkForUpdates(userInitiated: Bool) async {
        if case .checking = state { return }
        if case .downloading = state { return }
        if case .installing = state { return }

        state = .checking
        let apiURL = URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest")!

        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Prism-macOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                if userInitiated {
                    state = .failed("无法连接 GitHub Releases（HTTP \(code)）")
                } else {
                    state = .idle
                }
                return
            }

            let decoded = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
            let normalizedLatest = Self.normalizeVersion(decoded.tag_name)
            let dmgAsset = decoded.assets.first(where: { $0.name.lowercased().hasSuffix(".dmg") })

            let info = ReleaseInfo(
                tagName: decoded.tag_name,
                versionString: normalizedLatest,
                title: decoded.name.isEmpty ? decoded.tag_name : decoded.name,
                notes: decoded.body ?? "",
                htmlURL: URL(string: decoded.html_url) ?? URL(string: "https://github.com/\(repoOwner)/\(repoName)/releases")!,
                dmgDownloadURL: dmgAsset.flatMap { URL(string: $0.browser_download_url) },
                dmgSizeBytes: dmgAsset?.size,
                publishedAt: decoded.published_at
            )

            lastCheckedDate = Date()
            if Self.isVersion(normalizedLatest, newerThan: currentVersion) {
                state = .updateAvailable(info)
            } else {
                state = .upToDate(latestVersion: normalizedLatest)
            }
        } catch {
            if userInitiated {
                state = .failed("检查更新失败：\(error.localizedDescription)")
            } else {
                state = .idle
            }
        }
    }

    private func fetchDMGToDownloads(for release: ReleaseInfo) async throws -> URL {
        guard let dmgURL = release.dmgDownloadURL else {
            throw NSError(domain: "PrismUpdater", code: 1, userInfo: [NSLocalizedDescriptionKey: "未找到 DMG 下载地址"])
        }
        state = .downloading(progress: 0.2, release: release)
        let (tempURL, response) = try await URLSession.shared.download(from: dmgURL)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NSError(domain: "PrismUpdater", code: 2, userInfo: [NSLocalizedDescriptionKey: "下载安装包失败"])
        }
        let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let destURL = downloadsDir.appendingPathComponent("Prism-\(release.tagName).dmg")
        try? FileManager.default.removeItem(at: destURL)
        try FileManager.default.moveItem(at: tempURL, to: destURL)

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
            let destURL = try await fetchDMGToDownloads(for: release)
            state = .downloaded(localDMG: destURL, release: release)
            NSWorkspace.shared.open(destURL)
        } catch {
            state = .failed("下载失败：\(error.localizedDescription)")
        }
    }

    /// Sparkle-grade 1-click self-updater: downloads `Prism.dmg` (if needed), silently mounts via `hdiutil`,
    /// replaces the running `Prism.app` bundle in-place via `ditto`, strips quarantine, detaches, and relaunches.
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
                dmgFileURL = try await fetchDMGToDownloads(for: release)
            } catch {
                state = .failed("下载更新包失败：\(error.localizedDescription)")
                return
            }
        }

        state = .installing(release)
        let targetBundleURL = Bundle.main.bundleURL
        let targetParent = targetBundleURL.deletingLastPathComponent()

        guard targetBundleURL.pathExtension == "app",
              FileManager.default.isWritableFile(atPath: targetParent.path) else {
            state = .downloaded(localDMG: dmgFileURL, release: release)
            NSWorkspace.shared.open(dmgFileURL)
            return
        }

        let succeeded = await Task.detached(priority: .userInitiated) { () -> Bool in
            let mountDir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("PrismAutoUpdateMount-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: mountDir, withIntermediateDirectories: true)

            let attach = Process()
            attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            attach.arguments = ["attach", "-nobrowse", "-readonly", "-quiet", "-mountpoint", mountDir.path, dmgFileURL.path]
            do {
                try attach.run()
                attach.waitUntilExit()
            } catch {
                return false
            }
            guard attach.terminationStatus == 0 else { return false }

            defer {
                let detach = Process()
                detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
                detach.arguments = ["detach", mountDir.path, "-force", "-quiet"]
                try? detach.run()
                detach.waitUntilExit()
                try? FileManager.default.removeItem(at: mountDir)
            }

            let sourceApp = mountDir.appendingPathComponent("Prism.app")
            guard FileManager.default.fileExists(atPath: sourceApp.path) else { return false }

            let stagingApp = targetParent.appendingPathComponent(".Prism-Update-\(UUID().uuidString).app")
            defer { try? FileManager.default.removeItem(at: stagingApp) }

            let copyProc = Process()
            copyProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            copyProc.arguments = [sourceApp.path, stagingApp.path]
            do {
                try copyProc.run()
                copyProc.waitUntilExit()
            } catch {
                return false
            }
            guard copyProc.terminationStatus == 0 else { return false }

            let unquarantine = Process()
            unquarantine.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
            unquarantine.arguments = ["-dr", "com.apple.quarantine", stagingApp.path]
            try? unquarantine.run()
            unquarantine.waitUntilExit()

            do {
                _ = try FileManager.default.replaceItemAt(targetBundleURL, withItemAt: stagingApp)
                return true
            } catch {
                return false
            }
        }.value

        if succeeded {
            PermissionsCenter.shared.relaunchSelf()
        } else {
            state = .downloaded(localDMG: dmgFileURL, release: release)
            NSWorkspace.shared.open(dmgFileURL)
        }
    }

    // MARK: - Semantic Version Comparison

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
