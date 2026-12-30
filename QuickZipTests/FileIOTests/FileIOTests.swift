import ArchiveCore
import Darwin
import Foundation
import XCTest

final class FileIOTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickZipFileIOTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testSafePathValidatorRejectsTraversalAbsoluteDriveNulControlAndDepth() throws {
        // Valid relative paths
        let valid = try SafePathValidator.validate(rawPath: "docs/2026/报告.pdf", isDirectory: false)
        XCTAssertEqual(valid.components, ["docs", "2026", "报告.pdf"])
        XCTAssertEqual(valid.relativePath, "docs/2026/报告.pdf")

        // Traversal & unsafe patterns
        let badPaths = [
            "../outside.txt",
            "a/../../outside.txt",
            "./sneaky.txt",
            "dir/./file.txt",
            "/etc/passwd",
            "\\Windows\\System32\\evil.dll",
            "C:/evil.txt",
            "D:\\evil.txt",
            "null\0byte.txt",
            "ctrl\u{07}bell.txt",
            String(repeating: "a", count: 256) + ".txt",
        ]
        for p in badPaths {
            XCTAssertThrowsError(try SafePathValidator.validate(rawPath: p, isDirectory: false), "Expected rejection for \(p)") { err in
                guard case ArchiveError.unsafeEntry = err else {
                    XCTFail("Expected unsafeEntry for \(p), got \(err)")
                    return
                }
            }
        }

        // Depth budget exceeded
        let deepPath = (1...65).map { "d\($0)" }.joined(separator: "/") + "/leaf.txt"
        XCTAssertThrowsError(try SafePathValidator.validate(rawPath: deepPath, isDirectory: false, maxDepth: 64)) { err in
            guard case ArchiveError.budgetExceeded = err else {
                XCTFail("Expected budgetExceeded, got \(err)")
                return
            }
        }
    }

    func testNamespaceTrackerDetectsCaseAndUnicodeNfcNfdAndFileDirCollisions() throws {
        // 1. Case collision
        do {
            let tracker = ExtractionNamespaceTracker()
            try tracker.register(try SafePathValidator.validate(rawPath: "Docs/Readme.txt", isDirectory: false))
            XCTAssertThrowsError(
                try tracker.register(try SafePathValidator.validate(rawPath: "docs/readme.txt", isDirectory: false))
            ) { err in
                guard case ArchiveError.pathCollision = err else {
                    XCTFail("Expected pathCollision, got \(err)")
                    return
                }
            }
        }

        // 2. Unicode NFC vs NFD collision ("café.txt" composed vs decomposed)
        do {
            let tracker = ExtractionNamespaceTracker()
            let nfc = "caf\u{00E9}.txt"
            let nfd = "cafe\u{0301}.txt"
            XCTAssertNotEqual(Array(nfc.utf8), Array(nfd.utf8))
            try tracker.register(try SafePathValidator.validate(rawPath: nfc, isDirectory: false))
            XCTAssertThrowsError(
                try tracker.register(try SafePathValidator.validate(rawPath: nfd, isDirectory: false))
            ) { err in
                guard case ArchiveError.pathCollision = err else {
                    XCTFail("Expected pathCollision for NFC/NFD, got \(err)")
                    return
                }
            }
        }

        // 3. File vs Directory collision (both orders)
        do {
            let tracker = ExtractionNamespaceTracker()
            try tracker.register(try SafePathValidator.validate(rawPath: "assets", isDirectory: false))
            XCTAssertThrowsError(
                try tracker.register(try SafePathValidator.validate(rawPath: "assets/logo.png", isDirectory: false))
            ) { err in
                guard case ArchiveError.pathCollision = err else {
                    XCTFail("Expected pathCollision, got \(err)")
                    return
                }
            }
        }

        do {
            let tracker = ExtractionNamespaceTracker()
            try tracker.register(try SafePathValidator.validate(rawPath: "assets/logo.png", isDirectory: false))
            XCTAssertThrowsError(
                try tracker.register(try SafePathValidator.validate(rawPath: "assets", isDirectory: false))
            ) { err in
                guard case ArchiveError.pathCollision = err else {
                    XCTFail("Expected pathCollision, got \(err)")
                    return
                }
            }
        }

        // 4. Identical directory registered twice is idempotent
        do {
            let tracker = ExtractionNamespaceTracker()
            try tracker.register(try SafePathValidator.validate(rawPath: "folder/", isDirectory: true))
            try tracker.register(try SafePathValidator.validate(rawPath: "folder/", isDirectory: true))
            try tracker.register(try SafePathValidator.validate(rawPath: "folder/file.txt", isDirectory: false))
        }
    }

    func testDirFDWriterRefusesSymlinkEscapeAndAppliesSafePermissions() throws {
        let outsideDir = tempDir.appendingPathComponent("outside", isDirectory: true)
        let stagingDir = tempDir.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        // Pre-plant a symlink inside staging pointing outside
        let evilLink = stagingDir.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: evilLink, withDestinationURL: outsideDir)

        let writer = try DirFDWriter(rootDirectoryURL: stagingDir)
        defer { writer.close() }

        XCTAssertThrowsError(try writer.createRegularFile(components: ["escape", "pwned.txt"])) { err in
            guard case ArchiveError.unsafeEntry = err else {
                XCTFail("Expected unsafeEntry on symlink traversal, got \(err)")
                return
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outsideDir.appendingPathComponent("pwned.txt").path))

        // Regular safe write checks mode 0644 and bounded mtime
        let expectedDate = Date(timeIntervalSince1970: 1_736_850_240) // 2025-01-14
        let file = try writer.createRegularFile(components: ["sub", "hello.txt"], modificationDate: expectedDate)
        let data = Data("safe content".utf8)
        try data.withUnsafeBytes { raw in
            try file.writeAll(buffer: raw.baseAddress!, count: raw.count)
        }
        try file.finishAndClose()

        let createdPath = stagingDir.appendingPathComponent("sub/hello.txt").path
        var st = stat()
        XCTAssertEqual(lstat(createdPath, &st), 0)
        XCTAssertEqual(st.st_mode & 0o7777, 0o644, "Must not set SUID/SGID/execute bits")
        XCTAssertEqual(st.st_mtimespec.tv_sec, Int(expectedDate.timeIntervalSince1970))
    }

    func testAtomicCommitAutoIncrementsAndPreservesCompoundExtensions() throws {
        // Seed pre-existing files & folders
        let existingZip = tempDir.appendingPathComponent("Report.zip")
        try Data("ORIGINAL_ZIP".utf8).write(to: existingZip)

        let existingTgz = tempDir.appendingPathComponent("Backup.tar.gz")
        try Data("ORIGINAL_TGZ".utf8).write(to: existingTgz)

        let existingDir = tempDir.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)
        try Data("KEEP_ME".utf8).write(to: existingDir.appendingPathComponent("keep.txt"))

        // Commit conflicting ZIP
        let ws1 = try StagingWorkspace(in: tempDir)
        try Data("NEW_ZIP_2".utf8).write(to: ws1.payloadFileURL())
        let url1 = try ws1.commit(stagedItemName: "output.tmp", desiredName: "Report.zip", preserveExtension: true)
        XCTAssertEqual(url1.lastPathComponent, "Report (2).zip")
        XCTAssertEqual(try Data(contentsOf: existingZip), Data("ORIGINAL_ZIP".utf8))
        XCTAssertEqual(try Data(contentsOf: url1), Data("NEW_ZIP_2".utf8))

        // Commit conflicting TAR.GZ
        let ws2 = try StagingWorkspace(in: tempDir)
        try Data("NEW_TGZ_2".utf8).write(to: ws2.payloadFileURL())
        let url2 = try ws2.commit(stagedItemName: "output.tmp", desiredName: "Backup.tar.gz", preserveExtension: true)
        XCTAssertEqual(url2.lastPathComponent, "Backup (2).tar.gz")
        XCTAssertEqual(try Data(contentsOf: existingTgz), Data("ORIGINAL_TGZ".utf8))

        // Commit conflicting Directory
        let ws3 = try StagingWorkspace(in: tempDir)
        let payloadDir = try ws3.createPayloadDirectory()
        try Data("EXTRACTED_2".utf8).write(to: payloadDir.appendingPathComponent("a.txt"))
        let url3 = try ws3.commit(stagedItemName: "payload", desiredName: "Assets", preserveExtension: false)
        XCTAssertEqual(url3.lastPathComponent, "Assets (2)")
        XCTAssertEqual(try Data(contentsOf: existingDir.appendingPathComponent("keep.txt")), Data("KEEP_ME".utf8))
        XCTAssertEqual(try Data(contentsOf: url3.appendingPathComponent("a.txt")), Data("EXTRACTED_2".utf8))

        // No leftover staging directories
        let remaining = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
            .filter { $0.hasPrefix(StagingWorkspace.stagingPrefix) }
        XCTAssertTrue(remaining.isEmpty, "Leftover staging found: \(remaining)")
    }

    func testConcurrentAtomicCommitProducesDistinctNamesWithoutOverwriting() throws {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var urls: [URL] = []
            var errors: [Error] = []
            func addURL(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
            func addError(_ error: Error) { lock.lock(); errors.append(error); lock.unlock() }
        }

        let count = 8
        let group = DispatchGroup()
        let collector = Collector()
        let dest = tempDir!

        for i in 0..<count {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                do {
                    let ws = try StagingWorkspace(in: dest)
                    try Data("PAYLOAD_\(i)".utf8).write(to: ws.payloadFileURL())
                    let out = try ws.commit(stagedItemName: "output.tmp", desiredName: "SameName.zip", preserveExtension: true)
                    collector.addURL(out)
                } catch {
                    collector.addError(error)
                }
            }
        }

        group.wait()
        XCTAssertTrue(collector.errors.isEmpty, "Concurrent commit errors: \(collector.errors)")
        XCTAssertEqual(collector.urls.count, count)
        XCTAssertEqual(Set(collector.urls.map(\.lastPathComponent)).count, count, "Every concurrent commit must get a distinct filename")

        let payloads = try Set(collector.urls.map { try String(contentsOf: $0, encoding: .utf8) })
        let expected = Set((0..<count).map { "PAYLOAD_\($0)" })
        XCTAssertEqual(payloads, expected)
    }

    func testSourceFingerprintDetectsMutation() throws {
        let file = tempDir.appendingPathComponent("source.bin")
        try Data("version-1".utf8).write(to: file)
        let fp = try SourceFingerprint.capture(url: file)
        XCTAssertNoThrow(try fp.verifyUnchanged())

        // Mutate file
        try Data("version-2-longer".utf8).write(to: file)
        XCTAssertThrowsError(try fp.verifyUnchanged()) { err in
            guard case ArchiveError.sourceChanged = err else {
                XCTFail("Expected sourceChanged, got \(err)")
                return
            }
        }
    }

    func testDiskBudgetGuardEnforcesEntryWrittenAndFreeSpaceLimits() throws {
        let tightBudget = ResourceBudget(
            maxEntries: 2,
            maxDirectoryDepth: 4,
            maxTotalWrittenBytes: 1024,
            maxDeclaredLogicalBytes: 2048,
            minFreeSpaceReserveBytes: 1
        )
        let guard1 = DiskBudgetGuard(budget: tightBudget, targetVolumeURL: tempDir)
        try guard1.recordEntry(declaredSize: 512)
        try guard1.recordEntry(declaredSize: 512)
        XCTAssertThrowsError(try guard1.recordEntry(declaredSize: 1)) { err in
            guard case ArchiveError.budgetExceeded = err else {
                XCTFail("Expected budgetExceeded on entry count, got \(err)")
                return
            }
        }

        try guard1.recordWrittenBytes(1024)
        XCTAssertThrowsError(try guard1.recordWrittenBytes(1)) { err in
            guard case ArchiveError.budgetExceeded = err else {
                XCTFail("Expected budgetExceeded on written bytes, got \(err)")
                return
            }
        }

        // Impossible free space requirement must fail preflight cleanly
        let impossibleBudget = ResourceBudget(minFreeSpaceReserveBytes: UInt64.max / 2)
        let guard2 = DiskBudgetGuard(budget: impossibleBudget, targetVolumeURL: tempDir)
        XCTAssertThrowsError(try guard2.checkPreflightDiskSpace(estimatedOutputBytes: 1024)) { err in
            guard case ArchiveError.insufficientDiskSpace = err else {
                XCTFail("Expected insufficientDiskSpace, got \(err)")
                return
            }
        }
    }

    func testStagingCleanerRemovesOrphanedAndKeepsLiveAndUserDirs() throws {
        // Create a live workspace (owned by current PID)
        let liveWS = try StagingWorkspace(in: tempDir)
        defer { liveWS.cleanup() }

        // Create a simulated orphaned workspace from a non-existent dead PID
        let orphanDir = tempDir.appendingPathComponent(StagingWorkspace.stagingPrefix + "ORPHAN-TEST", isDirectory: true)
        try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        try "quickzip-staging-v1\npid=999999\ntimestamp=1700000000\n".write(
            to: orphanDir.appendingPathComponent(StagingWorkspace.markerFileName),
            atomically: true,
            encoding: .utf8
        )
        try Data("garbage".utf8).write(to: orphanDir.appendingPathComponent("partial.tmp"))

        // Create an unrelated user hidden directory that MUST NOT be touched
        let userHidden = tempDir.appendingPathComponent(".QuickZipStaging-NotOurs", isDirectory: true)
        try FileManager.default.createDirectory(at: userHidden, withIntermediateDirectories: true)
        try Data("user-data".utf8).write(to: userHidden.appendingPathComponent("keep.txt"))

        let removed = StagingCleaner.cleanupOrphanedStaging(in: tempDir)
        XCTAssertEqual(removed, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: liveWS.stagingDirectoryURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: userHidden.appendingPathComponent("keep.txt").path))
    }
}
