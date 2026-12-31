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

        // Verify exact spec hex tokens across all 4 paired AAA presets
        XCTAssertEqual(QuickSuiteThemePreset.classic.palette(isDark: false).canvasHex, 0xFFFFFF)
        XCTAssertEqual(QuickSuiteThemePreset.classic.palette(isDark: true).accentHex, 0x4DA3FF)
        XCTAssertEqual(QuickSuiteThemePreset.paperBasalt.palette(isDark: false).canvasHex, 0xFAF8F2)
        XCTAssertEqual(QuickSuiteThemePreset.paperBasalt.palette(isDark: true).accentHex, 0xF0915A)
        XCTAssertEqual(QuickSuiteThemePreset.mossPine.palette(isDark: false).accentHex, 0x386C2E)
        XCTAssertEqual(QuickSuiteThemePreset.mossPine.palette(isDark: true).canvasHex, 0x0E1714)
        XCTAssertEqual(QuickSuiteThemePreset.glacierTide.palette(isDark: false).accentHex, 0x1F6F8B)
        XCTAssertEqual(QuickSuiteThemePreset.glacierTide.palette(isDark: true).canvasHex, 0x0B1622)
    }
}
