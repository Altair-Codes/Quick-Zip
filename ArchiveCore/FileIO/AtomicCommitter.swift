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

        // Write ownership marker with PID so crash recovery only ever cleans Quick-zip's own orphaned staging dirs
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
                // Skip active Quick-zip process staging directories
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
