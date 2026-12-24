import AppKit
import Observation
import UniformTypeIdentifiers

/// Manages default file-opening associations on macOS 26+ via `NSWorkspace.setDefaultApplication(at:toOpen:)`,
/// empowering the guided onboarding takeover wizard for Images, PDFs, and Archives.
@MainActor
@Observable
public final class FileAssociationManager {
    public static let shared = FileAssociationManager()

    public enum Category: String, CaseIterable, Identifiable, Sendable {
        case images = "images"
        case pdf = "pdf"
        case archives = "archives"

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .images: return "看图工具（主流图片与 RAW）"
            case .pdf: return "PDF 阅读与基础工具箱"
            case .archives: return "解压缩与归档浏览器"
            }
        }

        public var subtitle: String {
            switch self {
            case .images: return "PNG, JPEG, HEIC, WebP, GIF, TIFF, SVG, BMP, RAW"
            case .pdf: return "PDF 文档（阅读、批注、重排、合并压缩）"
            case .archives: return "ZIP, 7Z, RAR, TAR, GZ, BZ2, XZ, AAR"
            }
        }

        public var symbolName: String {
            switch self {
            case .images: return "photo.on.rectangle.angled"
            case .pdf: return "doc.richtext"
            case .archives: return "doc.zipper"
            }
        }

        public var contentTypes: [UTType] {
            switch self {
            case .images:
                return [
                    .png, .jpeg, .heic, .heif, .webP, .gif, .tiff, .svg, .bmp, .rawImage
                ]
            case .pdf:
                return [.pdf]
            case .archives:
                var list: [UTType] = [.zip, .gzip, .bz2, .appleArchive]
                for id in [
                    "public.tar-archive",
                    "org.gnu.gnu-zip-tar-archive",
                    "org.tukaani.xz-archive",
                    "org.7-zip.7-zip-archive",
                    "com.rarlab.rar-archive"
                ] {
                    if let t = UTType(id) {
                        list.append(t)
                    }
                }
                return list
            }
        }
    }

    public struct CategoryStatus: Identifiable, Sendable {
        public let category: Category
        public let currentHandlerName: String
        public let isOwnedByPrism: Bool
        public var id: String { category.id }
    }

    public private(set) var statuses: [CategoryStatus] = []
    public private(set) var isApplying: Bool = false
    public private(set) var lastMessage: String?

    private init() {
        refreshStatuses()
    }

    public func refreshStatuses() {
        let myBundleID = Bundle.main.bundleIdentifier ?? "com.anymoice.Prism"
        var updated: [CategoryStatus] = []

        for category in Category.allCases {
            guard let probeType = category.contentTypes.first else { continue }
            if let appURL = NSWorkspace.shared.urlForApplication(toOpen: probeType) {
                let handlerBundle = Bundle(url: appURL)
                let handlerID = handlerBundle?.bundleIdentifier ?? ""
                let displayName = FileManager.default.displayName(atPath: appURL.path)
                updated.append(
                    CategoryStatus(
                        category: category,
                        currentHandlerName: displayName,
                        isOwnedByPrism: handlerID.caseInsensitiveCompare(myBundleID) == .orderedSame
                    )
                )
            } else {
                updated.append(
                    CategoryStatus(
                        category: category,
                        currentHandlerName: "系统默认",
                        isOwnedByPrism: false
                    )
                )
            }
        }
        statuses = updated
    }

    public func takeOver(categories: Set<Category>) async {
        guard !categories.isEmpty else { return }
        isApplying = true
        lastMessage = nil
        let appURL = Bundle.main.bundleURL
        var failureCount = 0

        for category in Category.allCases where categories.contains(category) {
            for utType in category.contentTypes {
                do {
                    try await setDefaultApp(appURL: appURL, for: utType)
                } catch {
                    failureCount += 1
                }
            }
        }

        refreshStatuses()
        isApplying = false
        if failureCount == 0 {
            lastMessage = "已完成所选文件类型的默认打开关联接管。"
        } else {
            lastMessage = "部分扩展名需要系统确认或尚未在系统中注册（失败 \(failureCount) 项）。"
        }
    }

    private func setDefaultApp(appURL: URL, for contentType: UTType) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: contentType) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    public static func classifyFileCategory(for url: URL) -> Category? {
        let ext = url.pathExtension.lowercased()
        let archiveExts: Set<String> = ["zip", "7z", "rar", "tar", "gz", "tgz", "bz2", "tbz2", "xz", "txz", "aar"]
        if archiveExts.contains(ext) {
            return .archives
        }
        if ext == "pdf" {
            return .pdf
        }
        if let utType = UTType(filenameExtension: ext) {
            if utType.conforms(to: .pdf) { return .pdf }
            if utType.conforms(to: .archive) { return .archives }
            if utType.conforms(to: .image) { return .images }
        }
        return nil
    }
}
