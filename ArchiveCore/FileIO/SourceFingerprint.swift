import Darwin
import Foundation

/// Captures file identity and modification metadata before an operation to detect concurrent external mutations.
public struct SourceFingerprint: Sendable, Equatable {
    public let url: URL
    public let dev: dev_t
    public let ino: ino_t
    public let size: off_t
    public let mtimeSec: Int
    public let mtimeNsec: Int
    public let mode: mode_t

    public static func capture(url: URL) throws -> SourceFingerprint {
        var st = stat()
        let r = url.path.withCString { Darwin.lstat($0, &st) }
        if r != 0 {
            let code = errno
            if code == EACCES || code == EPERM {
                throw ArchiveError.permissionDenied("Cannot access source file: \(url.lastPathComponent)")
            }
            throw ArchiveError.ioError("Cannot stat source file '\(url.lastPathComponent)': \(String(cString: strerror(code)))")
        }
        return SourceFingerprint(
            url: url,
            dev: st.st_dev,
            ino: st.st_ino,
            size: st.st_size,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec,
            mode: st.st_mode
        )
    }

    public func verifyUnchanged() throws {
        var st = stat()
        let r = url.path.withCString { Darwin.lstat($0, &st) }
        guard r == 0 else {
            throw ArchiveError.sourceChanged("Source file is no longer accessible: \(url.lastPathComponent)")
        }
        if st.st_dev != dev ||
            st.st_ino != ino ||
            st.st_size != size ||
            st.st_mtimespec.tv_sec != mtimeSec ||
            st.st_mtimespec.tv_nsec != mtimeNsec ||
            (st.st_mode & S_IFMT) != (mode & S_IFMT) {
            throw ArchiveError.sourceChanged("Source file changed while task was running: \(url.lastPathComponent)")
        }
    }
}
