import Darwin
import Foundation

/// Scoped POSIX file descriptor wrapper for regular file writing inside a FD-confined directory tree.
public final class ScopedOutputFile {
    private var fd: Int32
    private let modificationDate: Date?
    public private(set) var bytesWritten: UInt64 = 0

    fileprivate init(fd: Int32, modificationDate: Date?) {
        self.fd = fd
        self.modificationDate = modificationDate
    }

    deinit {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    public func writeAll(buffer: UnsafeRawPointer, count: Int) throws {
        guard fd >= 0 else {
            throw ArchiveError.ioError("Attempted to write to closed file descriptor")
        }
        var offset = 0
        while offset < count {
            let n = Darwin.write(fd, buffer.advanced(by: offset), count - offset)
            if n < 0 {
                if errno == EINTR { continue }
                let code = errno
                if code == ENOSPC || code == EDQUOT {
                    throw ArchiveError.insufficientDiskSpace("No space left on target volume while writing")
                }
                throw ArchiveError.ioError("Write failed: \(String(cString: strerror(code)))")
            }
            offset += n
            bytesWritten += UInt64(n)
        }
    }

    /// Applies bounded mtime (if valid) and closes descriptor. Ignores owner/SUID/xattr strictly.
    public func finishAndClose() throws {
        guard fd >= 0 else { return }
        if let mtime = modificationDate {
            Self.applyBoundedMtime(fd: fd, date: mtime)
        }
        let closeResult = Darwin.close(fd)
        fd = -1
        if closeResult != 0 {
            let code = errno
            if code == ENOSPC || code == EDQUOT {
                throw ArchiveError.insufficientDiskSpace("No space left on target volume during close")
            }
            throw ArchiveError.ioError("Close failed: \(String(cString: strerror(code)))")
        }
    }

    public func abortAndClose() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    private static func applyBoundedMtime(fd: Int32, date: Date) {
        let sec = date.timeIntervalSince1970
        // Clamp to reasonable range [1980-01-01, 2100-01-01] to reject corrupted extreme timestamps
        let minSec: TimeInterval = 315_532_800   // 1980-01-01
        let maxSec: TimeInterval = 4_102_444_800 // 2100-01-01
        guard sec.isFinite, sec >= minSec, sec <= maxSec else { return }
        var times = (
            timespec(tv_sec: time_t(sec), tv_nsec: 0),
            timespec(tv_sec: time_t(sec), tv_nsec: 0)
        )
        withUnsafePointer(to: &times) { ptr in
            ptr.withMemoryRebound(to: timespec.self, capacity: 2) { tsPtr in
                _ = futimens(fd, tsPtr)
            }
        }
    }
}

/// Directory-FD confined writer that never traverses symlinks (`O_NOFOLLOW`) and never escapes `rootFD`.
public final class DirFDWriter {
    private var rootFD: Int32

    public init(rootDirectoryURL: URL) throws {
        let fd = rootDirectoryURL.path.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        }
        if fd < 0 {
            let code = errno
            if code == EACCES || code == EPERM {
                throw ArchiveError.permissionDenied("Permission denied opening staging root: \(rootDirectoryURL.lastPathComponent)")
            }
            throw ArchiveError.ioError("Failed to open staging directory handle: \(String(cString: strerror(code)))")
        }
        self.rootFD = fd
    }

    deinit {
        close()
    }

    public func close() {
        if rootFD >= 0 {
            Darwin.close(rootFD)
            rootFD = -1
        }
    }

    /// Creates nested directories under `rootFD` using `mkdirat` + `openat(O_DIRECTORY | O_NOFOLLOW)`.
    public func ensureDirectory(components: [String], modificationDate: Date? = nil) throws {
        guard rootFD >= 0 else {
            throw ArchiveError.ioError("DirFDWriter is closed")
        }
        guard !components.isEmpty else { return }

        let dirFD = try openOrCreateSubdirectoryFD(components: components)
        defer { Darwin.close(dirFD) }

        if let mtime = modificationDate {
            let sec = mtime.timeIntervalSince1970
            if sec.isFinite, sec >= 315_532_800, sec <= 4_102_444_800 {
                var times = (
                    timespec(tv_sec: time_t(sec), tv_nsec: 0),
                    timespec(tv_sec: time_t(sec), tv_nsec: 0)
                )
                withUnsafePointer(to: &times) { ptr in
                    ptr.withMemoryRebound(to: timespec.self, capacity: 2) { tsPtr in
                        _ = futimens(dirFD, tsPtr)
                    }
                }
            }
        }
    }

    /// Exclusively creates a regular file (`O_CREAT | O_EXCL | O_NOFOLLOW`, mode `0644`) inside `rootFD`.
    public func createRegularFile(components: [String], modificationDate: Date? = nil) throws -> ScopedOutputFile {
        guard rootFD >= 0 else {
            throw ArchiveError.ioError("DirFDWriter is closed")
        }
        guard let fileName = components.last else {
            throw ArchiveError.unsafeEntry("Missing filename component")
        }

        let parentComponents = Array(components.dropLast())
        let parentFD: Int32
        let shouldCloseParent: Bool

        if parentComponents.isEmpty {
            parentFD = rootFD
            shouldCloseParent = false
        } else {
            parentFD = try openOrCreateSubdirectoryFD(components: parentComponents)
            shouldCloseParent = true
        }
        defer {
            if shouldCloseParent { Darwin.close(parentFD) }
        }

        let fileFD = fileName.withCString { cName in
            Darwin.openat(parentFD, cName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        }
        if fileFD < 0 {
            let code = errno
            if code == EEXIST {
                throw ArchiveError.pathCollision("Target file already exists in staging: \(components.joined(separator: "/"))")
            }
            if code == ELOOP {
                throw ArchiveError.unsafeEntry("Refused symlink traversal at: \(components.joined(separator: "/"))")
            }
            if code == ENOSPC || code == EDQUOT {
                throw ArchiveError.insufficientDiskSpace("No space left on target volume")
            }
            if code == EACCES || code == EPERM {
                throw ArchiveError.permissionDenied("Permission denied creating file: \(fileName)")
            }
            throw ArchiveError.ioError("Failed to create file \(fileName): \(String(cString: strerror(code)))")
        }

        return ScopedOutputFile(fd: fileFD, modificationDate: modificationDate)
    }

    private func openOrCreateSubdirectoryFD(components: [String]) throws -> Int32 {
        var currentFD = rootFD
        var ownsCurrent = false

        for comp in components {
            let mkResult = comp.withCString { cName in
                Darwin.mkdirat(currentFD, cName, 0o755)
            }
            if mkResult != 0 {
                let code = errno
                if code != EEXIST {
                    if ownsCurrent { Darwin.close(currentFD) }
                    if code == ENOSPC || code == EDQUOT {
                        throw ArchiveError.insufficientDiskSpace("No space left creating directory \(comp)")
                    }
                    if code == EACCES || code == EPERM {
                        throw ArchiveError.permissionDenied("Permission denied creating directory \(comp)")
                    }
                    throw ArchiveError.ioError("mkdirat failed for \(comp): \(String(cString: strerror(code)))")
                }
            }

            let nextFD = comp.withCString { cName in
                Darwin.openat(currentFD, cName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            }
            if ownsCurrent { Darwin.close(currentFD) }

            if nextFD < 0 {
                let code = errno
                if code == ELOOP || code == ENOTDIR {
                    throw ArchiveError.unsafeEntry("Directory component is symlink or non-directory: \(comp)")
                }
                throw ArchiveError.ioError("openat directory failed for \(comp): \(String(cString: strerror(code)))")
            }

            currentFD = nextFD
            ownsCurrent = true
        }

        return currentFD
    }
}
