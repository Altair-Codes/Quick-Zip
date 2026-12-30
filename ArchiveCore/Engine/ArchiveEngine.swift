import CLibArchive
import Foundation
import Darwin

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

    public init(config: ArchiveEngineConfig = ArchiveEngineConfig()) {
        self.config = config
    }

    public static func versions() -> EngineVersions {
        EngineVersions(
            libarchive: String(cString: qz_libarchive_version()),
            liblzma: String(cString: qz_liblzma_version())
        )
    }

    public func inspect(url: URL) throws -> ArchiveInspection {
        var info = qz_inspect_info_t()
        let status = url.path.withCString { cPath in
            qz_inspect_file(cPath, config.decoderMemoryLimitBytes, &info)
        }

        let fmt = mapFormat(info.format)
        let enc = mapEncryption(info.encryption)
        let rawFmt = extractCString(from: info.format_name)
        let rawFlt = extractCString(from: info.filter_name)
        let errMsg = extractCString(from: info.error_message)

        if status != QZ_STATUS_OK {
            // If we identified the container format but headers are encrypted (e.g., encrypted RAR5/7z),
            // return structured inspection so callers know it is an unsupported encrypted variant.
            if let knownFmt = fmt, info.has_encrypted_headers {
                return ArchiveInspection(
                    format: knownFmt,
                    encryption: enc,
                    isSingleFileStream: info.is_single_file_stream,
                    hasEncryptedEntries: true,
                    hasEncryptedHeaders: true,
                    hasLegacyNonUTF8Names: info.has_legacy_non_utf8_names,
                    isZip64: info.is_zip64,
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
            ? Self.suggestSingleStreamOutputName(for: url, format: format)
            : nil

        return ArchiveInspection(
            format: format,
            encryption: enc,
            isSingleFileStream: info.is_single_file_stream,
            hasEncryptedEntries: info.has_encrypted_entries,
            hasEncryptedHeaders: info.has_encrypted_headers,
            hasLegacyNonUTF8Names: info.has_legacy_non_utf8_names,
            isZip64: info.is_zip64,
            rawFormatName: rawFmt,
            rawFilterName: rawFlt,
            suggestedSingleFileName: suggestedName
        )
    }

    public func list(
        url: URL,
        encoding: FilenameEncoding = .auto,
        password: String? = nil,
        cancellation: CancellationToken? = nil
    ) throws -> [ArchiveEntry] {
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

        var entries: [ArchiveEntry] = []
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
            entries.append(entry)

            let skipStatus = qz_reader_skip_data(reader, &errBuf, errLen)
            if skipStatus != QZ_STATUS_OK && skipStatus != QZ_STATUS_EOF {
                // Skipping encrypted data on list shouldn't fail listing if headers are readable
                if skipStatus != QZ_STATUS_ERR_PASSWORD_REQUIRED {
                    throw mapStatus(skipStatus, message: cString(errBuf))
                }
            }
        }
        return entries
    }

    /// P0 streaming extraction (writes to destination directory; full FileIO hardening is wired in P1).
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

            let sanitizedRelative = try sanitizeSimpleRelativePath(effectivePath)
            if kind == .directory {
                if !discardOutputToDevNull && !sanitizedRelative.isEmpty {
                    let targetDir = destinationDir.appendingPathComponent(sanitizedRelative, isDirectory: true)
                    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                }
                dirsCount += 1
                continue
            }

            var outFD: Int32 = -1
            if !discardOutputToDevNull {
                let targetFile = destinationDir.appendingPathComponent(sanitizedRelative, isDirectory: false)
                try FileManager.default.createDirectory(
                    at: targetFile.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                outFD = targetFile.path.withCString { cPath in
                    Darwin.open(cPath, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o644)
                }
                if outFD < 0 {
                    throw ArchiveError.ioError("Failed to open output file \(sanitizedRelative): \(String(cString: strerror(errno)))")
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

        let openSt = outputURL.path.withCString { cPath in
            qz_writer_open(
                cPath,
                qzFmt,
                compressionLevel,
                zipStoreOnly,
                config.ioBufferSize,
                &writerPtr,
                &errBuf,
                errLen
            )
        }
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
            let token = Unmanaged<CancellationToken>.fromOpaque(ctx).takeUnretainedValue()
            return token.isCancelled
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

    // MARK: - Private helpers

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

    private func collectCreateItems(from inputs: [URL], ignoreMacOSMetadata: Bool) throws -> [CreateItem] {
        var items: [CreateItem] = []

        func walkDirectory(dirURL: URL, archivePrefix: String) throws {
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
                        try walkDirectory(dirURL: childURL, archivePrefix: subPrefix)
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
                throw ArchiveError.ioError("Cannot stat input \(resolvedInput.path): \(String(cString: strerror(errno)))")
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
                try walkDirectory(dirURL: resolvedInput, archivePrefix: baseName)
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

    private func sanitizeSimpleRelativePath(_ path: String) throws -> String {
        if path.isEmpty { return "" }
        if path.hasPrefix("/") || path.contains("\0") {
            throw ArchiveError.unsafeEntry("Absolute or null path: \(path)")
        }
        let comps = path.split(separator: "/", omittingEmptySubsequences: true)
        for c in comps {
            if c == "." || c == ".." {
                throw ArchiveError.unsafeEntry("Path traversal component: \(path)")
            }
        }
        return comps.joined(separator: "/")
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
