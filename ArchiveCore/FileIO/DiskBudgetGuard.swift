import Darwin
import Foundation

public struct ResourceBudget: Sendable, Equatable {
    public var maxEntries: Int
    public var maxDirectoryDepth: Int
    public var maxTotalWrittenBytes: UInt64
    public var maxDeclaredLogicalBytes: UInt64
    public var minFreeSpaceReserveBytes: UInt64

    public static let `default` = ResourceBudget(
        maxEntries: 200_000,
        maxDirectoryDepth: 64,
        maxTotalWrittenBytes: 64 * 1024 * 1024 * 1024,      // 64 GiB
        maxDeclaredLogicalBytes: 64 * 1024 * 1024 * 1024,   // 64 GiB
        minFreeSpaceReserveBytes: 128 * 1024 * 1024         // 128 MiB reserve
    )

    public init(
        maxEntries: Int = 200_000,
        maxDirectoryDepth: Int = 64,
        maxTotalWrittenBytes: UInt64 = 64 * 1024 * 1024 * 1024,
        maxDeclaredLogicalBytes: UInt64 = 64 * 1024 * 1024 * 1024,
        minFreeSpaceReserveBytes: UInt64 = 128 * 1024 * 1024
    ) {
        self.maxEntries = maxEntries
        self.maxDirectoryDepth = maxDirectoryDepth
        self.maxTotalWrittenBytes = maxTotalWrittenBytes
        self.maxDeclaredLogicalBytes = maxDeclaredLogicalBytes
        self.minFreeSpaceReserveBytes = minFreeSpaceReserveBytes
    }
}

/// Continuously enforces entry count, declared logical size, actual written bytes, and volume free space.
public final class DiskBudgetGuard {
    public let budget: ResourceBudget
    public private(set) var entryCount: Int = 0
    public private(set) var declaredLogicalBytes: UInt64 = 0
    public private(set) var actualWrittenBytes: UInt64 = 0

    private let targetVolumeURL: URL
    private var bytesSinceLastSpaceCheck: UInt64 = 0
    private let spaceCheckStride: UInt64 = 16 * 1024 * 1024 // Re-check statvfs every 16 MiB written

    public init(budget: ResourceBudget = .default, targetVolumeURL: URL) {
        self.budget = budget
        self.targetVolumeURL = targetVolumeURL
    }

    public static func availableVolumeBytes(at directoryURL: URL) throws -> UInt64 {
        var vfs = statvfs()
        let r = directoryURL.path.withCString { statvfs($0, &vfs) }
        if r != 0 {
            let code = errno
            if code == EACCES || code == EPERM {
                throw ArchiveError.permissionDenied("Permission denied querying disk space for \(directoryURL.lastPathComponent)")
            }
            throw ArchiveError.ioError("statvfs failed: \(String(cString: strerror(code)))")
        }
        let availBlocks = UInt64(vfs.f_bavail)
        let fragSize = UInt64(vfs.f_frsize > 0 ? vfs.f_frsize : vfs.f_bsize)
        let (product, overflow) = availBlocks.multipliedReportingOverflow(by: fragSize)
        return overflow ? UInt64.max : product
    }

    private static func volumeDeviceID(at directoryURL: URL) -> dev_t? {
        var st = stat()
        let r = directoryURL.path.withCString { stat($0, &st) }
        return r == 0 ? st.st_dev : nil
    }

    /// Pre-flight check accounting for both target volume and optional engine temp volume (e.g., 7z TMPDIR).
    public func checkPreflightDiskSpace(
        estimatedOutputBytes: UInt64,
        tempDirectoryURL: URL? = nil,
        estimatedTempBytes: UInt64 = 0
    ) throws {
        let targetAvail = try Self.availableVolumeBytes(at: targetVolumeURL)
        let reserve = budget.minFreeSpaceReserveBytes

        if let tempURL = tempDirectoryURL, estimatedTempBytes > 0 {
            let sameVol = (Self.volumeDeviceID(at: targetVolumeURL) == Self.volumeDeviceID(at: tempURL))
            if sameVol {
                let needed = estimatedOutputBytes.saturatingAdd(estimatedTempBytes).saturatingAdd(reserve)
                if targetAvail < needed {
                    throw ArchiveError.insufficientDiskSpace(
                        "Insufficient disk space on target volume (need ~\(needed / (1024 * 1024)) MiB including 7z temp, available \(targetAvail / (1024 * 1024)) MiB)"
                    )
                }
                return
            } else {
                let tempAvail = try Self.availableVolumeBytes(at: tempURL)
                let tempNeeded = estimatedTempBytes.saturatingAdd(reserve)
                if tempAvail < tempNeeded {
                    throw ArchiveError.insufficientDiskSpace(
                        "Insufficient temporary disk space for 7z compression (need ~\(tempNeeded / (1024 * 1024)) MiB, available \(tempAvail / (1024 * 1024)) MiB)"
                    )
                }
            }
        }

        let targetNeeded = estimatedOutputBytes.saturatingAdd(reserve)
        if targetAvail < targetNeeded {
            throw ArchiveError.insufficientDiskSpace(
                "Insufficient disk space on target volume (need ~\(targetNeeded / (1024 * 1024)) MiB, available \(targetAvail / (1024 * 1024)) MiB)"
            )
        }
    }

    public func recordEntry(declaredSize: Int64?) throws {
        entryCount += 1
        if entryCount > budget.maxEntries {
            throw ArchiveError.budgetExceeded("Entry count exceeds limit (\(budget.maxEntries))")
        }
        if let sz = declaredSize, sz > 0 {
            let added = UInt64(sz)
            declaredLogicalBytes = declaredLogicalBytes.saturatingAdd(added)
            if declaredLogicalBytes > budget.maxDeclaredLogicalBytes {
                throw ArchiveError.budgetExceeded("Declared expanded archive size exceeds budget")
            }
        }
    }

    public func recordWrittenBytes(_ count: UInt64) throws {
        actualWrittenBytes = actualWrittenBytes.saturatingAdd(count)
        if actualWrittenBytes > budget.maxTotalWrittenBytes {
            throw ArchiveError.budgetExceeded("Written data exceeds budget (\(budget.maxTotalWrittenBytes) bytes)")
        }
        bytesSinceLastSpaceCheck = bytesSinceLastSpaceCheck.saturatingAdd(count)
        if bytesSinceLastSpaceCheck >= spaceCheckStride {
            bytesSinceLastSpaceCheck = 0
            let avail = try Self.availableVolumeBytes(at: targetVolumeURL)
            if avail < budget.minFreeSpaceReserveBytes {
                throw ArchiveError.insufficientDiskSpace("Target volume free space fell below safety reserve")
            }
        }
    }
}

private extension UInt64 {
    func saturatingAdd(_ other: UInt64) -> UInt64 {
        let (sum, overflow) = self.addingReportingOverflow(other)
        return overflow ? UInt64.max : sum
    }
}
