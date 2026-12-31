import Darwin
import Foundation

/// Manages an exclusive, same-volume private staging directory (`.QuickZipStaging-<UUID>`, mode `0700`),
/// atomic non-overwriting commit via `renameatx_np(..., RENAME_EXCL)` with auto-increment naming,
/// and deterministic self-owned cleanup.
public final class StagingWorkspace {
    public static let stagingPrefix = ".QuickZipStaging-"
    public static let markerFileName = ".quickzip-staging-marker"

    public let destinationDirectoryURL: URL
    public let stagingDirectoryName: String
    public let stagingDirectoryURL: URL

    private var destDirFD: Int32
    private var stagingDirFD: Int32
    private var cleanedUp = false

    public init(in destinationDirectoryURL: URL) throws {
        self.destinationDirectoryURL = destinationDirectoryURL

        let dFD = destinationDirectoryURL.path.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_DIRECTORY)
        }
        if dFD < 0 {
            let code = errno
            if code == EACCES || code == EPERM {
                throw ArchiveError.permissionDenied("Permission denied accessing output directory: \(destinationDirectoryURL.lastPathComponent)")
            }
            throw ArchiveError.ioError("Failed to open output directory: \(String(cString: strerror(code)))")
        }

        let dirName = Self.stagingPrefix + UUID().uuidString
        let mkR = dirName.withCString { cName in
            Darwin.mkdirat(dFD, cName, 0o700)
        }
        if mkR != 0 {
            let code = errno
            Darwin.close(dFD)
            if code == EACCES || code == EPERM || code == EROFS {
                throw ArchiveError.permissionDenied("Output directory is not writable: \(destinationDirectoryURL.lastPathComponent)")
            }
            if code == ENOSPC || code == EDQUOT {
                throw ArchiveError.insufficientDiskSpace("No space left to create staging workspace")
            }
            throw ArchiveError.ioError("Failed to create exclusive staging directory: \(String(cString: strerror(code)))")
        }

        let sFD = dirName.withCString { cName in
            Darwin.openat(dFD, cName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        }
        if sFD < 0 {
            let code = errno
            _ = dirName.withCString { Darwin.unlinkat(dFD, $0, AT_REMOVEDIR) }
            Darwin.close(dFD)
            throw ArchiveError.ioError("Failed to open staging directory handle: \(String(cString: strerror(code)))")
        }

        self.destDirFD = dFD
        self.stagingDirFD = sFD
        self.stagingDirectoryName = dirName
        self.stagingDirectoryURL = destinationDirectoryURL.appendingPathComponent(dirName, isDirectory: true)

        // Write ownership marker with PID so crash recovery only ever cleans QuickZip's own orphaned staging dirs
        do {
            try writeOwnershipMarker()
        } catch {
            cleanup()
            throw error
        }
    }

    deinit {
        cleanup()
    }

    /// Creates a child directory inside the private staging directory for holding extracted contents before commit.
    public func createPayloadDirectory(named name: String = "payload") throws -> URL {
        let r = name.withCString { Darwin.mkdirat(stagingDirFD, $0, 0o755) }
        if r != 0 {
            let code = errno
            throw ArchiveError.ioError("Failed to create staging payload directory: \(String(cString: strerror(code)))")
        }
        return stagingDirectoryURL.appendingPathComponent(name, isDirectory: true)
    }

    /// Returns a file URL inside the private staging directory for streaming new archive writes.
    public func payloadFileURL(named name: String = "output.tmp") -> URL {
        stagingDirectoryURL.appendingPathComponent(name, isDirectory: false)
    }

    /// Atomically commits a staged item (file or directory) directly into `destinationDirectoryURL`
    /// using `renameatx_np(..., RENAME_EXCL)`. Never overwrites existing files or directories;
    /// on collision automatically increments (`Name (2)`, `Name (3)`, preserving compound extensions like `.tar.gz`).
    public func commit(
        stagedItemName: String,
        desiredName: String,
        preserveExtension: Bool
    ) throws -> URL {
        guard !cleanedUp, destDirFD >= 0, stagingDirFD >= 0 else {
            throw ArchiveError.internalError("StagingWorkspace already closed")
        }

        let sanitizedDesired = Self.sanitizeTopLevelName(desiredName)
        var attempt = 1
        let maxAttempts = 10_000

        while attempt <= maxAttempts {
            let candidate = Self.candidateName(
                desired: sanitizedDesired,
                attempt: attempt,
                preserveExtension: preserveExtension
            )

            let rc = stagedItemName.withCString { cFrom in
                candidate.withCString { cTo in
                    renameatx_np(stagingDirFD, cFrom, destDirFD, cTo, UInt32(RENAME_EXCL))
                }
            }

            if rc == 0 {
                // Committed atomically! Clean up the now-empty staging wrapper.
                cleanup()
                return destinationDirectoryURL.appendingPathComponent(candidate)
            }

            let code = errno
            if code == EEXIST {
                attempt += 1
                continue
            }
            if code == ENOTSUP || code == EINVAL || code == EXDEV {
                throw ArchiveError.unsupportedFilesystemCommit(
                    "Target filesystem does not support atomic non-overwriting commit (errno \(code))"
                )
            }
            if code == EACCES || code == EPERM || code == EROFS {
                throw ArchiveError.permissionDenied("Permission denied committing output to destination")
            }
            if code == ENOSPC || code == EDQUOT {
                throw ArchiveError.insufficientDiskSpace("No space left while committing output")
            }
            throw ArchiveError.ioError("Atomic commit failed for '\(candidate)': \(String(cString: strerror(code)))")
        }

        throw ArchiveError.outputConflict("Exceeded maximum conflict retries for '\(sanitizedDesired)'")
    }

    /// Atomically commits a sequence of split archive parts (`.001`, `.002`, ...) using a single
    /// conflict-free base archive filename (auto-incrementing if `.001` already exists).
    public func commitSplitParts(
        stagedPartNames: [String],
        desiredBaseArchiveName: String
    ) throws -> [URL] {
        guard !cleanedUp, destDirFD >= 0, stagingDirFD >= 0 else {
            throw ArchiveError.internalError("StagingWorkspace already closed")
        }
        guard !stagedPartNames.isEmpty else {
            throw ArchiveError.internalError("No split parts to commit")
        }

        let sanitizedDesired = Self.sanitizeTopLevelName(desiredBaseArchiveName)
        var attempt = 1
        let maxAttempts = 10_000

        while attempt <= maxAttempts {
            let baseCandidate = Self.candidateName(
                desired: sanitizedDesired,
                attempt: attempt,
                preserveExtension: true
            )
            let firstTarget = "\(baseCandidate).001"

            let rc = stagedPartNames[0].withCString { cFrom in
                firstTarget.withCString { cTo in
                    renameatx_np(stagingDirFD, cFrom, destDirFD, cTo, UInt32(RENAME_EXCL))
                }
            }

            if rc == 0 {
                var committedNames: [String] = [firstTarget]
                var committedURLs: [URL] = [destinationDirectoryURL.appendingPathComponent(firstTarget)]

                do {
                    for idx in 1..<stagedPartNames.count {
                        let partSuffix = String(format: ".%03d", idx + 1)
                        let partTarget = baseCandidate + partSuffix
                        let partRC = stagedPartNames[idx].withCString { cFrom in
                            partTarget.withCString { cTo in
                                renameatx_np(stagingDirFD, cFrom, destDirFD, cTo, UInt32(RENAME_EXCL))
                            }
                        }
                        if partRC != 0 {
                            let code = errno
                            if code == EEXIST {
                                // Collision on later part: roll back committed parts back to staging and bump attempt
                                for (revIdx, name) in committedNames.enumerated() {
                                    _ = name.withCString { cDest in
                                        stagedPartNames[revIdx].withCString { cStage in
                                            renameatx_np(destDirFD, cDest, stagingDirFD, cStage, 0)
                                        }
                                    }
                                }
                                committedNames.removeAll()
                                committedURLs.removeAll()
                                attempt += 1
                                break
                            }
                            throw ArchiveError.ioError("Failed committing split part '\(partTarget)': \(String(cString: strerror(code)))")
                        }
                        committedNames.append(partTarget)
                        committedURLs.append(destinationDirectoryURL.appendingPathComponent(partTarget))
                    }
                } catch {
                    for name in committedNames {
                        _ = name.withCString { Darwin.unlinkat(destDirFD, $0, 0) }
                    }
                    throw error
                }

                if committedURLs.count == stagedPartNames.count {
                    cleanup()
                    return committedURLs
                }
                continue
            }

            let code = errno
            if code == EEXIST {
                attempt += 1
                continue
            }
            if code == ENOTSUP || code == EINVAL || code == EXDEV {
                throw ArchiveError.unsupportedFilesystemCommit(
                    "Target filesystem does not support atomic non-overwriting commit (errno \(code))"
                )
            }
            if code == EACCES || code == EPERM || code == EROFS {
                throw ArchiveError.permissionDenied("Permission denied committing split output to destination")
            }
            if code == ENOSPC || code == EDQUOT {
                throw ArchiveError.insufficientDiskSpace("No space left while committing split output")
            }
            throw ArchiveError.ioError("Atomic split commit failed for '\(firstTarget)': \(String(cString: strerror(code)))")
        }

        throw ArchiveError.outputConflict("Exceeded maximum conflict retries for split archive '\(sanitizedDesired)'")
    }

    /// Commits every direct top-level child inside `stagedDirName` into `destinationDirectoryURL`
    /// without overwriting existing items (auto-incrementing on name collisions).
    public func commitDirectChildren(fromStagedDirectory stagedDirName: String) throws -> [URL] {
        guard !cleanedUp, destDirFD >= 0, stagingDirFD >= 0 else {
            throw ArchiveError.internalError("StagingWorkspace already closed")
        }

        let childDirURL = stagingDirectoryURL.appendingPathComponent(stagedDirName, isDirectory: true)
        let children = try FileManager.default.contentsOfDirectory(
            at: childDirURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }

        guard !children.isEmpty else {
            return []
        }

        let subFD = stagedDirName.withCString { Darwin.openat(stagingDirFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        if subFD < 0 {
            throw ArchiveError.ioError("Failed to open staged directory handle: \(String(cString: strerror(errno)))")
        }
        defer { Darwin.close(subFD) }

        var committedURLs: [URL] = []
        for child in children {
            let childName = child.lastPathComponent
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let sanitized = Self.sanitizeTopLevelName(childName)

            var attempt = 1
            var committedURL: URL?
            while attempt <= 10_000 {
                let candidate = Self.candidateName(
                    desired: sanitized,
                    attempt: attempt,
                    preserveExtension: !isDir
                )
                let rc = childName.withCString { cFrom in
                    candidate.withCString { cTo in
                        renameatx_np(subFD, cFrom, destDirFD, cTo, UInt32(RENAME_EXCL))
                    }
                }
                if rc == 0 {
                    committedURL = destinationDirectoryURL.appendingPathComponent(candidate)
                    break
                }
                let code = errno
                if code == EEXIST {
                    attempt += 1
                    continue
                }
                if code == ENOTSUP || code == EINVAL || code == EXDEV {
                    throw ArchiveError.unsupportedFilesystemCommit("Target filesystem does not support atomic non-overwriting commit (errno \(code))")
                }
                if code == EACCES || code == EPERM || code == EROFS {
                    throw ArchiveError.permissionDenied("Permission denied committing '\(candidate)' to destination")
                }
                if code == ENOSPC || code == EDQUOT {
                    throw ArchiveError.insufficientDiskSpace("No space left while committing '\(candidate)'")
                }
                throw ArchiveError.ioError("Atomic commit failed for '\(candidate)': \(String(cString: strerror(code)))")
            }

            guard let url = committedURL else {
                throw ArchiveError.outputConflict("Exceeded maximum conflict retries for '\(sanitized)'")
            }
            committedURLs.append(url)
        }

        cleanup()
        return committedURLs
    }

    /// Removes only this workspace's private staging directory and releases its descriptors.
    public func cleanup() {
        guard !cleanedUp else { return }
        cleanedUp = true

        if stagingDirFD >= 0 {
            Darwin.close(stagingDirFD)
            stagingDirFD = -1
        }
        if destDirFD >= 0 {
            Darwin.close(destDirFD)
            destDirFD = -1
        }

        // Remove only our uniquely named private staging directory
        try? FileManager.default.removeItem(at: stagingDirectoryURL)
    }

    private func writeOwnershipMarker() throws {
        let fd = Self.markerFileName.withCString { cName in
            Darwin.openat(stagingDirFD, cName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        }
        if fd < 0 {
            throw ArchiveError.ioError("Failed to create staging ownership marker: \(String(cString: strerror(errno)))")
        }
        defer { Darwin.close(fd) }
        let content = "quickzip-staging-v1\npid=\(getpid())\ntimestamp=\(Int(Date().timeIntervalSince1970))\n"
        _ = content.withCString { cStr in
            Darwin.write(fd, cStr, strlen(cStr))
        }
    }

    public static func sanitizeTopLevelName(_ name: String) -> String {
        let trimmed = name
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return "Archive"
        }
        return trimmed
    }

    /// Computes collision-retry names while preserving compound extensions like `.tar.gz`, `.tar.xz`, `.tar.bz2`.
    public static func candidateName(desired: String, attempt: Int, preserveExtension: Bool) -> String {
        guard attempt > 1 else { return desired }
        guard preserveExtension else {
            return "\(desired) (\(attempt))"
        }

        let lower = desired.lowercased()
        let compoundSuffixes = [".tar.gz", ".tar.xz", ".tar.bz2"]
        for suffix in compoundSuffixes where lower.hasSuffix(suffix) && desired.count > suffix.count {
            let base = String(desired.dropLast(suffix.count))
            let origSuffix = String(desired.suffix(suffix.count))
            return "\(base) (\(attempt))\(origSuffix)"
        }

        if let dotIdx = desired.lastIndex(of: "."), dotIdx != desired.startIndex {
            let base = String(desired[..<dotIdx])
            let ext = String(desired[dotIdx...])
            return "\(base) (\(attempt))\(ext)"
        }
        return "\(desired) (\(attempt))"
    }
}

/// Discovers and removes orphaned `.QuickZipStaging-*` directories left behind by prior crashed sessions.
public enum StagingCleaner {
    @discardableResult
    public static func cleanupOrphanedStaging(in directoryURL: URL, forceIgnorePID: Bool = false) -> Int {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return 0
        }

        var removedCount = 0
        for child in children {
            let name = child.lastPathComponent
            guard name.hasPrefix(StagingWorkspace.stagingPrefix) else { continue }

            // Refuse to follow symlinks
            var st = stat()
            guard child.path.withCString({ Darwin.lstat($0, &st) }) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR else { continue }

            let markerURL = child.appendingPathComponent(StagingWorkspace.markerFileName)
            guard let markerText = try? String(contentsOf: markerURL, encoding: .utf8),
                  markerText.hasPrefix("quickzip-staging-v1\n") else {
                continue
            }

            if !forceIgnorePID, let pid = parsePID(from: markerText) {
                // Skip active QuickZip process staging directories
                if pid == getpid() { continue }
                if kill(pid, 0) == 0 || errno == EPERM {
                    continue
                }
            }

            if (try? fm.removeItem(at: child)) != nil {
                removedCount += 1
            }
        }
        return removedCount
    }

    private static func parsePID(from marker: String) -> pid_t? {
        for line in marker.split(separator: "\n") {
            if line.hasPrefix("pid="), let val = Int32(line.dropFirst(4)) {
                return pid_t(val)
            }
        }
        return nil
    }
}
