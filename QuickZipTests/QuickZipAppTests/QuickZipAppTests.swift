import ArchiveCore
import Foundation
import XCTest
@testable import QuickZipApp

@MainActor
final class QuickZipAppTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickZipAppTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testWindowModelOpensArchiveBuildsTreeNavigatesAndSearches() async throws {
        let src = tempDir.appendingPathComponent("Project Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Images"), withIntermediateDirectories: true)
        try Data("pdf".utf8).write(to: src.appendingPathComponent("Artwork.pdf"))
        try Data("readme".utf8).write(to: src.appendingPathComponent("Readme.txt"))
        try Data("doc1".utf8).write(to: src.appendingPathComponent("Documents/Spec.md"))
        try Data("img1".utf8).write(to: src.appendingPathComponent("Images/Brand.png"))

        let created = try ArchiveEngine().create(CreateRequest(
            inputURLs: [
                src.appendingPathComponent("Documents"),
                src.appendingPathComponent("Images"),
                src.appendingPathComponent("Artwork.pdf"),
                src.appendingPathComponent("Readme.txt"),
            ],
            destinationDirectory: tempDir,
            baseName: "Project Assets",
            format: .zip
        ))

        let model = ArchiveWindowModel()
        model.openArchive(at: created.outputURL)

        // Wait up to 3s for async load
        let deadline = Date().addingTimeInterval(3.0)
        while model.isLoadingArchive && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertTrue(model.hasOpenArchive)
        XCTAssertEqual(model.inspection?.format, .zip)
        XCTAssertFalse(model.shouldShowInlineEncodingControl, "UTF-8 ZIP should not clutter header with encoding control")
        XCTAssertEqual(model.rootFolderNodes.count, 1, "Sidebar must start with single Archive root node")
        XCTAssertEqual(model.rootFolderNodes[0].children?.map(\.name), ["Documents", "Images"])
        XCTAssertEqual(model.visibleRows.count, 4)

        // Navigate into Documents
        let docsRow = try XCTUnwrap(model.visibleRows.first { $0.displayName == "Documents" })
        model.navigateIntoFolder(row: docsRow)
        XCTAssertEqual(model.selectedFolderPath, "Documents")
        XCTAssertEqual(model.visibleRows.map(\.displayName), ["Spec.md"])

        // Debounced search across whole archive
        model.searchQuery = "Brand"
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.visibleRows.map(\.relativePath), ["Images/Brand.png"])

        // Clear session releases everything cleanly
        model.closeArchiveSession()
        XCTAssertFalse(model.hasOpenArchive)
        XCTAssertTrue(model.allEntries.isEmpty)
        XCTAssertTrue(model.visibleRows.isEmpty)
    }

    func testWindowModelDetectsLegacyGBKZipAndEnablesInlineEncodingControl() async throws {
        let fixturesDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
        let gbkZip = fixturesDir.appendingPathComponent("legacy_gbk.zip")

        let model = ArchiveWindowModel()
        model.openArchive(at: gbkZip)

        let deadline = Date().addingTimeInterval(3.0)
        while model.isLoadingArchive && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertTrue(model.shouldShowInlineEncodingControl)

        model.switchEncoding(.gbk)
        let deadline2 = Date().addingTimeInterval(3.0)
        while model.isLoadingArchive && Date() < deadline2 {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertEqual(model.selectedEncoding, .gbk)
        XCTAssertTrue(model.allEntries.contains { $0.path == "财务报表/2026年度汇总.txt" })
        model.closeArchiveSession()
    }

    func testWritableFormatExtensionNormalizationAndLockdown() {
        XCTAssertEqual(WritableArchiveFormat.zip.fullFileName(baseName: "Project Assets"), "Project Assets.zip")
        XCTAssertEqual(WritableArchiveFormat.zip.fullFileName(baseName: "Project Assets.zip"), "Project Assets.zip")
        XCTAssertEqual(WritableArchiveFormat.sevenZip.fullFileName(baseName: "Project Assets.zip"), "Project Assets.7z")
        XCTAssertEqual(WritableArchiveFormat.tarGz.fullFileName(baseName: "Backup.tar.gz"), "Backup.tar.gz")
    }

    func testBundleIdentityAndLocalizedDisplayNames() throws {
        let appBundle = Bundle.main
        XCTAssertEqual(appBundle.bundleIdentifier, "com.altair.quickzip")
        XCTAssertEqual(appBundle.object(forInfoDictionaryKey: "CFBundleName") as? String, "QuickZip")
        XCTAssertEqual(appBundle.object(forInfoDictionaryKey: "LSHasLocalizedDisplayName") as? Bool, true)

        let zhPath = try XCTUnwrap(appBundle.path(forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: "zh-Hans"))
        let enPath = try XCTUnwrap(appBundle.path(forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: "en"))
        let zhDict = try XCTUnwrap(NSDictionary(contentsOfFile: zhPath) as? [String: String])
        let enDict = try XCTUnwrap(NSDictionary(contentsOfFile: enPath) as? [String: String])
        XCTAssertEqual(zhDict["CFBundleDisplayName"], "快捷压缩")
        XCTAssertEqual(enDict["CFBundleDisplayName"], "QuickZip")
    }

    func testQuickZipHandoffActionURLAndSplitArchiveDetection() throws {
        XCTAssertTrue(QuickZipConstants.isArchiveURL(URL(fileURLWithPath: "/tmp/demo.zip")))
        XCTAssertTrue(QuickZipConstants.isArchiveURL(URL(fileURLWithPath: "/tmp/demo.tar.gz")))
        XCTAssertTrue(QuickZipConstants.isArchiveURL(URL(fileURLWithPath: "/tmp/demo.zip.001")))
        XCTAssertTrue(QuickZipConstants.isArchiveURL(URL(fileURLWithPath: "/tmp/demo.7z.003")))
        XCTAssertFalse(QuickZipConstants.isArchiveURL(URL(fileURLWithPath: "/tmp/report.pdf")))
        XCTAssertFalse(QuickZipConstants.isArchiveURL(URL(fileURLWithPath: "/tmp/photo.001")))

        let paths = ["/Users/test/Desktop/a.txt", "/Users/test/Desktop/folder"]
        let encoded = try JSONEncoder().encode(paths).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = try XCTUnwrap(URL(string: "quickzip://action?kind=compressHere&targets=\(encoded)&source=quickextensions"))
        let cmd = try XCTUnwrap(QuickZipHandoffQueue.parseActionURL(url))
        XCTAssertEqual(cmd.action, .compressHere)
        XCTAssertEqual(cmd.targetPaths, paths)
        XCTAssertEqual(cmd.source, "quickextensions")

        let prefs = QuickZipPreferences()
        XCTAssertFalse(prefs.showInDock)
        XCTAssertTrue(prefs.showMenuBarIcon)
        XCTAssertEqual(prefs.finderMode, .autoYieldToQuickExtensions)
    }

    func testUpdateManifestDecodingVersionComparisonWhitelistAndSHA256() throws {
        XCTAssertEqual(QuickZipSemanticVersion(rawString: "v1.1.1"), QuickZipSemanticVersion(major: 1, minor: 1, patch: 1))
        XCTAssertTrue(QuickZipSemanticVersion.isNewer(
            candidateVersion: "1.2.0",
            candidateBuild: 1,
            thanCurrentVersion: "1.1.1",
            currentBuild: 99
        ))
        XCTAssertTrue(QuickZipSemanticVersion.isNewer(
            candidateVersion: "1.1.1",
            candidateBuild: 5,
            thanCurrentVersion: "1.1.1",
            currentBuild: 4
        ))
        XCTAssertFalse(QuickZipSemanticVersion.isNewer(
            candidateVersion: "1.1.1",
            candidateBuild: 4,
            thanCurrentVersion: "1.1.1",
            currentBuild: 4
        ))

        let json = Data("""
        {
          "schemaVersion": 1,
          "appName": "QuickZip",
          "bundleIdentifier": "com.altair.quickzip",
          "version": "1.1.1",
          "build": 4,
          "tag": "v1.1.1",
          "publishedAt": "2026-12-31T08:00:00Z",
          "minimumMacOS": "14.0",
          "releaseNotes": "支持应用内热更新",
          "releaseUrl": "https://github.com/Altair-Codes/Quick-Zip/releases/tag/v1.1.1",
          "assets": {
            "universal": {
              "zipUrl": "https://github.com/Altair-Codes/Quick-Zip/releases/download/v1.1.1/QuickZip-1.1.1-universal.zip",
              "dmgUrl": "https://github.com/Altair-Codes/Quick-Zip/releases/download/v1.1.1/QuickZip-1.1.1-universal.dmg",
              "sha256": "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210",
              "sizeBytes": 3145728
            }
          }
        }
        """.utf8)
        let manifest = try JSONDecoder().decode(QuickZipUpdateManifestDTO.self, from: json)
        XCTAssertEqual(manifest.selectAsset(forArchitecture: "arm64")?.sizeBytes, 3145728)
        XCTAssertEqual(manifest.selectAsset(forArchitecture: "x86_64")?.sizeBytes, 3145728)

        XCTAssertTrue(QuickZipUpdateSecurityValidator.validateDownloadURL(
            URL(string: manifest.assets["universal"]!.zipUrl)!
        ))
        XCTAssertFalse(QuickZipUpdateSecurityValidator.validateDownloadURL(
            URL(string: "http://github.com/Altair-Codes/Quick-Zip/releases/download/v1.1.1/QuickZip.zip")!
        ))
        XCTAssertFalse(QuickZipUpdateSecurityValidator.validateDownloadURL(
            URL(string: "https://untrusted.example.com/QuickZip.zip")!
        ))

        let payload = tempDir.appendingPathComponent("update-payload.zip")
        try Data("QuickZip-HotUpdate-Payload".utf8).write(to: payload)
        let digest = try QuickZipUpdateSecurityValidator.sha256Hex(ofFileAt: payload)
        XCTAssertEqual(digest.count, 64)
        XCTAssertTrue(try QuickZipUpdateSecurityValidator.verifyChecksum(fileURL: payload, expectedSHA256: digest.uppercased()))
        let tampered = (digest.hasPrefix("a") ? "b" : "a") + String(digest.dropFirst())
        XCTAssertFalse(try QuickZipUpdateSecurityValidator.verifyChecksum(fileURL: payload, expectedSHA256: tampered))

        XCTAssertTrue(QuickZipUpdateSecurityValidator.satisfiesMinimumMacOS(
            "14.0",
            current: OperatingSystemVersion(majorVersion: 14, minorVersion: 5, patchVersion: 0)
        ))
        XCTAssertFalse(QuickZipUpdateSecurityValidator.satisfiesMinimumMacOS(
            "15.0",
            current: OperatingSystemVersion(majorVersion: 14, minorVersion: 7, patchVersion: 0)
        ))
    }

    func testQuickSuiteThemeStorePersistenceToggleAndPalettes() {
        let suiteName = "com.altair.quickzip.tests.theme.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = QuickSuiteThemeStore(userDefaults: defaults)
        XCTAssertEqual(store.appearanceMode, .system)
        XCTAssertEqual(store.preset, .classic)
        XCTAssertNil(store.preferredColorScheme())
        XCTAssertEqual(store.resolvedColorScheme(systemScheme: .dark), .dark)
        XCTAssertEqual(store.resolvedColorScheme(systemScheme: .light, debugOverride: .dark), .dark)

        // Toggle flips light <-> dark from current effective scheme
        store.toggleLightDark(currentScheme: .light)
        XCTAssertEqual(store.appearanceMode, .dark)
        XCTAssertEqual(store.preferredColorScheme(), .dark)
        // debugColorSchemeOverride retains highest priority over user choice
        XCTAssertEqual(store.preferredColorScheme(debugOverride: .light), .light)

        store.preset = .mossPine
        let reloaded = QuickSuiteThemeStore(userDefaults: defaults)
        XCTAssertEqual(reloaded.appearanceMode, .dark)
        XCTAssertEqual(reloaded.preset, .mossPine)

        reloaded.resetToSystemAppearance()
        XCTAssertEqual(reloaded.appearanceMode, .system)

        // Verify v2.0 single-source hex tokens across all 4 paired AAA presets (no system #007AFF)
        let classicLight = QuickSuiteThemePreset.classic.palette(isDark: false)
        let classicDark = QuickSuiteThemePreset.classic.palette(isDark: true)
        XCTAssertEqual(classicLight.canvasHex, 0xF5F5F7)
        XCTAssertEqual(classicLight.elevatedHex, 0xFFFFFF)
        XCTAssertEqual(classicLight.accentHex, 0x066698)
        XCTAssertNotEqual(classicLight.accentHex, 0x007AFF)
        XCTAssertEqual(classicDark.canvasHex, 0x121418)
        XCTAssertEqual(classicDark.surfaceHex, 0x1C1F26)
        XCTAssertEqual(classicDark.elevatedHex, 0x252932)
        XCTAssertEqual(classicDark.accentHex, 0x4DC4F0)

        XCTAssertEqual(QuickSuiteThemePreset.paperBasalt.palette(isDark: false).canvasHex, 0xFAF8F2)
        XCTAssertEqual(QuickSuiteThemePreset.paperBasalt.palette(isDark: true).accentHex, 0xF0915A)
        XCTAssertEqual(QuickSuiteThemePreset.mossPine.palette(isDark: false).accentHex, 0x34672B)
        XCTAssertEqual(QuickSuiteThemePreset.mossPine.palette(isDark: true).canvasHex, 0x0C1411)
        XCTAssertEqual(QuickSuiteThemePreset.glacierTide.palette(isDark: false).accentHex, 0x1A6580)
        XCTAssertEqual(QuickSuiteThemePreset.glacierTide.palette(isDark: true).canvasHex, 0x0A141E)

        // Verify palette-derived semantic colors differ harmonically across palettes
        XCTAssertNotEqual(
            classicLight.success.fgHexValue,
            QuickSuiteThemePreset.paperBasalt.palette(isDark: false).success.fgHexValue
        )

        // Verify single-source geometry, typography, glass tiers & springs
        XCTAssertEqual(QuickSuiteGeometry.formLabelWidth, 96)
        XCTAssertEqual(QuickSuiteGeometry.formControlHeight, 32)
        XCTAssertEqual(QuickSuiteTypography.captionSize, 11)
        XCTAssertEqual(QuickSuiteTypography.bodySize, 13)
        XCTAssertEqual(QuickSuiteTypography.titleSize, 15)
        XCTAssertEqual(QuickDesignTokens.GlassTier.allCases, [.capsule, .sidebar, .popover])
        XCTAssertEqual(QuickDesignTokens.Glass.capsule.innerBorderWidth, 1)
        XCTAssertEqual(QuickDesignTokens.Glass.sidebar.innerBorderWidth, 1)
        XCTAssertEqual(QuickDesignTokens.Glass.capsule.rimHighlightOpacity(isDark: true), 0.17, accuracy: 0.001)
        XCTAssertEqual(QuickDesignTokens.Glass.sidebar.rimHighlightOpacity(isDark: true), 0.15, accuracy: 0.001)
        XCTAssertEqual(QuickDesignTokens.Glass.sidebar.rimHighlightOpacity(isDark: true, reducedTransparency: true), 0)
        XCTAssertEqual(classicDark.sidebarHex, 0x1D2129)
        XCTAssertEqual(QuickSuiteSprings.snappy.duration, 0.22)
        XCTAssertEqual(QuickSuiteSprings.gentle.duration, 0.35)
        XCTAssertEqual(QuickSuiteSprings.bouncy.duration, 0.42)

        // Verify password strength evaluator
        XCTAssertEqual(QuickZipPasswordStrengthBar.evaluate(""), .empty)
        XCTAssertEqual(QuickZipPasswordStrengthBar.evaluate("1234"), .weak)
        XCTAssertEqual(QuickZipPasswordStrengthBar.evaluate("abc12345"), .fair)
        XCTAssertEqual(QuickZipPasswordStrengthBar.evaluate("Abc12345"), .good)
        XCTAssertEqual(QuickZipPasswordStrengthBar.evaluate("Abc12345!@"), .strong)
    }

    func testArchivePreviewServiceExtractsImageTextPDFEnforcesLimitsAndCleansOrphans() async throws {
        // 1. Build a test archive containing PNG image, UTF-8 Markdown text, minimal PDF, and a subfolder
        let src = tempDir.appendingPathComponent("PreviewAssets", isDirectory: true)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Sub"), withIntermediateDirectories: true)

        // Minimal valid 1x1 PNG
        let pngData = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE,
            0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54,
            0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00, 0x03, 0x01, 0x01, 0x00,
            0x18, 0xDD, 0x8D, 0xB0,
            0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
        ])
        let mdData = Data("# QuickZip 预览测试\n支持中文 Markdown 与代码预览。\n".utf8)
        let pdfData = Data("%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\n%%EOF\n".utf8)
        let oversizedData = Data(repeating: 0x41, count: 4096)

        try pngData.write(to: src.appendingPathComponent("icon.png"))
        try mdData.write(to: src.appendingPathComponent("Sub/notes.md"))
        try pdfData.write(to: src.appendingPathComponent("manual.pdf"))
        try oversizedData.write(to: src.appendingPathComponent("too_big.bin"))

        let created = try ArchiveEngine().create(CreateRequest(
            inputURLs: [
                src.appendingPathComponent("icon.png"),
                src.appendingPathComponent("Sub"),
                src.appendingPathComponent("manual.pdf"),
                src.appendingPathComponent("too_big.bin"),
            ],
            destinationDirectory: tempDir,
            baseName: "PreviewSample",
            format: .zip
        ))

        let model = ArchiveWindowModel()
        model.openArchive(at: created.outputURL)
        let deadline = Date().addingTimeInterval(3.0)
        while model.isLoadingArchive && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(model.hasOpenArchive)

        // Use an isolated temporary root with a tight 2 KiB cap to exercise oversized rejection cleanly
        let previewRoot = tempDir.appendingPathComponent("preview_root", isDirectory: true)
        try FileManager.default.createDirectory(at: previewRoot, withIntermediateDirectories: true)
        let service = ArchivePreviewService(baseTemporaryDirectory: previewRoot, maxPreviewBytes: 2048)

        let pngRow = try XCTUnwrap(model.visibleRows.first { $0.displayName == "icon.png" })
        let pdfRow = try XCTUnwrap(model.visibleRows.first { $0.displayName == "manual.pdf" })
        let bigRow = try XCTUnwrap(model.visibleRows.first { $0.displayName == "too_big.bin" })
        let dirRow = try XCTUnwrap(model.visibleRows.first { $0.displayName == "Sub" })

        // Extract image & PDF safely into 0700 session folder
        let extractedPNG = try await service.extractEntryForPreview(archiveURL: created.outputURL, row: pngRow, encoding: .auto)
        XCTAssertEqual(try Data(contentsOf: extractedPNG), pngData)
        XCTAssertEqual(extractedPNG.lastPathComponent, "icon.png")

        let extractedPDF = try await service.extractEntryForPreview(archiveURL: created.outputURL, row: pdfRow, encoding: .auto)
        XCTAssertEqual(try Data(contentsOf: extractedPDF), pdfData)

        // Navigate into Sub and extract nested Markdown
        model.navigateIntoFolder(row: dirRow)
        let mdRow = try XCTUnwrap(model.visibleRows.first { $0.displayName == "notes.md" })
        let extractedMD = try await service.extractEntryForPreview(archiveURL: created.outputURL, row: mdRow, encoding: .auto)
        XCTAssertEqual(try Data(contentsOf: extractedMD), mdData)

        // Verify 0700 session directory permissions
        let sessionDir = try XCTUnwrap(service.sessionDirectoryURL)
        let attrs = try FileManager.default.attributesOfItem(atPath: sessionDir.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o700)

        // Directory row must be rejected gracefully
        do {
            _ = try await service.extractEntryForPreview(archiveURL: created.outputURL, row: dirRow, encoding: .auto)
            XCTFail("Directory preview should fail with directoryNotPreviewable")
        } catch let err as ArchivePreviewService.PreviewError {
            XCTAssertEqual(err, .directoryNotPreviewable)
        }

        // Oversized entry must be rejected before extraction
        do {
            _ = try await service.extractEntryForPreview(archiveURL: created.outputURL, row: bigRow, encoding: .auto)
            XCTFail("Oversized file preview should fail with entryTooLarge")
        } catch let err as ArchivePreviewService.PreviewError {
            guard case .entryTooLarge = err else {
                XCTFail("Expected entryTooLarge, got \(err)")
                return
            }
        }

        // Session cleanup removes all extracted temporary preview files completely
        service.cleanupSession()
        XCTAssertNil(service.sessionDirectoryURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionDir.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: extractedPNG.path))

        // Orphaned preview directory cleanup sweeps dead-PID QuickZipPreview-* directories and ignores unrelated user folders
        let orphanDir = previewRoot.appendingPathComponent("QuickZipPreview-\(UUID().uuidString)", isDirectory: true)
        let userDir = previewRoot.appendingPathComponent("UserFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        try "quickzip-preview-v1\npid=999999\ntimestamp=1\n".write(
            to: orphanDir.appendingPathComponent(ArchivePreviewService.markerFileName),
            atomically: true,
            encoding: .utf8
        )
        let removed = ArchivePreviewService.cleanupOrphanedPreviewDirectories(in: previewRoot)
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: userDir.path))

        model.closeArchiveSession()
    }

    func testDragOutAsyncExtractProgressFailureAndOneClickRetryRecovery() async throws {
        let src = tempDir.appendingPathComponent("DragSource", isDirectory: true)
        try FileManager.default.createDirectory(at: src.appendingPathComponent("Nested"), withIntermediateDirectories: true)
        let reportData = Data("Quarterly Report 2026\n".utf8)
        let nestedData = Data("Nested Detail\n".utf8)
        try reportData.write(to: src.appendingPathComponent("Report.txt"))
        try nestedData.write(to: src.appendingPathComponent("Nested/Detail.txt"))

        let created = try ArchiveEngine().create(CreateRequest(
            inputURLs: [
                src.appendingPathComponent("Report.txt"),
                src.appendingPathComponent("Nested"),
            ],
            destinationDirectory: tempDir,
            baseName: "DragBundle",
            format: .zip
        ))

        let entries = try ArchiveEngine().list(url: created.outputURL)
        let reportEntry = try XCTUnwrap(entries.first { $0.path == "Report.txt" })

        let windowID = UUID()
        let coordinator = GlobalArchiveTaskCoordinator.shared
        defer { coordinator.dismissCompletedCapsule(for: windowID) }

        // Ensure coordinator is idle before test
        let idleDeadline = Date().addingTimeInterval(3.0)
        while coordinator.isEngineBusy && Date() < idleDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }

        // 1. Trigger drag-out into a non-existent directory so the first attempt deterministically fails
        let dropDir = tempDir.appendingPathComponent("DelayedFinderTarget", isDirectory: true)
        let context = DragOutExtractContext(
            ownerWindowID: windowID,
            archiveURL: created.outputURL,
            destinationDirectory: dropDir,
            selectedEntryIDs: [reportEntry.id],
            selectedDirectoryPaths: ["Nested"],
            stripPathPrefix: nil,
            encoding: .auto,
            itemDisplaySummary: "2 个项目"
        )

        let startedFail = coordinator.startDragOutExtract(context: context)
        XCTAssertTrue(startedFail)

        let failDeadline = Date().addingTimeInterval(3.0)
        while coordinator.isEngineBusy && Date() < failDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        let failedCapsule = try XCTUnwrap(coordinator.capsuleState(for: windowID))
        XCTAssertEqual(failedCapsule.kind, .dragOutExtract)
        XCTAssertEqual(failedCapsule.phase, .failed)
        XCTAssertTrue(failedCapsule.canRetry, "Failed drag-out must expose retry action in Dynamic Island capsule")
        XCTAssertEqual(failedCapsule.retryableDragOutContext, context)

        // 2. Fix destination condition (create drop dir + pre-place colliding Report.txt to verify safe non-overwrite)
        try FileManager.default.createDirectory(at: dropDir, withIntermediateDirectories: true)
        let existingReport = dropDir.appendingPathComponent("Report.txt")
        try Data("EXISTING_DO_NOT_OVERWRITE".utf8).write(to: existingReport)

        // 3. One-click retry must recover asynchronously and succeed cleanly
        let retried = coordinator.retryLastFailedDragOut(for: windowID)
        XCTAssertTrue(retried)

        let retryDeadline = Date().addingTimeInterval(3.0)
        while coordinator.isEngineBusy && Date() < retryDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        let recoveredCapsule = try XCTUnwrap(coordinator.capsuleState(for: windowID))
        XCTAssertEqual(recoveredCapsule.kind, .dragOutExtract)
        XCTAssertEqual(recoveredCapsule.phase, .succeeded)
        XCTAssertFalse(recoveredCapsule.canRetry)

        // Verify original file untouched, auto-incremented file created, and dragged folder extracted
        XCTAssertEqual(try Data(contentsOf: existingReport), Data("EXISTING_DO_NOT_OVERWRITE".utf8))
        XCTAssertEqual(try Data(contentsOf: dropDir.appendingPathComponent("Report (2).txt")), reportData)
        XCTAssertEqual(try Data(contentsOf: dropDir.appendingPathComponent("Nested/Detail.txt")), nestedData)
    }
}
