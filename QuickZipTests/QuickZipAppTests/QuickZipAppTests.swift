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
}
