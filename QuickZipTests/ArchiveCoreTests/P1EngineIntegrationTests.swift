import ArchiveCore
import Darwin
import Foundation
import XCTest

final class P1EngineIntegrationTests: XCTestCase {
    private var tempDir: URL!
    private let engine = ArchiveEngine()

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ArchiveCoreTests
            .deletingLastPathComponent() // QuickZipTests
            .deletingLastPathComponent() // repo root
    }

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickZipP1Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    private func runTool(_ executable: String, args: [String]) throws -> (Int32, String, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (proc.terminationStatus, outStr, errStr)
    }

    private func find7zz() -> String? {
        for candidate in ["/opt/homebrew/bin/7zz", "/usr/local/bin/7zz"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private func assertNoLeftoverStaging(in dir: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix(StagingWorkspace.stagingPrefix) }
        XCTAssertTrue(leftovers.isEmpty, "Unexpected staging leftover: \(leftovers)", file: file, line: line)
    }

    /// Writes a minimal uncompressed PKZIP archive with arbitrary raw entry filenames for security tests.
    private func writeRawTestZip(to url: URL, entries: [(nameBytes: [UInt8], payload: Data)]) throws {
        var local = Data()
        var central = Data()

        func appendLE16(_ data: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendLE32(_ data: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        // Standard IEEE CRC-32
        func crc32(_ data: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for b in data {
                crc ^= UInt32(b)
                for _ in 0..<8 {
                    crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
                }
            }
            return crc ^ 0xFFFF_FFFF
        }

        for item in entries {
            let crc = crc32(item.payload)
            let sz = UInt32(item.payload.count)
            let nameLen = UInt16(item.nameBytes.count)
            let offset = UInt32(local.count)

            // Local file header (method 0 = Store, UTF-8 flag bit 11)
            appendLE32(&local, 0x0403_4B50)
            appendLE16(&local, 20)
            appendLE16(&local, 0x0800)
            appendLE16(&local, 0)
            appendLE16(&local, 0)
            appendLE16(&local, 0x5421)
            appendLE32(&local, crc)
            appendLE32(&local, sz)
            appendLE32(&local, sz)
            appendLE16(&local, nameLen)
            appendLE16(&local, 0)
            local.append(contentsOf: item.nameBytes)
            local.append(item.payload)

            // Central directory header
            appendLE32(&central, 0x0201_4B50)
            appendLE16(&central, 20)
            appendLE16(&central, 20)
            appendLE16(&central, 0x0800)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0x5421)
            appendLE32(&central, crc)
            appendLE32(&central, sz)
            appendLE32(&central, sz)
            appendLE16(&central, nameLen)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE16(&central, 0)
            appendLE32(&central, 0)
            appendLE32(&central, offset)
            central.append(contentsOf: item.nameBytes)
        }

        var eocd = Data()
        appendLE32(&eocd, 0x0605_4B50)
        appendLE16(&eocd, 0)
        appendLE16(&eocd, 0)
        appendLE16(&eocd, UInt16(entries.count))
        appendLE16(&eocd, UInt16(entries.count))
        appendLE32(&eocd, UInt32(central.count))
        appendLE32(&eocd, UInt32(local.count))
        appendLE16(&eocd, 0)

        var full = Data()
        full.append(local)
        full.append(central)
        full.append(eocd)
        try full.write(to: url)
    }

    private func openFDCount() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }

    // MARK: - Tests

    func testCreateZipFastModeUsesPerEntryStoreForMediaAndInteropsWithDittoAnd7zz() throws {
        let srcDir = tempDir.appendingPathComponent("fast_mix", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let textFile = srcDir.appendingPathComponent("notes.txt")
        let textData = Data(String(repeating: "QuickZip compressible text line!\n", count: 1000).utf8)
        try textData.write(to: textFile)

        let photoFile = srcDir.appendingPathComponent("photo.jpg")
        let photoBytes: [UInt8] = (0..<(64 * 1024)).map { (idx: Int) -> UInt8 in
            UInt8((idx * 73 + 19) & 0xFF)
        }
        let photoData = Data(photoBytes)
        try photoData.write(to: photoFile)

        let outDir = tempDir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let res = try engine.create(CreateRequest(
            inputURLs: [srcDir],
            destinationDirectory: outDir,
            baseName: "FastBundle.zip", // verify duplicate extension normalization
            format: .zip,
            level: .fast
        ))

        XCTAssertEqual(res.outputURL.lastPathComponent, "FastBundle.zip")
        XCTAssertEqual(res.archivedFiles, 2)
        try assertNoLeftoverStaging(in: outDir)

        // Verify with macOS ditto
        let dittoOut = tempDir.appendingPathComponent("ditto_out", isDirectory: true)
        let (rcD, _, errD) = try runTool("/usr/bin/ditto", args: ["-x", "-k", res.outputURL.path, dittoOut.path])
        XCTAssertEqual(rcD, 0, "macOS ditto failed: \(errD)")
        XCTAssertEqual(try Data(contentsOf: dittoOut.appendingPathComponent("fast_mix/notes.txt")), textData)
        XCTAssertEqual(try Data(contentsOf: dittoOut.appendingPathComponent("fast_mix/photo.jpg")), photoData)

        // Verify per-entry compression methods via 7zz -slt if available
        if let sevenZ = find7zz() {
            let (rc7, out7, err7) = try runTool(sevenZ, args: ["l", "-slt", res.outputURL.path])
            XCTAssertEqual(rc7, 0, "7zz l failed: \(err7)")
            XCTAssertTrue(out7.contains("Method = Store"), "Expected photo.jpg to use Store:\n\(out7)")
            XCTAssertTrue(out7.contains("Method = Deflate"), "Expected notes.txt to use Deflate:\n\(out7)")
        }
    }

    func testCreate7zAndTarGzWithAutoIncrementAndMetadataFilter() throws {
        let srcDir = tempDir.appendingPathComponent("proj", isDirectory: true)
        let emptySub = srcDir.appendingPathComponent("empty_sub", isDirectory: true)
        let macosx = srcDir.appendingPathComponent("__MACOSX", isDirectory: true)
        try FileManager.default.createDirectory(at: emptySub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macosx, withIntermediateDirectories: true)

        try Data("ds".utf8).write(to: srcDir.appendingPathComponent(".DS_Store"))
        try Data("ghost".utf8).write(to: macosx.appendingPathComponent("._a"))
        try Data("*.log\n".utf8).write(to: srcDir.appendingPathComponent(".gitignore"))
        try Data().write(to: srcDir.appendingPathComponent("empty.txt"))
        try Data("hello 快捷压缩".utf8).write(to: srcDir.appendingPathComponent("中文.txt"))

        let outDir = tempDir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Create 7z twice -> auto-increment without overwriting first
        let r1 = try engine.create(CreateRequest(
            inputURLs: [srcDir],
            destinationDirectory: outDir,
            baseName: "Release",
            format: .sevenZip,
            level: .standard,
            ignoreMacOSMetadata: true
        ))
        let r2 = try engine.create(CreateRequest(
            inputURLs: [srcDir],
            destinationDirectory: outDir,
            baseName: "Release",
            format: .sevenZip,
            level: .standard,
            ignoreMacOSMetadata: true
        ))
        XCTAssertEqual(r1.outputURL.lastPathComponent, "Release.7z")
        XCTAssertEqual(r2.outputURL.lastPathComponent, "Release (2).7z")
        try assertNoLeftoverStaging(in: outDir)

        // Create TAR.GZ twice -> preserve compound .tar.gz
        let t1 = try engine.create(CreateRequest(
            inputURLs: [srcDir],
            destinationDirectory: outDir,
            baseName: "Snapshot.tar.gz",
            format: .tarGz,
            level: .standard
        ))
        let t2 = try engine.create(CreateRequest(
            inputURLs: [srcDir],
            destinationDirectory: outDir,
            baseName: "Snapshot",
            format: .tarGz,
            level: .standard
        ))
        XCTAssertEqual(t1.outputURL.lastPathComponent, "Snapshot.tar.gz")
        XCTAssertEqual(t2.outputURL.lastPathComponent, "Snapshot (2).tar.gz")

        // Extract 7z safely and verify contents
        let extractOut = tempDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractOut, withIntermediateDirectories: true)
        let ex = try engine.extract(ExtractRequest(archiveURL: r1.outputURL, destinationDirectory: extractOut))
        XCTAssertEqual(ex.outputURL.lastPathComponent, "Release")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ex.outputURL.appendingPathComponent("proj/empty_sub").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ex.outputURL.appendingPathComponent("proj/.gitignore").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ex.outputURL.appendingPathComponent("proj/empty.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ex.outputURL.appendingPathComponent("proj/.DS_Store").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ex.outputURL.appendingPathComponent("proj/__MACOSX").path))
        XCTAssertEqual(try String(contentsOf: ex.outputURL.appendingPathComponent("proj/中文.txt"), encoding: .utf8), "hello 快捷压缩")
    }

    func testExtractSelectedDirectoryIncludesAllDescendants() throws {
        let root = tempDir.appendingPathComponent("tree", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Docs/Sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Images"), withIntermediateDirectories: true)
        try Data("doc-a".utf8).write(to: root.appendingPathComponent("Docs/a.txt"))
        try Data("doc-b".utf8).write(to: root.appendingPathComponent("Docs/Sub/b.txt"))
        try Data("img-1".utf8).write(to: root.appendingPathComponent("Images/pic.png"))

        let outDir = tempDir.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let created = try engine.create(CreateRequest(
            inputURLs: [root.appendingPathComponent("Docs"), root.appendingPathComponent("Images")],
            destinationDirectory: outDir,
            baseName: "Bundle",
            format: .zip
        ))

        let entries = try engine.list(url: created.outputURL)
        let docsDirEntry = try XCTUnwrap(entries.first { $0.kind == .directory && $0.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "Docs" })

        let ex = try engine.extract(ExtractRequest(
            archiveURL: created.outputURL,
            destinationDirectory: outDir,
            selectedEntryIDs: [docsDirEntry.id]
        ))

        XCTAssertEqual(ex.extractedFiles, 2)
        XCTAssertEqual(try String(contentsOf: ex.outputURL.appendingPathComponent("Docs/a.txt"), encoding: .utf8), "doc-a")
        XCTAssertEqual(try String(contentsOf: ex.outputURL.appendingPathComponent("Docs/Sub/b.txt"), encoding: .utf8), "doc-b")
        XCTAssertFalse(FileManager.default.fileExists(atPath: ex.outputURL.appendingPathComponent("Images").path))
    }

    func testExtractSingleFileStreamGzAutoIncrement() throws {
        let src = tempDir.appendingPathComponent("server.log")
        let payload = Data(String(repeating: "2026-12-30 OK\n", count: 500).utf8)
        try payload.write(to: src)

        let gzURL = tempDir.appendingPathComponent("server.log.gz")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        proc.arguments = ["-c", src.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        let compressed = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        try compressed.write(to: gzURL)

        let outDir = tempDir.appendingPathComponent("single_out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let r1 = try engine.extract(ExtractRequest(archiveURL: gzURL, destinationDirectory: outDir))
        let r2 = try engine.extract(ExtractRequest(archiveURL: gzURL, destinationDirectory: outDir))
        XCTAssertEqual(r1.outputURL.lastPathComponent, "server.log")
        XCTAssertEqual(r2.outputURL.lastPathComponent, "server (2).log")
        XCTAssertEqual(try Data(contentsOf: r1.outputURL), payload)
        XCTAssertEqual(try Data(contentsOf: r2.outputURL), payload)
        try assertNoLeftoverStaging(in: outDir)
    }

    func testPasswordProtectedZipWrongPasswordCleansStagingAndCorrectPasswordSucceeds() throws {
        guard let sevenZ = find7zz() else {
            throw XCTSkip("7zz not installed")
        }
        let secretFile = tempDir.appendingPathComponent("secret.txt")
        let secretData = Data("Top secret archive payload 2026".utf8)
        try secretData.write(to: secretFile)

        let aesZip = tempDir.appendingPathComponent("vault_aes256.zip")
        let (rc, _, err) = try runTool(sevenZ, args: ["a", "-tzip", "-mem=AES256", "-pPass#2026", aesZip.path, secretFile.path])
        XCTAssertEqual(rc, 0, err)

        let outDir = tempDir.appendingPathComponent("pw_out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // 1. Missing password -> PasswordRequired
        XCTAssertThrowsError(try engine.extract(ExtractRequest(archiveURL: aesZip, destinationDirectory: outDir))) { error in
            XCTAssertEqual(error as? ArchiveError, .passwordRequired)
        }
        try assertNoLeftoverStaging(in: outDir)

        // 2. Wrong password -> PasswordIncorrectOrCorrupt, zero partial output
        XCTAssertThrowsError(try engine.extract(ExtractRequest(archiveURL: aesZip, destinationDirectory: outDir, password: "Wrong"))) { error in
            guard case ArchiveError.passwordIncorrectOrCorrupt = error else {
                XCTFail("Expected passwordIncorrectOrCorrupt, got \(error)")
                return
            }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outDir.path).isEmpty)

        // 3. Correct password -> succeeds cleanly
        let ok = try engine.extract(ExtractRequest(archiveURL: aesZip, destinationDirectory: outDir, password: "Pass#2026"))
        XCTAssertEqual(try Data(contentsOf: ok.outputURL.appendingPathComponent("secret.txt")), secretData)
        try assertNoLeftoverStaging(in: outDir)
    }

    func testLegacyGBKAndShiftJISExtractEndToEnd() throws {
        let fixtures = Self.repoRoot.appendingPathComponent("QuickZipTests/Fixtures", isDirectory: true)
        let outDir = tempDir.appendingPathComponent("legacy_out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let gbkRes = try engine.extract(ExtractRequest(
            archiveURL: fixtures.appendingPathComponent("legacy_gbk.zip"),
            destinationDirectory: outDir,
            encoding: .gbk
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: gbkRes.outputURL.appendingPathComponent("财务报表/2026年度汇总.txt").path))

        let sjisRes = try engine.extract(ExtractRequest(
            archiveURL: fixtures.appendingPathComponent("legacy_sjis.zip"),
            destinationDirectory: outDir,
            encoding: .shiftJIS
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sjisRes.outputURL.appendingPathComponent("資料/設計メモ.txt").path))
    }

    func testMaliciousZipTraversalAndCollisionsRejectedWithZeroDestinationPollution() throws {
        let outDir = tempDir.appendingPathComponent("sec_out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // 1. Path traversal ../evil.txt
        let travZip = tempDir.appendingPathComponent("traversal.zip")
        try writeRawTestZip(to: travZip, entries: [
            (Array("../evil.txt".utf8), Data("bad".utf8)),
        ])
        XCTAssertThrowsError(try engine.extract(ExtractRequest(archiveURL: travZip, destinationDirectory: outDir))) { err in
            guard case ArchiveError.unsafeEntry = err else {
                XCTFail("Expected unsafeEntry, got \(err)")
                return
            }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outDir.path).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("evil.txt").path))

        // 2. Case collision inside archive (A.txt & a.txt)
        let caseZip = tempDir.appendingPathComponent("case_collision.zip")
        try writeRawTestZip(to: caseZip, entries: [
            (Array("A.txt".utf8), Data("1".utf8)),
            (Array("a.txt".utf8), Data("2".utf8)),
        ])
        XCTAssertThrowsError(try engine.extract(ExtractRequest(archiveURL: caseZip, destinationDirectory: outDir))) { err in
            guard case ArchiveError.pathCollision = err else {
                XCTFail("Expected pathCollision, got \(err)")
                return
            }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outDir.path).isEmpty)

        // 3. Unicode NFC vs NFD collision
        let nfcZip = tempDir.appendingPathComponent("nfc_nfd.zip")
        try writeRawTestZip(to: nfcZip, entries: [
            (Array("caf\u{00E9}.txt".utf8), Data("1".utf8)),
            (Array("cafe\u{0301}.txt".utf8), Data("2".utf8)),
        ])
        XCTAssertThrowsError(try engine.extract(ExtractRequest(archiveURL: nfcZip, destinationDirectory: outDir))) { err in
            guard case ArchiveError.pathCollision = err else {
                XCTFail("Expected pathCollision, got \(err)")
                return
            }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outDir.path).isEmpty)
    }

    func testCorruptedTruncatedArchiveProtectsExistingOutputAndCleansStaging() throws {
        let src = tempDir.appendingPathComponent("big.txt")
        try Data(String(repeating: "corrupt-test-block-0123456789\n", count: 5000).utf8).write(to: src)

        let outDir = tempDir.appendingPathComponent("corrupt_out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let validZip = try engine.create(CreateRequest(
            inputURLs: [src],
            destinationDirectory: outDir,
            baseName: "Broken",
            format: .zip
        )).outputURL

        // Truncate archive to 50%
        let raw = try Data(contentsOf: validZip)
        let brokenZip = tempDir.appendingPathComponent("Broken.zip")
        try raw.prefix(raw.count / 2).write(to: brokenZip)

        // Pre-place an existing directory named "Broken"
        let existing = outDir.appendingPathComponent("Broken", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try Data("SAFE_EXISTING".utf8).write(to: existing.appendingPathComponent("important.txt"))

        XCTAssertThrowsError(try engine.extract(ExtractRequest(archiveURL: brokenZip, destinationDirectory: outDir)))
        try assertNoLeftoverStaging(in: outDir)

        // Existing output completely untouched, no "Broken (2)" partial directory created
        XCTAssertEqual(try Data(contentsOf: existing.appendingPathComponent("important.txt")), Data("SAFE_EXISTING".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outDir.appendingPathComponent("Broken (2)").path))
    }

    func testMidStreamCancellationCleansStagingAndReportsCancelledPhase() throws {
        final class PhaseRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [TaskPhase] = []
            func append(_ phase: TaskPhase) { lock.lock(); items.append(phase); lock.unlock() }
            func snapshot() -> [TaskPhase] { lock.lock(); defer { lock.unlock() }; return items }
        }

        // Generate 48 MiB of incompressible random data quickly via arc4random_buf (~15 ms)
        // so ZIP high compression spans multiple 200 ms throttled progress windows (~800 ms total).
        let bigFile = tempDir.appendingPathComponent("cancel_payload.bin")
        var block = Data(count: 2 * 1024 * 1024)
        FileManager.default.createFile(atPath: bigFile.path, contents: nil)
        let fh = try FileHandle(forWritingTo: bigFile)
        for _ in 0..<24 {
            block.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress {
                    arc4random_buf(base, raw.count)
                }
            }
            try fh.write(contentsOf: block)
        }
        try fh.close()

        let outDir = tempDir.appendingPathComponent("cancel_out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let token = CancellationToken()
        let recorder = PhaseRecorder()

        // Also trigger concurrent thread cancellation after 120 ms to exercise TSan across C/Swift boundary
        let cancelTimer = DispatchQueue.global(qos: .userInitiated)
        cancelTimer.asyncAfter(deadline: .now() + .milliseconds(120)) {
            token.cancel()
        }

        XCTAssertThrowsError(
            try engine.create(
                CreateRequest(
                    inputURLs: [bigFile],
                    destinationDirectory: outDir,
                    baseName: "Cancelled",
                    format: .zip,
                    level: .high
                ),
                cancellation: token,
                onProgress: { progress in
                    recorder.append(progress.phase)
                    if progress.phase == .running && progress.processedBytes >= 1024 * 1024 {
                        token.cancel()
                    }
                }
            )
        ) { err in
            XCTAssertEqual(err as? ArchiveError, .cancelled)
        }

        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outDir.path).isEmpty, "Cancelled create must leave zero output or staging")
        let phases = recorder.snapshot()
        XCTAssertTrue(phases.contains(.cancelling), "Expected .cancelling transition, got \(phases)")
        XCTAssertTrue(phases.contains(.cancelled), "Expected .cancelled terminal state, got \(phases)")
    }

    func testProgressThrottlerBoundsFrequencyAndAlwaysDeliversTerminalState() {
        final class ProgressRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [TaskProgress] = []
            func append(_ progress: TaskProgress) { lock.lock(); items.append(progress); lock.unlock() }
            func snapshot() -> [TaskProgress] { lock.lock(); defer { lock.unlock() }; return items }
        }

        let recorder = ProgressRecorder()
        let throttler = ProgressThrottler(maxFrequencyHz: 5.0) { p in
            recorder.append(p)
        }

        let id = UUID()
        throttler.publish(TaskProgress(taskID: id, phase: .preparing))
        for i in 1...1000 {
            throttler.publish(TaskProgress(taskID: id, phase: .running, processedBytes: UInt64(i * 1024), totalBytes: 1_024_000))
        }
        throttler.publish(TaskProgress(taskID: id, phase: .finalizing, processedBytes: 1_024_000, totalBytes: 1_024_000))
        throttler.publish(TaskProgress(taskID: id, phase: .succeeded, processedBytes: 1_024_000, totalBytes: 1_024_000))

        let received = recorder.snapshot()
        XCTAssertEqual(received.first?.phase, .preparing)
        XCTAssertEqual(received.last?.phase, .succeeded)
        XCTAssertLessThan(received.count, 20, "1000 rapid updates within milliseconds must coalesce sharply, got \(received.count)")
    }

    func test30RoundsMixedOperationsLeaveZeroFDGrowthAndZeroStagingLeftovers() throws {
        let srcDir = tempDir.appendingPathComponent("loop_src", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        try Data(String(repeating: "Round test content\n", count: 400).utf8).write(to: srcDir.appendingPathComponent("a.txt"))
        try Data(repeating: 0xAB, count: 32 * 1024).write(to: srcDir.appendingPathComponent("b.bin"))

        let outDir = tempDir.appendingPathComponent("loop_out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        func runOneRound(_ round: Int) throws {
            let fmt: WritableArchiveFormat = (round % 3 == 0) ? .zip : ((round % 3 == 1) ? .sevenZip : .tarGz)
            let created = try engine.create(CreateRequest(
                inputURLs: [srcDir],
                destinationDirectory: outDir,
                baseName: "Round_\(round)",
                format: fmt,
                level: .fast
            ))
            _ = try engine.inspect(url: created.outputURL)
            let entries = try engine.list(url: created.outputURL)
            XCTAssertGreaterThanOrEqual(entries.count, 2)

            if round % 5 == 0 {
                // Exercise cancelled path
                let tok = CancellationToken()
                tok.cancel()
                XCTAssertThrowsError(try engine.extract(ExtractRequest(archiveURL: created.outputURL, destinationDirectory: outDir), cancellation: tok))
            } else {
                let extracted = try engine.extract(ExtractRequest(archiveURL: created.outputURL, destinationDirectory: outDir))
                try FileManager.default.removeItem(at: extracted.outputURL)
            }
            try FileManager.default.removeItem(at: created.outputURL)
        }

        // 3 warmup rounds
        for r in 0..<3 { try runOneRound(r) }
        let baselineFDs = openFDCount()

        // 30 mixed rounds
        for r in 3..<33 { try runOneRound(r) }
        let afterFDs = openFDCount()

        try assertNoLeftoverStaging(in: outDir)
        XCTAssertLessThanOrEqual(afterFDs - baselineFDs, 1, "FD leak detected: baseline=\(baselineFDs), after 30 rounds=\(afterFDs)")
    }

    func testCreatePasswordProtectedZipAES256AndZipCryptoRoundTrip() throws {
        let srcDir = tempDir.appendingPathComponent("secret_docs", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let secretContent = "Top Secret QuickZip AES-256 Payload 机密内容 2026\n"
        try Data(secretContent.utf8).write(to: srcDir.appendingPathComponent("contract.txt"))

        let outDir = tempDir.appendingPathComponent("enc_out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        for (label, encMode) in [("aes256", ArchiveWriteEncryption.aes256), ("zipcrypto", ArchiveWriteEncryption.zipCrypto)] {
            let password = "Qz!\(label)#2026"
            let created = try engine.create(CreateRequest(
                inputURLs: [srcDir],
                destinationDirectory: outDir,
                baseName: "Secret_\(label)",
                format: .zip,
                level: .standard,
                password: password,
                encryption: encMode
            ))

            let info = try engine.inspect(url: created.outputURL)
            XCTAssertTrue(info.hasEncryptedEntries, "Expected encrypted entries for \(label)")

            XCTAssertThrowsError(try engine.extract(ExtractRequest(
                archiveURL: created.outputURL,
                destinationDirectory: outDir
            ))) { err in
                XCTAssertEqual(err as? ArchiveError, .passwordRequired)
            }

            XCTAssertThrowsError(try engine.extract(ExtractRequest(
                archiveURL: created.outputURL,
                destinationDirectory: outDir,
                password: "WrongPassword"
            )))

            let extractOut = tempDir.appendingPathComponent("dec_\(label)", isDirectory: true)
            try FileManager.default.createDirectory(at: extractOut, withIntermediateDirectories: true)
            let ex = try engine.extract(ExtractRequest(
                archiveURL: created.outputURL,
                destinationDirectory: extractOut,
                password: password
            ))
            let decoded = try String(contentsOf: ex.outputURL.appendingPathComponent("secret_docs/contract.txt"), encoding: .utf8)
            XCTAssertEqual(decoded, secretContent)

            if let sevenZ = find7zz() {
                let (rc, _, err) = try runTool(sevenZ, args: ["t", "-p\(password)", created.outputURL.path])
                XCTAssertEqual(rc, 0, "7zz failed to verify \(label) encrypted zip: \(err)")
            }
        }
    }

    func testCreateAndExtractSplitVolumeArchiveAndSmartAntiNesting() throws {
        let srcDir = tempDir.appendingPathComponent("ProjectFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        var randomBytes = [UInt8](repeating: 0, count: 320 * 1024)
        arc4random_buf(&randomBytes, randomBytes.count)
        let blobData = Data(randomBytes)
        try blobData.write(to: srcDir.appendingPathComponent("payload.bin"))
        try Data("README".utf8).write(to: srcDir.appendingPathComponent("README.md"))

        let outDir = tempDir.appendingPathComponent("split_out", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let created = try engine.create(CreateRequest(
            inputURLs: [srcDir],
            destinationDirectory: outDir,
            baseName: "BigSplit",
            format: .zip,
            level: .fast,
            splitVolumeSizeBytes: 100 * 1024
        ))

        XCTAssertEqual(created.outputURL.lastPathComponent, "BigSplit.zip.001")
        XCTAssertGreaterThanOrEqual(created.splitPartURLs.count, 3)

        let info = try engine.inspect(url: created.splitPartURLs[1])
        XCTAssertTrue(info.isSplitArchive)
        XCTAssertEqual(info.splitPartCount, created.splitPartURLs.count)

        let smartOut = tempDir.appendingPathComponent("smart_out", isDirectory: true)
        try FileManager.default.createDirectory(at: smartOut, withIntermediateDirectories: true)
        let exSmart = try engine.extract(ExtractRequest(
            archiveURL: created.outputURL,
            destinationDirectory: smartOut,
            outputMode: .smartIntoDestination
        ))
        XCTAssertEqual(exSmart.outputURL.lastPathComponent, "ProjectFolder")
        XCTAssertEqual(try Data(contentsOf: exSmart.outputURL.appendingPathComponent("payload.bin")), blobData)

        let subOut = tempDir.appendingPathComponent("sub_out", isDirectory: true)
        try FileManager.default.createDirectory(at: subOut, withIntermediateDirectories: true)
        let exSub = try engine.extract(ExtractRequest(
            archiveURL: created.outputURL,
            destinationDirectory: subOut,
            outputMode: .intoSubfolder
        ))
        XCTAssertEqual(exSub.outputURL.lastPathComponent, "BigSplit")
        XCTAssertEqual(try Data(contentsOf: exSub.outputURL.appendingPathComponent("ProjectFolder/payload.bin")), blobData)
    }

    func testDragOutStripPrefixAndSyntheticDirectoryExtractionWithCollisionAutoIncrement() throws {
        // Build a raw ZIP that omits explicit directory records (common in legacy tools)
        let rawZip = tempDir.appendingPathComponent("nested_dragout.zip")
        try writeRawTestZip(to: rawZip, entries: [
            (Array("Docs/Guide/readme.md".utf8), Data("# Guide\nHello QuickZip".utf8)),
            (Array("Docs/Guide/notes.txt".utf8), Data("nested notes".utf8)),
            (Array("Docs/cover.png".utf8), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])),
        ])

        let entries = try engine.list(url: rawZip)
        let coverEntry = try XCTUnwrap(entries.first { $0.path == "Docs/cover.png" })

        let dropDir = tempDir.appendingPathComponent("finder_drop", isDirectory: true)
        try FileManager.default.createDirectory(at: dropDir, withIntermediateDirectories: true)

        // Pre-place an existing cover.png to verify non-overwriting atomic auto-increment
        let existingCover = dropDir.appendingPathComponent("cover.png")
        try Data("ORIGINAL_USER_FILE".utf8).write(to: existingCover)

        // 1. Drag out single nested file `Docs/cover.png` with stripPathPrefix `"Docs"`
        let singleDrop = try engine.extract(ExtractRequest(
            archiveURL: rawZip,
            destinationDirectory: dropDir,
            selectedEntryIDs: [coverEntry.id],
            stripPathPrefix: "Docs",
            outputMode: .directIntoDestination
        ))
        XCTAssertEqual(singleDrop.outputURL.lastPathComponent, "cover (2).png")
        XCTAssertEqual(try Data(contentsOf: existingCover), Data("ORIGINAL_USER_FILE".utf8))
        XCTAssertEqual(try Data(contentsOf: singleDrop.outputURL), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        try assertNoLeftoverStaging(in: dropDir)

        // 2. Drag out synthetic directory `Docs/Guide` (no explicit dir entry in ZIP) with stripPathPrefix `"Docs"`
        let dirDrop = try engine.extract(ExtractRequest(
            archiveURL: rawZip,
            destinationDirectory: dropDir,
            selectedEntryIDs: nil,
            selectedDirectoryPaths: ["Docs/Guide"],
            stripPathPrefix: "Docs",
            outputMode: .directIntoDestination
        ))
        XCTAssertEqual(dirDrop.outputURL.lastPathComponent, "Guide")
        XCTAssertEqual(
            try String(contentsOf: dirDrop.outputURL.appendingPathComponent("readme.md"), encoding: .utf8),
            "# Guide\nHello QuickZip"
        )
        XCTAssertEqual(
            try String(contentsOf: dirDrop.outputURL.appendingPathComponent("notes.txt"), encoding: .utf8),
            "nested notes"
        )
        try assertNoLeftoverStaging(in: dropDir)
    }
}
