import AppKit
import CoreGraphics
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

    func testSensitiveInfoRedactorRegexRules() {
        let sample = "Contact alice@example.com or 13812345678, key=sk-abcdef1234567890abcd, ip=192.168.1.42"
        let detected = SensitiveInfoRedactor.detectSensitiveKinds(in: sample)
        let kinds = Set(detected.map(\.kind))
        XCTAssertTrue(kinds.contains("Email"))
        XCTAssertTrue(kinds.contains("Phone"))
        XCTAssertTrue(kinds.contains("API Key"))
        XCTAssertTrue(kinds.contains("IPv4"))
    }

    func testClipboardSmartTextTransformers() {
        let compact = "{\"b\":2,\"a\":1}"
        let pretty = ClipboardTextTransformer.apply(.formatJSON, to: compact)
        XCTAssertNotNil(pretty)
        XCTAssertTrue(pretty?.contains("\n") == true)

        let minified = ClipboardTextTransformer.apply(.minifyJSON, to: pretty ?? "")
        XCTAssertEqual(minified?.contains("\n"), false)

        let b64 = ClipboardTextTransformer.apply(.base64Encode, to: "Prism")
        XCTAssertEqual(b64, "UHJpc20=")
        XCTAssertEqual(ClipboardTextTransformer.apply(.base64Decode, to: b64 ?? ""), "Prism")

        let stripped = ClipboardTextTransformer.apply(.stripNewlines, to: "line1\n  line2\r\nline3")
        XCTAssertEqual(stripped, "line1 line2 line3")
    }

    func testHotKeyConflictDetection() {
        let dup = HotKeyBinding(keyCode: 0, modifiers: 2048)
        let map: [GlobalHotKeyCenter.Action: HotKeyBinding] = [
            .captureArea: dup,
            .captureOCR: dup,
            .commandPalette: HotKeyBinding(keyCode: 35, modifiers: 768)
        ]
        let conflicts = GlobalHotKeyCenter.detectDuplicateBindings(in: map)
        XCTAssertTrue(conflicts.contains(.captureArea))
        XCTAssertTrue(conflicts.contains(.captureOCR))
        XCTAssertFalse(conflicts.contains(.commandPalette))
    }

    func testClipboardPasteStackFIFO() {
        let memDB = PrismDatabase.makeInMemoryForTesting()
        let service = ClipboardService(database: memDB)
        let e1 = ClipboardEntry(
            id: "1", kind: .text, textContent: "First", rtfPath: nil,
            previewTitle: "First", mediaPath: nil, contentHash: "h1",
            sourceBundleID: nil, sourceAppName: nil, isPinned: false, createdAt: Date()
        )
        let e2 = ClipboardEntry(
            id: "2", kind: .text, textContent: "Second", rtfPath: nil,
            previewTitle: "Second", mediaPath: nil, contentHash: "h2",
            sourceBundleID: nil, sourceAppName: nil, isPinned: false, createdAt: Date()
        )
        service.enqueueToPasteStack(e1)
        service.enqueueToPasteStack(e2)
        XCTAssertEqual(service.pasteStack.count, 2)
        XCTAssertEqual(service.pasteStack.first?.id, "1")
        service.removeFromPasteStack(at: 0)
        XCTAssertEqual(service.pasteStack.first?.id, "2")
        service.clearPasteStack()
        XCTAssertTrue(service.pasteStack.isEmpty)
    }

    func testScreenshotTranslationGTXParser() {
        let json = #"[[["你好世界","Hello world",null,null,10],["测试完成","Test done",null,null,10]],null,"en"]"#
        let parsed = ScreenshotTranslationEngine.parseGTXResponse(Data(json.utf8))
        XCTAssertEqual(parsed, "你好世界测试完成")
    }

    func testMouseScrollWheelVsTrackpadAndInversion() {
        // Discrete mouse wheel has isContinuous == 0
        XCTAssertTrue(MouseScrollMath.isDiscreteMouseWheel(isContinuous: 0, userData: 0))
        // Trackpad / Magic Mouse has isContinuous == 1 -> must NOT be intercepted
        XCTAssertFalse(MouseScrollMath.isDiscreteMouseWheel(isContinuous: 1, userData: 0))
        // Synthetic Prism smooth events must NOT be re-intercepted
        XCTAssertFalse(MouseScrollMath.isDiscreteMouseWheel(isContinuous: 0, userData: MouseScrollMath.syntheticEventTag))

        var cfg = MouseScrollConfigSnapshot(
            isEnabled: true,
            isPaused: false,
            reverseVertical: true,
            reverseHorizontal: false,
            smoothEnabled: true,
            stepSize: 40,
            speed: 1.0,
            inertiaDuration: 0.25,
            excludedBundleIDs: ["com.apple.Terminal"],
            currentFrontBundleID: "com.apple.Safari"
        )
        let imp = MouseScrollMath.computeImpulse(rawDeltaY: 1.0, rawDeltaX: 2.0, config: cfg)
        XCTAssertEqual(imp?.dy ?? 0, -40.0, accuracy: 0.01)
        XCTAssertEqual(imp?.dx ?? 0, 80.0, accuracy: 0.01)

        // Excluded app returns nil (passthrough)
        cfg.currentFrontBundleID = "com.apple.Terminal"
        XCTAssertNil(MouseScrollMath.computeImpulse(rawDeltaY: 1.0, rawDeltaX: 0, config: cfg))
    }

    func testPrismLocalCryptoAESGCMRoundTrip() {
        let key = PrismLocalCrypto.loadOrCreateKey()
        let secret = "Prism 本地 AES-256-GCM 剪贴板加密测试 123456"
        let encrypted = PrismLocalCrypto.encrypt(secret, using: key)
        XCTAssertTrue(PrismLocalCrypto.isEncrypted(encrypted))
        XCTAssertNotEqual(encrypted, secret)
        XCTAssertEqual(PrismLocalCrypto.decrypt(encrypted, using: key), secret)
        // Legacy unencrypted text passes through safely
        XCTAssertEqual(PrismLocalCrypto.decrypt("plain legacy text", using: key), "plain legacy text")
    }

    func testArchiveSecurityGuardBlocksPathTraversalAndZipBomb() {
        XCTAssertThrowsError(
            try ArchiveEngine.validateEntriesSecurity(
                entries: [("../etc/passwd", 1024, false)],
                compressedArchiveBytes: 512
            )
        )
        XCTAssertThrowsError(
            try ArchiveEngine.validateEntriesSecurity(
                entries: [("/Users/victim/.ssh/authorized_keys", 256, false)],
                compressedArchiveBytes: 128
            )
        )
        XCTAssertThrowsError(
            try ArchiveEngine.validateEntriesSecurity(
                entries: [("bomb.bin", 500 * 1024 * 1024, false)],
                compressedArchiveBytes: 100 * 1024 // 5000x ratio
            )
        )
        XCTAssertNoThrow(
            try ArchiveEngine.validateEntriesSecurity(
                entries: [("Project/README.md", 2048, false), ("Project/main.swift", 4096, false)],
                compressedArchiveBytes: 2000
            )
        )
    }

    func testPrismLocalCryptoBinaryDataRoundTrip() {
        let key = PrismLocalCrypto.loadOrCreateKey()
        let rawPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x11, 0x22, 0x33, 0x44])
        let encrypted = PrismLocalCrypto.encryptData(rawPNG, using: key)
        XCTAssertTrue(PrismLocalCrypto.isDataEncrypted(encrypted))
        XCTAssertNotEqual(encrypted, rawPNG)
        XCTAssertEqual(PrismLocalCrypto.decryptData(encrypted, using: key), rawPNG)
        // Legacy unencrypted binary passes through safely
        XCTAssertFalse(PrismLocalCrypto.isDataEncrypted(rawPNG))
        XCTAssertEqual(PrismLocalCrypto.decryptData(rawPNG, using: key), rawPNG)
    }

    func testSnippetVariableExpansion() {
        let fixedDate = Date(timeIntervalSince1970: 1_767_000_000)
        let template = "Date={{date}} Clip={{clipboard}} ID={{uuid}}"
        let expanded = SnippetVariableExpander.expand(
            template,
            clipboardText: "HelloPrism",
            now: fixedDate,
            fixedUUID: "0000-1111"
        )
        XCTAssertTrue(expanded.contains("Clip=HelloPrism"))
        XCTAssertTrue(expanded.contains("ID=0000-1111"))
        XCTAssertFalse(expanded.contains("{{date}}"))
    }

    func testMouseScrollProProfilesShiftHorizontalAndOptionFlywheel() {
        let profile = PrismSettings.MouseScrollAppProfile(
            bundleID: "com.figma.Desktop",
            appName: "Figma",
            isExcluded: false,
            speedMultiplier: 1.5,
            smoothOverride: false
        )
        let cfg = MouseScrollConfigSnapshot(
            isEnabled: true,
            isPaused: false,
            reverseVertical: true,
            reverseHorizontal: false,
            smoothEnabled: true,
            stepSize: 40,
            speed: 1.0,
            inertiaDuration: 0.28,
            shiftHorizontalEnabled: true,
            optionFlywheelEnabled: true,
            sideButtonMode: .browserBackForward,
            excludedBundleIDs: [],
            appProfiles: ["com.figma.Desktop": profile],
            currentFrontBundleID: "com.figma.Desktop"
        )

        XCTAssertFalse(MouseScrollMath.effectiveSmoothEnabled(for: cfg))

        // Per-app 1.5x * Option 3x flywheel = 4.5x * 40 = 180
        let turbo = MouseScrollMath.computeImpulse(
            rawDeltaY: 1.0,
            rawDeltaX: 0.0,
            shiftHeld: false,
            optionHeld: true,
            config: cfg
        )
        XCTAssertEqual(turbo?.dy ?? 0, -180.0, accuracy: 0.01)

        // Shift + vertical wheel redirects cleanly to horizontal dx
        let horiz = MouseScrollMath.computeImpulse(
            rawDeltaY: 1.0,
            rawDeltaX: 0.0,
            shiftHeld: true,
            optionHeld: false,
            config: cfg
        )
        XCTAssertEqual(horiz?.dy ?? 99, 0.0, accuracy: 0.01)
        XCTAssertEqual(horiz?.dx ?? 0, -60.0, accuracy: 0.01)
    }

    func testMultiImageStitcherVerticalAndHorizontalDimensions() {
        guard let ctx1 = CGContext(
            data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let ctx2 = CGContext(
            data: nil, width: 100, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let img1 = ctx1.makeImage(),
        let img2 = ctx2.makeImage() else {
            XCTFail("Failed to allocate test CGImages")
            return
        }

        let vStitch = MultiImageStitcher.stitch(images: [img1, img2], direction: .vertical, spacing: 10, padding: 8)
        XCTAssertEqual(vStitch?.width, 116)
        XCTAssertEqual(vStitch?.height, 60 + 80 + 10 + 16)

        let hStitch = MultiImageStitcher.stitch(images: [img1, img2], direction: .horizontal, spacing: 10, padding: 0)
        XCTAssertEqual(hStitch?.height, 80)
    }

    func testPinnedImageMagneticEdgeSnapping() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let sibling = NSRect(x: 200, y: 300, width: 200, height: 150)
        // Near left screen edge (5pt <= 8pt threshold) -> snaps to x = 0
        let nearScreenLeft = PinnedImageManager.snapRect(
            NSRect(x: 5, y: 120, width: 180, height: 120),
            screenVisibleFrame: screen,
            siblingFrames: [sibling]
        )
        XCTAssertEqual(nearScreenLeft.origin.x, 0, accuracy: 0.01)

        // Near right side of sibling (sibling.maxX + 6pt gap = 406, candidate at 410 -> snaps to 406)
        let nearSibling = PinnedImageManager.snapRect(
            NSRect(x: 410, y: 303, width: 180, height: 120),
            screenVisibleFrame: screen,
            siblingFrames: [sibling]
        )
        XCTAssertEqual(nearSibling.origin.x, 406, accuracy: 0.01)
        XCTAssertEqual(nearSibling.origin.y, 300, accuracy: 0.01)
    }

    func testPrismURLSchemeRouter() {
        XCTAssertEqual(PrismURLRouter.parseAction(from: URL(string: "prism://capture")!), .captureArea)
        XCTAssertEqual(PrismURLRouter.parseAction(from: URL(string: "prism://capture/window")!), .captureWindow)
        XCTAssertEqual(PrismURLRouter.parseAction(from: URL(string: "prism://translate")!), .captureTranslate)
        XCTAssertEqual(PrismURLRouter.parseAction(from: URL(string: "prism://scroll/toggle")!), .toggleMouseScroll)
        XCTAssertEqual(PrismURLRouter.parseAction(from: URL(string: "prism://pomodoro")!), .togglePomodoro)
        XCTAssertEqual(PrismURLRouter.parseAction(from: URL(string: "prism://settings")!), .openWorkspace(.settings))
        XCTAssertNil(PrismURLRouter.parseAction(from: URL(string: "https://example.com")!))
    }
}
