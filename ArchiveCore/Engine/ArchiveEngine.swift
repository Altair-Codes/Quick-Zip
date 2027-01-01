import CLibArchive
import Darwin
import Foundation

public struct EngineVersions: Sendable, Codable {
    public let libarchive: String
    public let liblzma: String
}

public final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock()
        let v = cancelled
        lock.unlock()
        return v
    }
}

public struct ArchiveEngineConfig: Sendable {
    public var decoderMemoryLimitBytes: UInt64
    public var ioBufferSize: Int

    public static let defaultMemoryLimitBytes: UInt64 = 128 * 1024 * 1024
    public static let defaultIOBufferSize: Int = 256 * 1024

    public init(
        decoderMemoryLimitBytes: UInt64 = Self.defaultMemoryLimitBytes,
        ioBufferSize: Int = Self.defaultIOBufferSize
    ) {
        self.decoderMemoryLimitBytes = decoderMemoryLimitBytes
        self.ioBufferSize = ioBufferSize
    }
}

public struct CreateItem: Sendable {
    public let sourceURL: URL
    public let archivePath: String
    public let isDirectory: Bool
    public let fileSize: Int64
    public let modificationTime: Int64
    public let mode: UInt32
}

public struct ExtractSummary: Sendable, Codable {
    public let extractedFiles: Int
    public let extractedDirectories: Int
    public let totalBytesWritten: UInt64
}

public struct CreateSummary: Sendable, Codable {
    public let archivedFiles: Int
    public let archivedDirectories: Int
    public let inputBytesRead: UInt64
    public let outputFileSize: UInt64
}

public struct ArchiveEngine: Sendable {
    public let config: ArchiveEngineConfig

    /// Known already-compressed extensions that gain ~40x speed & ~98% CPU reduction using ZIP Store in fast mode.
    private static let preCompressedMediaExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "heic", "heif", "gif", "avif",
        "mp4", "m4v", "mov", "mkv", "webm", "avi",
        "mp3", "aac", "m4a", "ogg", "opus", "flac",
        "zip", "7z", "rar", "gz", "tgz", "xz", "txz", "bz2", "tbz2", "zst", "lz4", "dmg", "pkg"
    ]

    public init(config: ArchiveEngineConfig = ArchiveEngineConfig()) {
        self.config = config
    }

    public static func versions() -> EngineVersions {
        EngineVersions(
            libarchive: String(cString: qz_libarchive_version()),
            liblzma: String(cString: qz_liblzma_version())
        )
    }

    // MARK: - Inspect & List

    public func inspect(url: URL) throws -> ArchiveInspection {
        let splitDescriptor = try SplitArchiveSupport.resolveDescriptor(for: url)
        let reassembledHandle = try splitDescriptor.map {
            try ReassembledSplitArchiveHandle(descriptor: $0, ioBufferSize: config.ioBufferSize)
        }
        let targetURL = reassembledHandle?.reassembledArchiveURL ?? url

        var info = qz_inspect_info_t()
        let status = targetURL.path.withCString { cPath in
            qz_inspect_file(cPath, config.decoderMemoryLimitBytes, &info)
        }

        let fmt = mapFormat(info.format)
        let enc = mapEncryption(info.encryption)
        let rawFmt = extractCString(from: info.format_name)
        let rawFlt = extractCString(from: info.filter_name)
        let errMsg = extractCString(from: info.error_message)
        let isSplit = splitDescriptor != nil
        let partCount = splitDescriptor?.partURLs.count ?? 1

        if status != QZ_STATUS_OK {
            if let knownFmt = fmt, info.has_encrypted_headers {
                return ArchiveInspection(
                    format: knownFmt,
                    encryption: enc,
                    isSingleFileStream: info.is_single_file_stream,
                    hasEncryptedEntries: true,
                    hasEncryptedHeaders: true,
                    hasLegacyNonUTF8Names: info.has_legacy_non_utf8_names,
                    isZip64: info.is_zip64,
                    isSplitArchive: isSplit,
                    splitPartCount: partCount,
                    rawFormatName: rawFmt,
                    rawFilterName: rawFlt,
                    suggestedSingleFileName: nil
                )
            }
            throw mapStatus(status, message: errMsg)
        }

        guard let format = fmt else {
            throw ArchiveError.unsupportedFormat(errMsg.isEmpty ? "Unknown archive format" : errMsg)
        }

        let suggestedName: String? = format.isSingleFileStream
            ? Self.suggestSingleStreamOutputName(for: targetURL, format: format)
            : nil

        return ArchiveInspection(
            format: format,
            encryption: enc,
            isSingleFileStream: info.is_single_file_stream,
            hasEncryptedEntries: info.has_encrypted_entries,
            hasEncryptedHeaders: info.has_encrypted_headers,
            hasLegacyNonUTF8Names: info.has_legacy_non_utf8_names,
            isZip64: info.is_zip64,
            isSplitArchive: isSplit,
            splitPartCount: partCount,
            rawFormatName: rawFmt,
            rawFilterName: rawFlt,
            suggestedSingleFileName: suggestedName
        )
    }

    public func list(
        url: URL,
        encoding: FilenameEncoding = .auto,
        password: String? = nil,
        maxEntries: Int = ResourceBudget.default.maxEntries,
        cancellation: CancellationToken? = nil,
        onBatch: (([ArchiveEntry]) -> Void)? = nil
    ) throws -> [ArchiveEntry] {
        let splitDescriptor = try SplitArchiveSupport.resolveDescriptor(for: url)
        let reassembledHandle = try splitDescriptor.map {
            try ReassembledSplitArchiveHandle(descriptor: $0, ioBufferSize: config.ioBufferSize, cancellation: cancellation)
        }
        let targetURL = reassembledHandle?.reassembledArchiveURL ?? url

        var readerPtr: OpaquePointer?
        var errBuf = [CChar](repeating: 0, count: 512)
        let errLen = errBuf.count

        let openStatus = openReader(
            url: targetURL,
            encoding: encoding,
            password: password,
            readerOut: &readerPtr,
            errBuf: &errBuf
        )
        guard openStatus == QZ_STATUS_OK, let reader = readerPtr else {
            throw mapStatus(openStatus, message: cString(errBuf))
        }
        defer { qz_reader_close(reader) }

        var allEntries: [ArchiveEntry] = []
        var batch: [ArchiveEntry] = []
        let batchSize = 500
        batch.reserveCapacity(batchSize)

        while true {
            if cancellation?.isCancelled == true {
                throw ArchiveError.cancelled
            }
            var rawEntry = qz_entry_info_t()
            let st = qz_reader_next_entry(reader, &rawEntry, &errBuf, errLen)
            defer { qz_entry_info_dispose(&rawEntry) }

            if st == QZ_STATUS_EOF {
                break
            }
            if st != QZ_STATUS_OK {
                throw mapStatus(st, message: cString(errBuf))
            }

            if allEntries.count >= maxEntries {
                throw ArchiveError.budgetExceeded("Archive contains more than \(maxEntries) entries")
            }

            let path = rawEntry.pathname.map { String(cString: $0) } ?? ""
            let entry = ArchiveEntry(
                id: rawEntry.entry_id,
                path: path,
                kind: mapEntryKind(rawEntry.filetype),
                size: rawEntry.has_size ? rawEntry.size : nil,
                modificationDate: rawEntry.has_mtime ? Date(timeIntervalSince1970: TimeInterval(rawEntry.mtime_sec)) : nil,
                isEncrypted: rawEntry.is_encrypted,
                hasHardlink: rawEntry.has_hardlink
            )
            allEntries.append(entry)
            if onBatch != nil {
                batch.append(entry)
                if batch.count >= batchSize {
                    onBatch?(batch)
                    batch.removeAll(keepingCapacity: true)
                }
            }

            let skipStatus = qz_reader_skip_data(reader, &errBuf, errLen)
            if skipStatus != QZ_STATUS_OK && skipStatus != QZ_STATUS_EOF {
                if skipStatus != QZ_STATUS_ERR_PASSWORD_REQUIRED {
                    throw mapStatus(skipStatus, message: cString(errBuf))
                }
            }
        }

        if !batch.isEmpty {
            onBatch?(batch)
        }
        return allEntries
    }

    // MARK: - Production Safe Transactional Extract

    /// Extracts an archive safely via exclusive same-volume staging, FD-confined writes,
    /// path/collision/budget/source-fingerprint guards, and atomic non-overwriting commit.
    public func extract(
        _ request: ExtractRequest,
        cancellation: CancellationToken = CancellationToken(),
        onProgress: @escaping @Sendable (TaskProgress) -> Void = { _ in }
    ) throws -> ExtractResult {
        let throttler = ProgressThrottler(maxFrequencyHz: 5.0, sink: onProgress)
        defer { throttler.stop() }

        func emit(_ phase: TaskPhase, bytes: UInt64 = 0, totalBytes: UInt64? = nil, items: Int = 0, totalItems: Int? = nil, itemName: String? = nil, force: Bool = false) {
            throttler.publish(TaskProgress(
                taskID: request.taskID,
                phase: phase,
                processedBytes: bytes,
                totalBytes: totalBytes,
                processedItems: items,
                totalItems: totalItems,
                currentItemName: itemName
            ), force: force)
        }

        emit(.preparing, force: true)

        // 1. Source fingerprint(s) + optional split-volume reassembly + format inspection
        let splitDescriptor = try SplitArchiveSupport.resolveDescriptor(for: request.archiveURL)
        let sourceFingerprints: [SourceFingerprint]
        if let splitDescriptor {
            sourceFingerprints = try splitDescriptor.partURLs.map { try SourceFingerprint.capture(url: $0) }
        } else {
            sourceFingerprints = [try SourceFingerprint.capture(url: request.archiveURL)]
        }

        let reassembledHandle = try splitDescriptor.map {
            try ReassembledSplitArchiveHandle(descriptor: $0, ioBufferSize: config.ioBufferSize, cancellation: cancellation)
        }
        let readableArchiveURL = reassembledHandle?.reassembledArchiveURL ?? request.archiveURL
        let inspection = try inspect(url: readableArchiveURL)

        if inspection.hasEncryptedHeaders {
            throw ArchiveError.unsupportedFormat("Encrypted archive headers are not supported in v1")
        }
        if inspection.hasEncryptedEntries && !inspection.canExtractAll {
            throw ArchiveError.unsupportedFormat("Encrypted \(inspection.format.displayName) archives are not supported in v1")
        }
        if inspection.hasEncryptedEntries && (request.password == nil || request.password?.isEmpty == true) {
            emit(.waitingForPassword, force: true)
            throw ArchiveError.passwordRequired
        }

        if cancellation.isCancelled {
            emit(.cancelled, force: true)
            throw ArchiveError.cancelled
        }

        // 2. Determine target IDs (expanding selected folders to include all nested descendants) & known total size
        var expandedSelectedIDs: Set<UInt64>? = nil
        var expectedTotalBytes: UInt64? = nil
        var expectedTotalItems: Int? = nil

        if !inspection.isSingleFileStream {
            let entries = try list(
                url: readableArchiveURL,
                encoding: request.encoding,
                password: request.password,
                maxEntries: request.budget.maxEntries,
                cancellation: cancellation
            )

            let targetEntries: [ArchiveEntry]
            let hasSelectedIDs = !(request.selectedEntryIDs?.isEmpty ?? true)
            let hasSelectedDirPaths = !(request.selectedDirectoryPaths?.isEmpty ?? true)
            if hasSelectedIDs || hasSelectedDirPaths {
                let idSet = Self.expandSelectedEntries(
                    requestedIDs: request.selectedEntryIDs ?? [],
                    requestedDirectoryPaths: request.selectedDirectoryPaths ?? [],
                    allEntries: entries
                )
                expandedSelectedIDs = idSet
                targetEntries = entries.filter { idSet.contains($0.id) }
            } else {
                targetEntries = entries
            }

            expectedTotalItems = targetEntries.count

            // Only show deterministic byte progress when total is reliably known (avoid misleading % for partial solid 7z)
            let isPartialSevenZip = (inspection.format == .sevenZip && expandedSelectedIDs != nil)
            if !isPartialSevenZip {
                var sum: UInt64 = 0
                var allKnown = true
                for e in targetEntries where e.kind == .file {
                    if let sz = e.size, sz >= 0 {
                        let (next, overflow) = sum.addingReportingOverflow(UInt64(sz))
                        if overflow {
                            allKnown = false
                            break
                        }
                        sum = next
                    } else {
                        allKnown = false
                        break
                    }
                }
                if allKnown {
                    expectedTotalBytes = sum
                }
            }
        }

        // 3. Budget preflight check
        let budgetGuard = DiskBudgetGuard(budget: request.budget, targetVolumeURL: request.destinationDirectory)
        let sourceTotalBytes = splitDescriptor?.totalBytes ?? UInt64(max(0, sourceFingerprints.first?.size ?? 0))
        let preflightBytes = expectedTotalBytes ?? sourceTotalBytes
        try budgetGuard.checkPreflightDiskSpace(estimatedOutputBytes: preflightBytes)

        // 4. Create exclusive same-volume staging workspace
        let staging = try StagingWorkspace(in: request.destinationDirectory)
        var committed = false
        defer {
            if !committed {
                staging.cleanup()
            }
        }

        let stagingRootURL: URL
        let stagedCommitName: String
        let desiredFinalName: String
        let preserveExtension: Bool

        if inspection.isSingleFileStream {
            stagingRootURL = staging.stagingDirectoryURL
            stagedCommitName = "output.tmp"
            desiredFinalName = inspection.suggestedSingleFileName ?? (readableArchiveURL.lastPathComponent + ".out")
            preserveExtension = true
        } else {
            stagingRootURL = try staging.createPayloadDirectory(named: "payload")
            stagedCommitName = "payload"
            desiredFinalName = Self.suggestExtractDirectoryName(for: request.archiveURL)
            preserveExtension = false
        }

        let fdWriter = try DirFDWriter(rootDirectoryURL: stagingRootURL)
        defer { fdWriter.close() }

        let namespaceTracker = ExtractionNamespaceTracker()
        let stripComponents: [String]
        if let rawPrefix = request.stripPathPrefix?.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
           !rawPrefix.isEmpty {
            let safePrefix = try SafePathValidator.validate(
                rawPath: rawPrefix,
                isDirectory: true,
                maxDepth: request.budget.maxDirectoryDepth
            )
            stripComponents = safePrefix.components
        } else {
            stripComponents = []
        }

        // 5. Open reader & stream entries safely into FD-confined staging
        var readerPtr: OpaquePointer?
        var errBuf = [CChar](repeating: 0, count: 512)
        let errLen = errBuf.count

        let openStatus = openReader(
            url: readableArchiveURL,
            encoding: request.encoding,
            password: request.password,
            readerOut: &readerPtr,
            errBuf: &errBuf
        )
        guard openStatus == QZ_STATUS_OK, let reader = readerPtr else {
            let err = mapStatus(openStatus, message: cString(errBuf))
            emit(.failed, force: true)
            throw err
        }
        var readerClosed = false
        defer {
            if !readerClosed {
                qz_reader_close(reader)
            }
        }

        let bufSize = max(4096, config.ioBufferSize)
        let ioBuffer = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { ioBuffer.deallocate() }

        var filesCount = 0
        var dirsCount = 0
        var totalWritten: UInt64 = 0

        emit(.running, bytes: 0, totalBytes: expectedTotalBytes, items: 0, totalItems: expectedTotalItems, force: true)

        do {
            while true {
                if cancellation.isCancelled {
                    emit(.cancelling, bytes: totalWritten, totalBytes: expectedTotalBytes, items: filesCount + dirsCount, totalItems: expectedTotalItems, force: true)
                    throw ArchiveError.cancelled
                }

                var rawEntry = qz_entry_info_t()
                let st = qz_reader_next_entry(reader, &rawEntry, &errBuf, errLen)
                defer { qz_entry_info_dispose(&rawEntry) }

                if st == QZ_STATUS_EOF {
                    break
                }
                if st != QZ_STATUS_OK {
                    throw mapStatus(st, message: cString(errBuf))
                }

                if let expandedSelectedIDs, !expandedSelectedIDs.contains(rawEntry.entry_id) {
                    let skipSt = qz_reader_skip_data(reader, &errBuf, errLen)
                    if skipSt != QZ_STATUS_OK && skipSt != QZ_STATUS_EOF {
                        throw mapStatus(skipSt, message: cString(errBuf))
                    }
                    continue
                }

                let kind = mapEntryKind(rawEntry.filetype)
                let rawPath = rawEntry.pathname.map { String(cString: $0) } ?? ""
                let mtimeDate = rawEntry.has_mtime ? Date(timeIntervalSince1970: TimeInterval(rawEntry.mtime_sec)) : nil

                if kind == .symlink || rawEntry.has_hardlink || kind == .other {
                    throw ArchiveError.unsafeEntry("Refused special or link entry: \(rawPath)")
                }

                try budgetGuard.recordEntry(declaredSize: rawEntry.has_size ? rawEntry.size : nil)

                if inspection.isSingleFileStream {
                    let outFile = try fdWriter.createRegularFile(components: [stagedCommitName], modificationDate: mtimeDate)
                    var fileClosed = false
                    defer { if !fileClosed { outFile.abortAndClose() } }

                    while true {
                        if cancellation.isCancelled {
                            emit(.cancelling, bytes: totalWritten, totalBytes: expectedTotalBytes, items: filesCount, totalItems: expectedTotalItems, force: true)
                            throw ArchiveError.cancelled
                        }
                        var readBytes: Int = 0
                        let chunkSt = qz_reader_read_data_chunk(reader, ioBuffer, bufSize, &readBytes, &errBuf, errLen)
                        if chunkSt == QZ_STATUS_EOF {
                            break
                        }
                        if chunkSt != QZ_STATUS_OK {
                            throw mapStatus(chunkSt, message: cString(errBuf))
                        }
                        if readBytes > 0 {
                            try budgetGuard.recordWrittenBytes(UInt64(readBytes))
                            try outFile.writeAll(buffer: ioBuffer, count: readBytes)
                            totalWritten += UInt64(readBytes)
                            emit(.running, bytes: totalWritten, totalBytes: expectedTotalBytes, items: filesCount, totalItems: expectedTotalItems, itemName: desiredFinalName)
                        }
                    }

                    fileClosed = true
                    try outFile.finishAndClose()
                    filesCount += 1
                    break // Single stream produces one output file
                }

                let validatedPath = try SafePathValidator.validate(
                    rawPath: rawPath,
                    isDirectory: kind == .directory,
                    maxDepth: request.budget.maxDirectoryDepth
                )
                let safePath: SafeRelativePath
                if !stripComponents.isEmpty,
                   validatedPath.components.count > stripComponents.count,
                   Array(validatedPath.components.prefix(stripComponents.count)) == stripComponents {
                    safePath = SafeRelativePath(
                        components: Array(validatedPath.components.dropFirst(stripComponents.count)),
                        isDirectory: validatedPath.isDirectory
                    )
                } else {
                    safePath = validatedPath
                }
                try namespaceTracker.register(safePath)

                if kind == .directory {
                    if !safePath.components.isEmpty {
                        try fdWriter.ensureDirectory(components: safePath.components, modificationDate: mtimeDate)
                    }
                    dirsCount += 1
                    emit(.running, bytes: totalWritten, totalBytes: expectedTotalBytes, items: filesCount + dirsCount, totalItems: expectedTotalItems, itemName: safePath.components.last)
                    continue
                }

                let outFile = try fdWriter.createRegularFile(components: safePath.components, modificationDate: mtimeDate)
                var fileClosed = false
                defer { if !fileClosed { outFile.abortAndClose() } }

                while true {
                    if cancellation.isCancelled {
                        emit(.cancelling, bytes: totalWritten, totalBytes: expectedTotalBytes, items: filesCount + dirsCount, totalItems: expectedTotalItems, force: true)
                        throw ArchiveError.cancelled
                    }
                    var readBytes: Int = 0
                    let chunkSt = qz_reader_read_data_chunk(reader, ioBuffer, bufSize, &readBytes, &errBuf, errLen)
                    if chunkSt == QZ_STATUS_EOF {
                        break
                    }
                    if chunkSt != QZ_STATUS_OK {
                        throw mapStatus(chunkSt, message: cString(errBuf))
                    }
                    if readBytes > 0 {
                        try budgetGuard.recordWrittenBytes(UInt64(readBytes))
                        try outFile.writeAll(buffer: ioBuffer, count: readBytes)
                        totalWritten += UInt64(readBytes)
                        emit(.running, bytes: totalWritten, totalBytes: expectedTotalBytes, items: filesCount + dirsCount, totalItems: expectedTotalItems, itemName: safePath.components.last)
                    }
                }

                fileClosed = true
                try outFile.finishAndClose()
                filesCount += 1
            }

            // 6. Finalizing point of no return: verify source unchanged, close handles, commit atomically
            emit(.finalizing, bytes: totalWritten, totalBytes: expectedTotalBytes, items: filesCount + dirsCount, totalItems: expectedTotalItems, force: true)

            readerClosed = true
            qz_reader_close(reader)
            fdWriter.close()

            for fp in sourceFingerprints {
                try fp.verifyUnchanged()
            }

            let committedURLs: [URL]
            if inspection.isSingleFileStream {
                let finalURL = try staging.commit(
                    stagedItemName: stagedCommitName,
                    desiredName: desiredFinalName,
                    preserveExtension: preserveExtension
                )
                committedURLs = [finalURL]
            } else {
                let topLevelChildren = (try? FileManager.default.contentsOfDirectory(
                    at: stagingRootURL,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: []
                )) ?? []

                switch request.outputMode {
                case .intoSubfolder:
                    let finalURL = try staging.commit(
                        stagedItemName: stagedCommitName,
                        desiredName: desiredFinalName,
                        preserveExtension: false
                    )
                    committedURLs = [finalURL]

                case .smartIntoDestination:
                    if topLevelChildren.count == 1 {
                        let urls = try staging.commitDirectChildren(fromStagedDirectory: stagedCommitName)
                        committedURLs = urls
                    } else {
                        let finalURL = try staging.commit(
                            stagedItemName: stagedCommitName,
                            desiredName: desiredFinalName,
                            preserveExtension: false
                        )
                        committedURLs = [finalURL]
                    }

                case .directIntoDestination:
                    if topLevelChildren.isEmpty {
                        let finalURL = try staging.commit(
                            stagedItemName: stagedCommitName,
                            desiredName: desiredFinalName,
                            preserveExtension: false
                        )
                        committedURLs = [finalURL]
                    } else {
                        committedURLs = try staging.commitDirectChildren(fromStagedDirectory: stagedCommitName)
                    }
                }
            }
            committed = true

            let primaryOutputURL = committedURLs.first ?? request.destinationDirectory
            emit(.succeeded, bytes: totalWritten, totalBytes: expectedTotalBytes ?? totalWritten, items: filesCount + dirsCount, totalItems: filesCount + dirsCount, force: true)
            return ExtractResult(
                outputURL: primaryOutputURL,
                outputURLs: committedURLs,
                extractedFiles: filesCount,
                extractedDirectories: dirsCount,
                totalBytesWritten: totalWritten
            )
        } catch let err as ArchiveError {
            if err == .cancelled {
                if !readerClosed {
                    readerClosed = true
                    qz_reader_close(reader)
                }
                fdWriter.close()
                staging.cleanup()
                committed = true // already cleaned explicitly
                emit(.cancelled, bytes: totalWritten, totalBytes: expectedTotalBytes, items: filesCount + dirsCount, totalItems: expectedTotalItems, force: true)
            } else {
                emit(.failed, bytes: totalWritten, totalBytes: expectedTotalBytes, items: filesCount + dirsCount, totalItems: expectedTotalItems, force: true)
            }
            throw err
        } catch {
            emit(.failed, bytes: totalWritten, totalBytes: expectedTotalBytes, items: filesCount + dirsCount, totalItems: expectedTotalItems, force: true)
            throw error
        }
    }

    // MARK: - Production Safe Transactional Create

    /// Creates a new archive safely via exclusive same-volume staging, source fingerprinting,
    /// budget checks (including 7z TMPDIR budget), per-entry media Store optimization (ZIP fast),
    /// and atomic non-overwriting commit.
    public func create(
        _ request: CreateRequest,
        cancellation: CancellationToken = CancellationToken(),
        onProgress: @escaping @Sendable (TaskProgress) -> Void = { _ in }
    ) throws -> CreateResult {
        let throttler = ProgressThrottler(maxFrequencyHz: 5.0, sink: onProgress)
        defer { throttler.stop() }

        func emit(_ phase: TaskPhase, bytes: UInt64 = 0, totalBytes: UInt64? = nil, items: Int = 0, totalItems: Int? = nil, itemName: String? = nil, force: Bool = false) {
            throttler.publish(TaskProgress(
                taskID: request.taskID,
                phase: phase,
                processedBytes: bytes,
                totalBytes: totalBytes,
                processedItems: items,
                totalItems: totalItems,
                currentItemName: itemName
            ), force: force)
        }

        guard !request.inputURLs.isEmpty else {
            throw ArchiveError.ioError("No input files selected")
        }

        emit(.preparing, force: true)

        // 1. Validate top-level duplicate names (case/NFC-NFD) and gather items + fingerprints
        try validateNoDuplicateTopLevelInputs(request.inputURLs, ignoreMacOSMetadata: request.ignoreMacOSMetadata)
        let items = try collectCreateItems(
            from: request.inputURLs,
            ignoreMacOSMetadata: request.ignoreMacOSMetadata,
            maxEntries: request.budget.maxEntries,
            maxDepth: request.budget.maxDirectoryDepth
        )

        var fingerprints: [SourceFingerprint] = []
        fingerprints.reserveCapacity(items.count)
        var totalInputBytes: UInt64 = 0
        for item in items where !item.isDirectory {
            if cancellation.isCancelled {
                emit(.cancelled, force: true)
                throw ArchiveError.cancelled
            }
            fingerprints.append(try SourceFingerprint.capture(url: item.sourceURL))
            totalInputBytes += UInt64(max(0, item.fileSize))
        }

        // 2. Disk budget preflight (for 7z, account for TMPDIR unlinked temp file ≈ compressed stream size)
        let budgetGuard = DiskBudgetGuard(budget: request.budget, targetVolumeURL: request.destinationDirectory)
        let tempDirURL: URL? = (request.format == .sevenZip)
            ? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            : nil
        let estimatedTempBytes: UInt64 = (request.format == .sevenZip) ? totalInputBytes : 0
        try budgetGuard.checkPreflightDiskSpace(
            estimatedOutputBytes: totalInputBytes,
            tempDirectoryURL: tempDirURL,
            estimatedTempBytes: estimatedTempBytes
        )

        // 3. Exclusive same-volume staging workspace
        let staging = try StagingWorkspace(in: request.destinationDirectory)
        var committed = false
        defer {
            if !committed {
                staging.cleanup()
            }
        }

        let stagedFileName = "output.tmp"
        let stagedFileURL = staging.payloadFileURL(named: stagedFileName)

        var writerPtr: OpaquePointer?
        var errBuf = [CChar](repeating: 0, count: 512)
        let errLen = errBuf.count
        let qzFmt: qz_write_format_t
        switch request.format {
        case .zip: qzFmt = QZ_WRITE_FORMAT_ZIP
        case .sevenZip: qzFmt = QZ_WRITE_FORMAT_7ZIP
        case .tarGz: qzFmt = QZ_WRITE_FORMAT_TAR_GZ
        }

        let wantsEncryption = !(request.password?.isEmpty ?? true)
        if wantsEncryption && request.format != .zip {
            throw ArchiveError.unsupportedFormat("Password encryption on create is supported for ZIP format only")
        }

        let engineLevel = request.level.engineLevel(for: request.format)
        let qzEnc: qz_write_encryption_t
        if wantsEncryption {
            qzEnc = (request.encryption == .zipCrypto) ? QZ_WRITE_ENCRYPTION_ZIPCRYPTO : QZ_WRITE_ENCRYPTION_AES256
        } else {
            qzEnc = QZ_WRITE_ENCRYPTION_NONE
        }

        let openSt = openWriter(
            path: stagedFileURL.path,
            format: qzFmt,
            compressionLevel: engineLevel,
            zipStoreOnly: false,
            password: wantsEncryption ? request.password : nil,
            encryption: qzEnc,
            writerOut: &writerPtr,
            errBuf: &errBuf
        )
        guard openSt == QZ_STATUS_OK, let writer = writerPtr else {
            let err = mapStatus(openSt, message: cString(errBuf))
            emit(.failed, force: true)
            throw err
        }

        let bufSize = max(4096, config.ioBufferSize)
        let ioBuffer = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { ioBuffer.deallocate() }

        var writerClosed = false
        defer {
            if !writerClosed {
                qz_writer_abort_and_close(writer)
            }
        }

        let useMediaStore = request.level.shouldUseStoreForCompressedMedia(format: request.format)

        final class WriteProgressBridge {
            var bytesRead: UInt64 = 0
            var processedItems: Int = 0
            var currentItemName: String?
            let totalBytes: UInt64
            let totalItems: Int
            let taskID: UUID
            let throttler: ProgressThrottler

            init(totalBytes: UInt64, totalItems: Int, taskID: UUID, throttler: ProgressThrottler) {
                self.totalBytes = totalBytes
                self.totalItems = totalItems
                self.taskID = taskID
                self.throttler = throttler
            }

            func advance(delta: UInt64) {
                bytesRead += delta
                throttler.publish(TaskProgress(
                    taskID: taskID,
                    phase: .running,
                    processedBytes: bytesRead,
                    totalBytes: totalBytes,
                    processedItems: processedItems,
                    totalItems: totalItems,
                    currentItemName: currentItemName
                ))
            }
        }

        let progressBridge = WriteProgressBridge(
            totalBytes: totalInputBytes,
            totalItems: items.count,
            taskID: request.taskID,
            throttler: throttler
        )
        let cancelContext = Unmanaged.passUnretained(cancellation).toOpaque()
        let progressContext = Unmanaged.passUnretained(progressBridge).toOpaque()

        let cancelCallback: qz_cancel_check_fn = { ctx in
            guard let ctx else { return false }
            return Unmanaged<CancellationToken>.fromOpaque(ctx).takeUnretainedValue().isCancelled
        }
        let progressCallback: qz_progress_fn = { delta, ctx in
            guard let ctx else { return }
            Unmanaged<WriteProgressBridge>.fromOpaque(ctx).takeUnretainedValue().advance(delta: delta)
        }

        var filesCount = 0
        var dirsCount = 0

        emit(.running, bytes: 0, totalBytes: totalInputBytes, items: 0, totalItems: items.count, force: true)

        do {
            for item in items {
                if cancellation.isCancelled {
                    emit(.cancelling, bytes: progressBridge.bytesRead, totalBytes: totalInputBytes, items: filesCount + dirsCount, totalItems: items.count, force: true)
                    throw ArchiveError.cancelled
                }

                progressBridge.currentItemName = item.sourceURL.lastPathComponent

                if item.isDirectory {
                    let st = item.archivePath.withCString { cArchPath in
                        qz_writer_write_directory(writer, cArchPath, item.modificationTime, item.mode, &errBuf, errLen)
                    }
                    if st != QZ_STATUS_OK {
                        throw mapStatus(st, message: cString(errBuf))
                    }
                    dirsCount += 1
                    progressBridge.processedItems = filesCount + dirsCount
                    continue
                }

                let fd = item.sourceURL.path.withCString { Darwin.open($0, O_RDONLY) }
                if fd < 0 {
                    let code = errno
                    if code == EACCES || code == EPERM {
                        throw ArchiveError.permissionDenied("Permission denied reading \(item.sourceURL.lastPathComponent)")
                    }
                    throw ArchiveError.ioError("Failed to open input \(item.sourceURL.lastPathComponent): \(String(cString: strerror(code)))")
                }
                defer { Darwin.close(fd) }

                let forceStore = useMediaStore && Self.isPreCompressedMediaFile(item.sourceURL)
                var written: UInt64 = 0
                let st = item.archivePath.withCString { cArchPath in
                    qz_writer_write_file_from_fd(
                        writer,
                        cArchPath,
                        fd,
                        item.fileSize,
                        item.modificationTime,
                        item.mode,
                        forceStore,
                        ioBuffer,
                        bufSize,
                        cancelCallback,
                        cancelContext,
                        progressCallback,
                        progressContext,
                        &written,
                        &errBuf,
                        errLen
                    )
                }
                if st != QZ_STATUS_OK {
                    if st == QZ_STATUS_ERR_CANCELLED {
                        emit(.cancelling, bytes: progressBridge.bytesRead, totalBytes: totalInputBytes, items: filesCount + dirsCount, totalItems: items.count, force: true)
                    }
                    throw mapStatus(st, message: cString(errBuf))
                }
                try budgetGuard.recordWrittenBytes(written)
                filesCount += 1
                progressBridge.processedItems = filesCount + dirsCount
            }

            // 4. Finalizing: verify sources did not mutate, finish/close writer, atomic non-overwriting commit
            emit(.finalizing, bytes: progressBridge.bytesRead, totalBytes: totalInputBytes, items: filesCount + dirsCount, totalItems: items.count, force: true)

            for fp in fingerprints {
                try fp.verifyUnchanged()
            }

            writerClosed = true
            let finishSt = qz_writer_finish_and_close(writer, &errBuf, errLen)
            if finishSt != QZ_STATUS_OK {
                throw mapStatus(finishSt, message: cString(errBuf))
            }

            let desiredFileName = request.format.fullFileName(baseName: request.baseName)
            let stagedAttrs = try FileManager.default.attributesOfItem(atPath: stagedFileURL.path)
            let stagedSize = (stagedAttrs[.size] as? NSNumber)?.uint64Value ?? 0

            let finalURL: URL
            let splitPartURLs: [URL]
            if let splitLimit = request.splitVolumeSizeBytes, splitLimit > 0, stagedSize > splitLimit {
                let stagedParts = try SplitArchiveSupport.splitStagedArchive(
                    sourceFileURL: stagedFileURL,
                    in: staging.stagingDirectoryURL,
                    volumeSizeBytes: splitLimit,
                    ioBufferSize: config.ioBufferSize,
                    cancellation: cancellation
                )
                splitPartURLs = try staging.commitSplitParts(
                    stagedPartNames: stagedParts,
                    desiredBaseArchiveName: desiredFileName
                )
                finalURL = splitPartURLs[0]
            } else {
                finalURL = try staging.commit(
                    stagedItemName: stagedFileName,
                    desiredName: desiredFileName,
                    preserveExtension: true
                )
                splitPartURLs = [finalURL]
            }
            committed = true

            emit(.succeeded, bytes: totalInputBytes, totalBytes: totalInputBytes, items: filesCount + dirsCount, totalItems: items.count, force: true)
            return CreateResult(
                outputURL: finalURL,
                splitPartURLs: splitPartURLs,
                archivedFiles: filesCount,
                archivedDirectories: dirsCount,
                inputBytesRead: progressBridge.bytesRead,
                outputFileSize: stagedSize
            )
        } catch let err as ArchiveError {
            if err == .cancelled {
                if !writerClosed {
                    writerClosed = true
                    qz_writer_abort_and_close(writer)
                }
                staging.cleanup()
                committed = true
                emit(.cancelled, bytes: progressBridge.bytesRead, totalBytes: totalInputBytes, items: filesCount + dirsCount, totalItems: items.count, force: true)
            } else {
                emit(.failed, bytes: progressBridge.bytesRead, totalBytes: totalInputBytes, items: filesCount + dirsCount, totalItems: items.count, force: true)
            }
            throw err
        } catch {
            emit(.failed, bytes: progressBridge.bytesRead, totalBytes: totalInputBytes, items: filesCount + dirsCount, totalItems: items.count, force: true)
            throw error
        }
    }

    // MARK: - P0 Probe Helpers (retained for CLI benchmarking compatibility)

    public func extractRawForProbe(
        url: URL,
        to destinationDir: URL,
        selectedIDs: Set<UInt64>? = nil,
        encoding: FilenameEncoding = .auto,
        password: String? = nil,
        singleFileOutputName: String? = nil,
        cancellation: CancellationToken? = nil,
        discardOutputToDevNull: Bool = false
    ) throws -> ExtractSummary {
        var readerPtr: OpaquePointer?
        var errBuf = [CChar](repeating: 0, count: 512)
        let errLen = errBuf.count

        let openStatus = openReader(
            url: url,
            encoding: encoding,
            password: password,
            readerOut: &readerPtr,
            errBuf: &errBuf
        )
        guard openStatus == QZ_STATUS_OK, let reader = readerPtr else {
            throw mapStatus(openStatus, message: cString(errBuf))
        }
        defer { qz_reader_close(reader) }

        if !discardOutputToDevNull {
            try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        }

        let bufSize = max(4096, config.ioBufferSize)
        let ioBuffer = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { ioBuffer.deallocate() }

        var filesCount = 0
        var dirsCount = 0
        var totalBytes: UInt64 = 0

        while true {
            if cancellation?.isCancelled == true {
                throw ArchiveError.cancelled
            }
            var rawEntry = qz_entry_info_t()
            let st = qz_reader_next_entry(reader, &rawEntry, &errBuf, errLen)
            defer { qz_entry_info_dispose(&rawEntry) }

            if st == QZ_STATUS_EOF {
                break
            }
            if st != QZ_STATUS_OK {
                throw mapStatus(st, message: cString(errBuf))
            }

            if let selectedIDs, !selectedIDs.contains(rawEntry.entry_id) {
                let skipSt = qz_reader_skip_data(reader, &errBuf, errLen)
                if skipSt != QZ_STATUS_OK && skipSt != QZ_STATUS_EOF {
                    throw mapStatus(skipSt, message: cString(errBuf))
                }
                continue
            }

            let rawPath = rawEntry.pathname.map { String(cString: $0) } ?? ""
            let effectivePath: String
            if let singleFileOutputName, rawPath == "data" || rawPath.isEmpty {
                effectivePath = singleFileOutputName
            } else {
                effectivePath = rawPath
            }

            let kind = mapEntryKind(rawEntry.filetype)
            if kind == .symlink || rawEntry.has_hardlink || kind == .other {
                throw ArchiveError.unsafeEntry("Refused special entry: \(effectivePath)")
            }

            let safePath = try SafePathValidator.validate(rawPath: effectivePath, isDirectory: kind == .directory)
            if kind == .directory {
                if !discardOutputToDevNull && !safePath.components.isEmpty {
                    let targetDir = destinationDir.appendingPathComponent(safePath.relativePath, isDirectory: true)
                    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                }
                dirsCount += 1
                continue
            }

            var outFD: Int32 = -1
            if !discardOutputToDevNull {
                let targetFile = destinationDir.appendingPathComponent(safePath.relativePath, isDirectory: false)
                try FileManager.default.createDirectory(
                    at: targetFile.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                outFD = targetFile.path.withCString { cPath in
                    Darwin.open(cPath, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o644)
                }
                if outFD < 0 {
                    throw ArchiveError.ioError("Failed to open output file \(safePath.relativePath): \(String(cString: strerror(errno)))")
                }
            }
            defer {
                if outFD >= 0 { Darwin.close(outFD) }
            }

            while true {
                if cancellation?.isCancelled == true {
                    throw ArchiveError.cancelled
                }
                var readBytes: Int = 0
                let chunkSt = qz_reader_read_data_chunk(reader, ioBuffer, bufSize, &readBytes, &errBuf, errLen)
                if chunkSt == QZ_STATUS_EOF {
                    break
                }
                if chunkSt != QZ_STATUS_OK {
                    throw mapStatus(chunkSt, message: cString(errBuf))
                }
                if readBytes > 0 {
                    if outFD >= 0 {
                        try writeAll(fd: outFD, buffer: ioBuffer, count: readBytes)
                    }
                    totalBytes += UInt64(readBytes)
                }
            }
            filesCount += 1
        }

        return ExtractSummary(
            extractedFiles: filesCount,
            extractedDirectories: dirsCount,
            totalBytesWritten: totalBytes
        )
    }

    public func createArchiveForProbe(
        inputs: [URL],
        outputURL: URL,
        format: WritableArchiveFormat,
        compressionLevel: Int32,
        zipStoreOnly: Bool = false,
        ignoreMacOSMetadata: Bool = true,
        cancellation: CancellationToken? = nil
    ) throws -> CreateSummary {
        let items = try collectCreateItems(from: inputs, ignoreMacOSMetadata: ignoreMacOSMetadata)

        var writerPtr: OpaquePointer?
        var errBuf = [CChar](repeating: 0, count: 512)
        let errLen = errBuf.count
        let qzFmt: qz_write_format_t
        switch format {
        case .zip: qzFmt = QZ_WRITE_FORMAT_ZIP
        case .sevenZip: qzFmt = QZ_WRITE_FORMAT_7ZIP
        case .tarGz: qzFmt = QZ_WRITE_FORMAT_TAR_GZ
        }

        let openSt = openWriter(
            path: outputURL.path,
            format: qzFmt,
            compressionLevel: compressionLevel,
            zipStoreOnly: zipStoreOnly,
            password: nil,
            encryption: QZ_WRITE_ENCRYPTION_NONE,
            writerOut: &writerPtr,
            errBuf: &errBuf
        )
        guard openSt == QZ_STATUS_OK, let writer = writerPtr else {
            throw mapStatus(openSt, message: cString(errBuf))
        }

        let bufSize = max(4096, config.ioBufferSize)
        let ioBuffer = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { ioBuffer.deallocate() }

        var finished = false
        defer {
            if !finished {
                qz_writer_abort_and_close(writer)
            }
        }

        let cancelContext = cancellation.map { Unmanaged.passUnretained($0).toOpaque() }
        let cancelCallback: qz_cancel_check_fn = { ctx in
            guard let ctx else { return false }
            return Unmanaged<CancellationToken>.fromOpaque(ctx).takeUnretainedValue().isCancelled
        }

        var filesCount = 0
        var dirsCount = 0
        var totalInputBytes: UInt64 = 0

        for item in items {
            if cancellation?.isCancelled == true {
                throw ArchiveError.cancelled
            }
            if item.isDirectory {
                let st = item.archivePath.withCString { cArchPath in
                    qz_writer_write_directory(writer, cArchPath, item.modificationTime, item.mode, &errBuf, errLen)
                }
                if st != QZ_STATUS_OK {
                    throw mapStatus(st, message: cString(errBuf))
                }
                dirsCount += 1
            } else {
                let fd = item.sourceURL.path.withCString { Darwin.open($0, O_RDONLY) }
                if fd < 0 {
                    throw ArchiveError.ioError("Failed to open input \(item.sourceURL.path): \(String(cString: strerror(errno)))")
                }
                defer { Darwin.close(fd) }

                var written: UInt64 = 0
                let st = item.archivePath.withCString { cArchPath in
                    qz_writer_write_file_from_fd(
                        writer,
                        cArchPath,
                        fd,
                        item.fileSize,
                        item.modificationTime,
                        item.mode,
                        false,
                        ioBuffer,
                        bufSize,
                        cancelCallback,
                        cancelContext,
                        nil,
                        nil,
                        &written,
                        &errBuf,
                        errLen
                    )
                }
                if st != QZ_STATUS_OK {
                    throw mapStatus(st, message: cString(errBuf))
                }
                totalInputBytes += written
                filesCount += 1
            }
        }

        finished = true
        let finishSt = qz_writer_finish_and_close(writer, &errBuf, errLen)
        if finishSt != QZ_STATUS_OK {
            throw mapStatus(finishSt, message: cString(errBuf))
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: outputURL.path)
        let outSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        return CreateSummary(
            archivedFiles: filesCount,
            archivedDirectories: dirsCount,
            inputBytesRead: totalInputBytes,
            outputFileSize: outSize
        )
    }

    // MARK: - Naming & Selection Helpers

    public static func suggestSingleStreamOutputName(for url: URL, format: ArchiveFormat) -> String {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        let suffixes: [String]
        switch format {
        case .singleGz: suffixes = [".gz"]
        case .singleXz: suffixes = [".xz"]
        case .singleBz2: suffixes = [".bz2"]
        default: suffixes = []
        }
        for s in suffixes where lower.hasSuffix(s) && name.count > s.count {
            return String(name.dropLast(s.count))
        }
        return name + ".out"
    }

    public static func suggestExtractDirectoryName(for archiveURL: URL) -> String {
        let baseName = SplitArchiveSupport.parseSplitBaseName(for: archiveURL) ?? archiveURL.lastPathComponent
        let stripped = WritableArchiveFormat.stripKnownArchiveExtension(from: baseName)
        return StagingWorkspace.sanitizeTopLevelName(stripped)
    }

    public static func isPreCompressedMediaFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return !ext.isEmpty && preCompressedMediaExtensions.contains(ext)
    }

    /// Expands any selected directory entry IDs so that all descendant files/subdirectories inside them are extracted too.
    public static func expandSelectedDirectoryIDs(requestedIDs: Set<UInt64>, allEntries: [ArchiveEntry]) -> Set<UInt64> {
        expandSelectedEntries(requestedIDs: requestedIDs, requestedDirectoryPaths: [], allEntries: allEntries)
    }

    /// Expands selected entry IDs and/or explicit relative directory paths (supporting synthetic directories
    /// that lack explicit directory records inside legacy ZIPs) so all nested descendants are included.
    public static func expandSelectedEntries(
        requestedIDs: Set<UInt64>,
        requestedDirectoryPaths: Set<String>,
        allEntries: [ArchiveEntry]
    ) -> Set<UInt64> {
        var expanded = requestedIDs
        var selectedDirPrefixes: [String] = []

        for entry in allEntries where requestedIDs.contains(entry.id) && entry.kind == .directory {
            let trimmed = entry.path
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !trimmed.isEmpty {
                selectedDirPrefixes.append(trimmed + "/")
            }
        }

        for dirPath in requestedDirectoryPaths {
            let trimmed = dirPath
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !trimmed.isEmpty {
                selectedDirPrefixes.append(trimmed + "/")
            }
        }

        if !selectedDirPrefixes.isEmpty {
            for entry in allEntries {
                let normPath = entry.path
                    .replacingOccurrences(of: "\\", with: "/")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                for prefix in selectedDirPrefixes {
                    if normPath.hasPrefix(prefix) || (normPath + "/") == prefix {
                        expanded.insert(entry.id)
                        break
                    }
                }
            }
        }
        return expanded
    }

    // MARK: - Private helpers

    private func validateNoDuplicateTopLevelInputs(_ inputs: [URL], ignoreMacOSMetadata: Bool) throws {
        var seen: [String: URL] = [:]
        for url in inputs {
            let name = url.standardizedFileURL.lastPathComponent
            if ignoreMacOSMetadata && isIgnoredMacOSMetadata(name: name) {
                continue
            }
            let key = SafePathValidator.canonicalCollisionKey(for: [name])
            if let prev = seen[key] {
                throw ArchiveError.pathCollision("Duplicate top-level input name '\(name)' from '\(prev.deletingLastPathComponent().path)' and '\(url.deletingLastPathComponent().path)'")
            }
            seen[key] = url
        }
    }

    private func openWriter(
        path: String,
        format: qz_write_format_t,
        compressionLevel: Int32,
        zipStoreOnly: Bool,
        password: String?,
        encryption: qz_write_encryption_t,
        writerOut: inout OpaquePointer?,
        errBuf: inout [CChar]
    ) -> qz_status_t {
        let errLen = errBuf.count
        let bufSize = config.ioBufferSize
        return path.withCString { cPath in
            if let password, !password.isEmpty {
                return password.withCString { cPass in
                    qz_writer_open(cPath, format, compressionLevel, zipStoreOnly, cPass, encryption, bufSize, &writerOut, &errBuf, errLen)
                }
            }
            return qz_writer_open(cPath, format, compressionLevel, zipStoreOnly, nil, QZ_WRITE_ENCRYPTION_NONE, bufSize, &writerOut, &errBuf, errLen)
        }
    }

    private func openReader(
        url: URL,
        encoding: FilenameEncoding,
        password: String?,
        readerOut: inout OpaquePointer?,
        errBuf: inout [CChar]
    ) -> qz_status_t {
        let errLen = errBuf.count
        let memLimit = config.decoderMemoryLimitBytes
        let bufSize = config.ioBufferSize
        return url.path.withCString { cPath in
            switch (encoding.libarchiveCharset, password) {
            case let (charset?, pass?):
                return charset.withCString { cCharset in
                    pass.withCString { cPass in
                        qz_reader_open(cPath, cCharset, cPass, memLimit, bufSize, &readerOut, &errBuf, errLen)
                    }
                }
            case let (charset?, nil):
                return charset.withCString { cCharset in
                    qz_reader_open(cPath, cCharset, nil, memLimit, bufSize, &readerOut, &errBuf, errLen)
                }
            case let (nil, pass?):
                return pass.withCString { cPass in
                    qz_reader_open(cPath, nil, cPass, memLimit, bufSize, &readerOut, &errBuf, errLen)
                }
            case (nil, nil):
                return qz_reader_open(cPath, nil, nil, memLimit, bufSize, &readerOut, &errBuf, errLen)
            }
        }
    }

    private func collectCreateItems(
        from inputs: [URL],
        ignoreMacOSMetadata: Bool,
        maxEntries: Int = ResourceBudget.default.maxEntries,
        maxDepth: Int = ResourceBudget.default.maxDirectoryDepth
    ) throws -> [CreateItem] {
        var items: [CreateItem] = []

        func walkDirectory(dirURL: URL, archivePrefix: String, depth: Int) throws {
            if depth > maxDepth {
                throw ArchiveError.budgetExceeded("Input directory depth exceeds limit \(maxDepth)")
            }
            let children: [URL] = try autoreleasepool {
                try FileManager.default.contentsOfDirectory(
                    at: dirURL,
                    includingPropertiesForKeys: nil,
                    options: []
                ).sorted { $0.lastPathComponent < $1.lastPathComponent }
            }

            for childURL in children {
                let childName = childURL.lastPathComponent
                if ignoreMacOSMetadata && isIgnoredMacOSMetadata(name: childName) {
                    continue
                }
                if items.count >= maxEntries {
                    throw ArchiveError.budgetExceeded("Input file count exceeds limit \(maxEntries)")
                }
                var cst = stat()
                guard lstat(childURL.path, &cst) == 0 else {
                    throw ArchiveError.ioError("Cannot stat \(childURL.path): \(String(cString: strerror(errno)))")
                }
                let ftype = cst.st_mode & S_IFMT
                if ftype == S_IFDIR {
                    let subPrefix = archivePrefix + "/" + childName
                    items.append(CreateItem(
                        sourceURL: childURL,
                        archivePath: subPrefix + "/",
                        isDirectory: true,
                        fileSize: 0,
                        modificationTime: Int64(cst.st_mtimespec.tv_sec),
                        mode: UInt32(cst.st_mode & 0o777)
                    ))
                    try autoreleasepool {
                        try walkDirectory(dirURL: childURL, archivePrefix: subPrefix, depth: depth + 1)
                    }
                } else if ftype == S_IFREG {
                    items.append(CreateItem(
                        sourceURL: childURL,
                        archivePath: archivePrefix + "/" + childName,
                        isDirectory: false,
                        fileSize: Int64(cst.st_size),
                        modificationTime: Int64(cst.st_mtimespec.tv_sec),
                        mode: UInt32(cst.st_mode & 0o777)
                    ))
                }
            }
        }

        for input in inputs {
            let resolvedInput = input.standardizedFileURL
            var st = stat()
            guard lstat(resolvedInput.path, &st) == 0 else {
                let code = errno
                if code == EACCES || code == EPERM {
                    throw ArchiveError.permissionDenied("Cannot access input \(resolvedInput.lastPathComponent)")
                }
                throw ArchiveError.ioError("Cannot stat input \(resolvedInput.path): \(String(cString: strerror(code)))")
            }
            let baseName = resolvedInput.lastPathComponent
            if ignoreMacOSMetadata && isIgnoredMacOSMetadata(name: baseName) {
                continue
            }

            if (st.st_mode & S_IFMT) == S_IFDIR {
                items.append(CreateItem(
                    sourceURL: resolvedInput,
                    archivePath: baseName + "/",
                    isDirectory: true,
                    fileSize: 0,
                    modificationTime: Int64(st.st_mtimespec.tv_sec),
                    mode: UInt32(st.st_mode & 0o777)
                ))
                try walkDirectory(dirURL: resolvedInput, archivePrefix: baseName, depth: 1)
            } else if (st.st_mode & S_IFMT) == S_IFREG {
                items.append(CreateItem(
                    sourceURL: resolvedInput,
                    archivePath: baseName,
                    isDirectory: false,
                    fileSize: Int64(st.st_size),
                    modificationTime: Int64(st.st_mtimespec.tv_sec),
                    mode: UInt32(st.st_mode & 0o777)
                ))
            }
        }
        return items
    }

    private func isIgnoredMacOSMetadata(name: String) -> Bool {
        name == ".DS_Store" || name == "__MACOSX"
    }

    private func writeAll(fd: Int32, buffer: UnsafeRawPointer, count: Int) throws {
        var offset = 0
        while offset < count {
            let written = Darwin.write(fd, buffer.advanced(by: offset), count - offset)
            if written < 0 {
                if errno == EINTR { continue }
                throw ArchiveError.ioError("Write error: \(String(cString: strerror(errno)))")
            }
            offset += written
        }
    }

    private func mapFormat(_ raw: qz_format_kind_t) -> ArchiveFormat? {
        switch raw {
        case QZ_FORMAT_ZIP: return .zip
        case QZ_FORMAT_7ZIP: return .sevenZip
        case QZ_FORMAT_RAR4: return .rar4
        case QZ_FORMAT_RAR5: return .rar5
        case QZ_FORMAT_TAR: return .tar
        case QZ_FORMAT_TAR_GZ: return .tarGz
        case QZ_FORMAT_TAR_XZ: return .tarXz
        case QZ_FORMAT_TAR_BZ2: return .tarBz2
        case QZ_FORMAT_SINGLE_GZ: return .singleGz
        case QZ_FORMAT_SINGLE_XZ: return .singleXz
        case QZ_FORMAT_SINGLE_BZ2: return .singleBz2
        default: return nil
        }
    }

    private func mapEncryption(_ raw: qz_encryption_kind_t) -> ArchiveEncryptionKind {
        switch raw {
        case QZ_ENCRYPTION_NONE: return .none
        case QZ_ENCRYPTION_ZIPCRYPTO: return .zipCrypto
        case QZ_ENCRYPTION_WINZIP_AES128: return .winZipAES128
        case QZ_ENCRYPTION_WINZIP_AES192: return .winZipAES192
        case QZ_ENCRYPTION_WINZIP_AES256: return .winZipAES256
        case QZ_ENCRYPTION_UNSUPPORTED: return .unsupported
        default: return .unknown
        }
    }

    private func mapEntryKind(_ filetype: UInt32) -> ArchiveEntryKind {
        let masked = mode_t(filetype) & S_IFMT
        if masked == S_IFREG { return .file }
        if masked == S_IFDIR { return .directory }
        if masked == S_IFLNK { return .symlink }
        return .other
    }

    private func mapStatus(_ status: qz_status_t, message: String) -> ArchiveError {
        switch status {
        case QZ_STATUS_ERR_UNSUPPORTED: return .unsupportedFormat(message)
        case QZ_STATUS_ERR_PASSWORD_REQUIRED: return .passwordRequired
        case QZ_STATUS_ERR_PASSWORD_OR_CORRUPT: return .passwordIncorrectOrCorrupt(message)
        case QZ_STATUS_ERR_CHECKSUM: return .checksumFailed(message)
        case QZ_STATUS_ERR_MEMORY_LIMIT: return .memoryBudgetExceeded(message)
        case QZ_STATUS_ERR_CANCELLED: return .cancelled
        case QZ_STATUS_ERR_IO: return .ioError(message)
        case QZ_STATUS_ERR_CORRUPT, QZ_STATUS_ERR_OPEN: return .corruptedArchive(message)
        default: return .internalError(message)
        }
    }

    private func cString(_ buf: [CChar]) -> String {
        buf.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return "" }
            return String(cString: base)
        }
    }

    private func extractCString<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}
