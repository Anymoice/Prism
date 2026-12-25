import Foundation
import XCTest
@testable import Prism

@MainActor
final class PrismCoreTests: XCTestCase {
    func testClipboardPrivacyFilterDetectsConcealedAndTransientTypes() {
        XCTAssertTrue(
            ClipboardService.containsSensitiveMarker(
                typeIdentifiers: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]
            )
        )
        XCTAssertTrue(
            ClipboardService.containsSensitiveMarker(
                typeIdentifiers: ["com.agilebits.onepassword"]
            )
        )
        XCTAssertFalse(
            ClipboardService.containsSensitiveMarker(
                typeIdentifiers: ["public.utf8-plain-text"]
            )
        )
    }

    func testClipboardKindClassification() {
        XCTAssertEqual(ClipboardService.classifyTextKind("#34C759"), .color)
        XCTAssertEqual(ClipboardService.classifyTextKind("https://developer.apple.com/documentation"), .link)
        XCTAssertEqual(ClipboardService.classifyTextKind("普通多行文本内容"), .text)
    }

    func testClipboardSQLiteDeduplicationAndPinning() {
        let memDB = PrismDatabase.makeInMemoryForTesting()
        let service = ClipboardService(database: memDB)

        service.recordEntry(
            kind: .text,
            textContent: "Hello Liquid Glass",
            previewTitle: "Hello Liquid Glass",
            mediaPath: nil,
            hashInput: Data("Hello Liquid Glass".utf8),
            sourceBundleID: "com.apple.dt.Xcode",
            sourceAppName: "Xcode"
        )
        XCTAssertEqual(service.items.count, 1)

        // Duplicate copy bumps timestamp instead of inserting duplicate row
        service.recordEntry(
            kind: .text,
            textContent: "Hello Liquid Glass",
            previewTitle: "Hello Liquid Glass",
            mediaPath: nil,
            hashInput: Data("Hello Liquid Glass".utf8),
            sourceBundleID: "com.apple.dt.Xcode",
            sourceAppName: "Xcode"
        )
        XCTAssertEqual(service.items.count, 1)

        if let first = service.items.first {
            service.togglePin(first)
            XCTAssertTrue(service.items.first?.isPinned == true)
        }
    }

    func testArchiveHierarchyBuilder() {
        let flat: [(path: String, size: Int64, isDir: Bool)] = [
            ("DemoProject/README.md", 1024, false),
            ("DemoProject/Sources/Main.swift", 4096, false)
        ]
        let tree = ArchiveEngine.buildHierarchy(from: flat)
        XCTAssertEqual(tree.count, 1)
        XCTAssertEqual(tree.first?.name, "DemoProject")
        XCTAssertEqual(tree.first?.sizeBytes, 5120)
        XCTAssertEqual(tree.first?.children?.count, 2)
    }

    func testFileAssociationCategoryClassifier() {
        XCTAssertEqual(
            FileAssociationManager.classifyFileCategory(for: URL(fileURLWithPath: "/tmp/photo.heic")),
            .images
        )
        XCTAssertEqual(
            FileAssociationManager.classifyFileCategory(for: URL(fileURLWithPath: "/tmp/paper.pdf")),
            .pdf
        )
        XCTAssertEqual(
            FileAssociationManager.classifyFileCategory(for: URL(fileURLWithPath: "/tmp/archive.7z")),
            .archives
        )
    }

    func testScreenTimeSQLiteAggregation() {
        let memDB = PrismDatabase.makeInMemoryForTesting()
        let wellness = WellnessCoordinator(database: memDB)
        let fixedDate = Date(timeIntervalSince1970: 1_766_000_000)

        wellness.recordActiveUsage(
            bundleID: "com.apple.dt.Xcode",
            appName: "Xcode",
            category: "开发与工程",
            deltaSeconds: 120,
            date: fixedDate
        )
        wellness.recordActiveUsage(
            bundleID: "com.apple.dt.Xcode",
            appName: "Xcode",
            category: "开发与工程",
            deltaSeconds: 60,
            date: fixedDate
        )

        XCTAssertEqual(wellness.todayTotalSeconds, 180, accuracy: 0.1)
        XCTAssertEqual(wellness.todayApps.first?.appName, "Xcode")
    }

    func testGitHubUpdateCheckerVersionComparison() {
        XCTAssertTrue(GitHubUpdateChecker.isVersion("v0.4.0", newerThan: "0.3.0"))
        XCTAssertTrue(GitHubUpdateChecker.isVersion("1.0.0", newerThan: "0.9.9"))
        XCTAssertFalse(GitHubUpdateChecker.isVersion("v0.3.0", newerThan: "0.3.0"))
        XCTAssertFalse(GitHubUpdateChecker.isVersion("0.2.9", newerThan: "0.3.0"))
    }
}
