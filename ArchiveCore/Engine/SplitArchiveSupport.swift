import Darwin
import Foundation

/// Detected multi-volume split archive sequence (`.001`, `.002`, ...).
public struct SplitArchiveDescriptor: Sendable, Equatable {
    /// Base archive filename without the `.NNN` split suffix (e.g. `Project.zip` or `Backup.tar.gz`).
    public let baseArchiveName: String
    /// Ordered contiguous part URLs starting at `.001`.
    public let partURLs: [URL]
    /// Combined byte size across all parts.
    public let totalBytes: UInt64
}

/// Detects, splits, and transparently reassembles multi-volume archives using the standard
/// `.001`, `.002`, ... sequential split convention (interoperable with 7-Zip, Keka, Bandizip, `cat`).
public enum SplitArchiveSupport {
    private static let supportedInnerExtensions: [String] = [
        ".tar.gz", ".tar.xz", ".tar.bz2",
        ".tgz", ".txz", ".tbz2",
        ".zip", ".7z", ".rar", ".tar", ".gz", ".xz", ".bz2"
    ]

    /// Returns `true` if `url` has a numeric 3-digit split suffix (`.001`..`.999`) wrapping a known archive extension.
    public static func isSplitPartURL(_ url: URL) -> Bool {
        parseSplitBaseName(for: url) != nil
    }

    /// Extracts base archive name (e.g. `Archive.zip` from `Archive.zip.001`), or `nil` if not a split archive part.
    public static func parseSplitBaseName(for url: URL) -> String? {
        let name = url.lastPathComponent
        guard name.count > 4 else { return nil }
        let suffixStart = name.index(name.endIndex, offsetBy: -4)
        let suffix = name[suffixStart...]
        guard suffix.first == "." else { return nil }
        let digits = suffix.dropFirst()
        guard digits.count == 3, digits.allSatisfy({ $0.isASCII && $0.isNumber }), digits != "000" else {
            return nil
        }
        let baseName = String(name[..<suffixStart])
        let lowerBase = baseName.lowercased()
        guard supportedInnerExtensions.contains(where: { lowerBase.hasSuffix($0) && baseName.count > $0.count }) else {
            return nil
        }
        return baseName
    }

    /// Resolves all sequential parts (`.001`..`.NNN`) belonging to `url`, verifying no missing volumes.
    public static func resolveDescriptor(for url: URL) throws -> SplitArchiveDescriptor? {
        guard let baseName = parseSplitBaseName(for: url) else {
            return nil
        }
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        let firstURL = dir.appendingPathComponent("\(baseName).001")
        guard fm.fileExists(atPath: firstURL.path) else {
            throw ArchiveError.corruptedArchive("Missing first split volume: \(baseName).001")
        }

        // Scan directory for any higher numbered parts to catch gaps (e.g., .001 and .003 with missing .002)
        let prefix = baseName + "."
        let siblings = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        var foundNumbers: Set<Int> = []
        for s in siblings {
            let sName = s.lastPathComponent
            guard sName.hasPrefix(prefix), sName.count == prefix.count + 3 else { continue }
            let digits = sName.dropFirst(prefix.count)
            if digits.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(digits), n >= 1 {
                foundNumbers.insert(n)
            }
        }

        guard let maxNum = foundNumbers.max() else {
            throw ArchiveError.corruptedArchive("No valid split volumes found for \(baseName)")
        }

        var parts: [URL] = []
        parts.reserveCapacity(maxNum)
        var totalSize: UInt64 = 0
        for i in 1...maxNum {
            let partName = String(format: "%@.%03d", baseName, i)
            let partURL = dir.appendingPathComponent(partName)
            guard foundNumbers.contains(i), fm.fileExists(atPath: partURL.path) else {
                throw ArchiveError.corruptedArchive("Missing split volume \(partName)")
            }
            let attrs = try fm.attributesOfItem(atPath: partURL.path)
            totalSize += (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            parts.append(partURL)
        }

        return SplitArchiveDescriptor(baseArchiveName: baseName, partURLs: parts, totalBytes: totalSize)
    }

    /// Splits a completed archive file inside `stagingDirectory` into sequential `.001`..`.NNN` files
    /// of at most `volumeSizeBytes` each, deleting `sourceFileURL` upon success.
    public static func splitStagedArchive(
        sourceFileURL: URL,
        in stagingDirectory: URL,
        volumeSizeBytes: UInt64,
        ioBufferSize: Int = 256 * 1024,
        cancellation: CancellationToken? = nil
    ) throws -> [String] {
        guard volumeSizeBytes >= 64 * 1024 else {
            throw ArchiveError.ioError("Split volume size must be at least 64 KiB")
        }

        let inFD = sourceFileURL.path.withCString { Darwin.open($0, O_RDONLY) }
        guard inFD >= 0 else {
            throw ArchiveError.ioError("Failed to open staged archive for splitting: \(String(cString: strerror(errno)))")
        }
        defer { Darwin.close(inFD) }

        let bufSize = max(4096, ioBufferSize)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { buffer.deallocate() }

        var partNames: [String] = []
        var partIndex = 1
        var bytesInCurrentPart: UInt64 = 0
        var outFD: Int32 = -1

        func closeCurrentPart() {
            if outFD >= 0 {
                Darwin.close(outFD)
                outFD = -1
            }
        }
        defer { closeCurrentPart() }

        func openNextPart() throws {
            closeCurrentPart()
            let partName = String(format: "split_part.%03d", partIndex)
            let partURL = stagingDirectory.appendingPathComponent(partName)
            let fd = partURL.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644) }
            guard fd >= 0 else {
                let code = errno
                if code == ENOSPC || code == EDQUOT {
                    throw ArchiveError.insufficientDiskSpace("No disk space left while splitting archive volumes")
                }
                throw ArchiveError.ioError("Failed to create split volume \(partName): \(String(cString: strerror(code)))")
            }
            outFD = fd
            bytesInCurrentPart = 0
            partNames.append(partName)
            partIndex += 1
        }

        try openNextPart()

        while true {
            if cancellation?.isCancelled == true {
                throw ArchiveError.cancelled
            }
            let remainingInPart = volumeSizeBytes - bytesInCurrentPart
            if remainingInPart == 0 {
                try openNextPart()
                continue
            }
            let toRead = Int(min(UInt64(bufSize), remainingInPart))
            let nread = Darwin.read(inFD, buffer, toRead)
            if nread < 0 {
                if errno == EINTR { continue }
                throw ArchiveError.ioError("Failed reading archive during split: \(String(cString: strerror(errno)))")
            }
            if nread == 0 {
                break
            }

            var written = 0
            while written < nread {
                let nw = Darwin.write(outFD, buffer.advanced(by: written), nread - written)
                if nw < 0 {
                    if errno == EINTR { continue }
                    let code = errno
                    if code == ENOSPC || code == EDQUOT {
                        throw ArchiveError.insufficientDiskSpace("No disk space left while writing split volume")
                    }
                    throw ArchiveError.ioError("Failed writing split volume: \(String(cString: strerror(code)))")
                }
                written += nw
            }
            bytesInCurrentPart += UInt64(nread)
        }

        closeCurrentPart()
        try? FileManager.default.removeItem(at: sourceFileURL)
        return partNames
    }
}

/// Holds a temporary reassembled split archive file for seamless `inspect`/`list`/`extract`,
/// automatically deleting its private `0700` temporary directory on `deinit`.
final class ReassembledSplitArchiveHandle {
    let tempDirectoryURL: URL
    let reassembledArchiveURL: URL
    let descriptor: SplitArchiveDescriptor

    init(
        descriptor: SplitArchiveDescriptor,
        ioBufferSize: Int = 256 * 1024,
        cancellation: CancellationToken? = nil
    ) throws {
        self.descriptor = descriptor
        let tmpRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(".QuickZipSplitReassembly-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let combinedURL = tmpRoot.appendingPathComponent(descriptor.baseArchiveName)
        self.tempDirectoryURL = tmpRoot
        self.reassembledArchiveURL = combinedURL

        do {
            // Check temporary volume has enough space for the reassembled stream
            if let values = try? tmpRoot.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
                let avail: UInt64 = {
                    if let v = values.volumeAvailableCapacityForImportantUsage, v > 0 { return UInt64(v) }
                    if let v = values.volumeAvailableCapacity, v > 0 { return UInt64(v) }
                    return UInt64.max
                }()
                if avail < descriptor.totalBytes + 32 * 1024 * 1024 {
                    throw ArchiveError.insufficientDiskSpace("Not enough temporary disk space to reassemble split archive")
                }
            }

            let outFD = combinedURL.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600) }
            guard outFD >= 0 else {
                throw ArchiveError.ioError("Failed to create split reassembly buffer: \(String(cString: strerror(errno)))")
            }
            defer { Darwin.close(outFD) }

            let bufSize = max(4096, ioBufferSize)
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
            defer { buffer.deallocate() }

            for partURL in descriptor.partURLs {
                if cancellation?.isCancelled == true {
                    throw ArchiveError.cancelled
                }
                let inFD = partURL.path.withCString { Darwin.open($0, O_RDONLY) }
                guard inFD >= 0 else {
                    throw ArchiveError.ioError("Failed to open split volume \(partURL.lastPathComponent): \(String(cString: strerror(errno)))")
                }
                defer { Darwin.close(inFD) }

                while true {
                    if cancellation?.isCancelled == true {
                        throw ArchiveError.cancelled
                    }
                    let nr = Darwin.read(inFD, buffer, bufSize)
                    if nr < 0 {
                        if errno == EINTR { continue }
                        throw ArchiveError.ioError("Failed reading split volume \(partURL.lastPathComponent): \(String(cString: strerror(errno)))")
                    }
                    if nr == 0 { break }
                    var written = 0
                    while written < nr {
                        let nw = Darwin.write(outFD, buffer.advanced(by: written), nr - written)
                        if nw < 0 {
                            if errno == EINTR { continue }
                            throw ArchiveError.ioError("Failed writing reassembled split archive: \(String(cString: strerror(errno)))")
                        }
                        written += nw
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: tmpRoot)
            throw error
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: tempDirectoryURL)
    }
}
