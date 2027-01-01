import Foundation

public enum ArchiveFormat: String, Sendable, CaseIterable, Codable {
    case zip
    case sevenZip = "7z"
    case rar4
    case rar5
    case tar
    case tarGz = "tar.gz"
    case tarXz = "tar.xz"
    case tarBz2 = "tar.bz2"
    case singleGz = "gz"
    case singleXz = "xz"
    case singleBz2 = "bz2"

    public var isSingleFileStream: Bool {
        switch self {
        case .singleGz, .singleXz, .singleBz2:
            return true
        default:
            return false
        }
    }

    public var displayName: String {
        switch self {
        case .zip: return "ZIP"
        case .sevenZip: return "7z"
        case .rar4: return "RAR"
        case .rar5: return "RAR5"
        case .tar: return "TAR"
        case .tarGz: return "TAR.GZ"
        case .tarXz: return "TAR.XZ"
        case .tarBz2: return "TAR.BZ2"
        case .singleGz: return "GZIP"
        case .singleXz: return "XZ"
        case .singleBz2: return "BZIP2"
        }
    }
}

public enum WritableArchiveFormat: String, Sendable, CaseIterable, Codable {
    case zip
    case sevenZip = "7z"
    case tarGz = "tar.gz"

    public var fileExtension: String {
        switch self {
        case .zip: return ".zip"
        case .sevenZip: return ".7z"
        case .tarGz: return ".tar.gz"
        }
    }

    /// Strips any known trailing archive extension from user input to avoid duplicate suffixes (e.g. `foo.zip` -> `foo`).
    public static func stripKnownArchiveExtension(from name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let knownSuffixes = [
            ".tar.gz", ".tar.xz", ".tar.bz2",
            ".tgz", ".txz", ".tbz2",
            ".zip", ".7z", ".rar", ".tar", ".gz", ".xz", ".bz2"
        ]
        for suffix in knownSuffixes where lower.hasSuffix(suffix) && trimmed.count > suffix.count {
            return String(trimmed.dropLast(suffix.count))
        }
        return trimmed
    }

    public func fullFileName(baseName: String) -> String {
        let stripped = Self.stripKnownArchiveExtension(from: baseName)
        let clean = StagingWorkspace.sanitizeTopLevelName(stripped)
        return clean + fileExtension
    }
}

public enum CompressionLevel: String, Sendable, CaseIterable, Codable {
    case fast
    case standard
    case high

    /// Empirically locked P0 parameter mapping.
    public func engineLevel(for format: WritableArchiveFormat) -> Int32 {
        switch format {
        case .zip:
            switch self {
            case .fast: return 1
            case .standard: return 3
            case .high: return 6
            }
        case .sevenZip:
            // Single-threaded low-memory LZMA2 presets (11–111 MiB peak, well under 256 MiB ceiling)
            switch self {
            case .fast: return 1
            case .standard: return 3
            case .high: return 5
            }
        case .tarGz:
            switch self {
            case .fast: return 1
            case .standard: return 6
            case .high: return 9
            }
        }
    }

    /// In ZIP fast mode, pre-compressed media entries use per-entry Store (~40x faster, ~98% less CPU in P0 tests).
    public func shouldUseStoreForCompressedMedia(format: WritableArchiveFormat) -> Bool {
        format == .zip && self == .fast
    }
}

public enum FilenameEncoding: String, Sendable, CaseIterable, Codable {
    case auto
    case gbk
    case cp437
    case shiftJIS

    public var libarchiveCharset: String? {
        switch self {
        case .auto: return nil
        case .gbk: return "GBK"
        case .cp437: return "CP437"
        case .shiftJIS: return "SHIFT_JIS"
        }
    }
}

public enum ArchiveEncryptionKind: String, Sendable, Codable {
    case none
    case zipCrypto
    case winZipAES128
    case winZipAES192
    case winZipAES256
    case unsupported
    case unknown
}

public enum ArchiveWriteEncryption: String, Sendable, CaseIterable, Codable {
    case none
    case aes256
    case zipCrypto
}

public enum ExtractOutputMode: String, Sendable, CaseIterable, Codable {
    /// Always creates `<archiveStem>/` (auto-numbered on conflict) and extracts inside it.
    case intoSubfolder
    /// Avoids double nesting: if archive has a single top-level folder (or single file), commits it directly
    /// into `destinationDirectory`; otherwise wraps multiple loose root items into `<archiveStem>/`.
    case smartIntoDestination
    /// Extracts top-level items directly into `destinationDirectory` (auto-numbered on conflict, never overwriting).
    case directIntoDestination
}

public struct ArchiveInspection: Sendable, Codable {
    public let format: ArchiveFormat
    public let encryption: ArchiveEncryptionKind
    public let isSingleFileStream: Bool
    public let hasEncryptedEntries: Bool
    public let hasEncryptedHeaders: Bool
    public let hasLegacyNonUTF8Names: Bool
    public let isZip64: Bool
    public let isSplitArchive: Bool
    public let splitPartCount: Int
    public let rawFormatName: String
    public let rawFilterName: String
    public let suggestedSingleFileName: String?

    public var canBrowseEntries: Bool { !isSingleFileStream && !hasEncryptedHeaders }
    public var canExtractSelected: Bool { !isSingleFileStream && !hasEncryptedHeaders }
    public var canExtractAll: Bool {
        if hasEncryptedEntries {
            switch encryption {
            case .zipCrypto, .winZipAES128, .winZipAES192, .winZipAES256:
                return format == .zip
            default:
                return false
            }
        }
        return true
    }

    public init(
        format: ArchiveFormat,
        encryption: ArchiveEncryptionKind,
        isSingleFileStream: Bool,
        hasEncryptedEntries: Bool,
        hasEncryptedHeaders: Bool,
        hasLegacyNonUTF8Names: Bool,
        isZip64: Bool,
        isSplitArchive: Bool = false,
        splitPartCount: Int = 1,
        rawFormatName: String,
        rawFilterName: String,
        suggestedSingleFileName: String?
    ) {
        self.format = format
        self.encryption = encryption
        self.isSingleFileStream = isSingleFileStream
        self.hasEncryptedEntries = hasEncryptedEntries
        self.hasEncryptedHeaders = hasEncryptedHeaders
        self.hasLegacyNonUTF8Names = hasLegacyNonUTF8Names
        self.isZip64 = isZip64
        self.isSplitArchive = isSplitArchive
        self.splitPartCount = splitPartCount
        self.rawFormatName = rawFormatName
        self.rawFilterName = rawFilterName
        self.suggestedSingleFileName = suggestedSingleFileName
    }
}

public enum ArchiveEntryKind: String, Sendable, Codable {
    case file
    case directory
    case symlink
    case other
}

public struct ArchiveEntry: Sendable, Identifiable, Hashable, Codable {
    public let id: UInt64
    public let path: String
    public let kind: ArchiveEntryKind
    public let size: Int64?
    public let modificationDate: Date?
    public let isEncrypted: Bool
    public let hasHardlink: Bool

    public init(
        id: UInt64,
        path: String,
        kind: ArchiveEntryKind,
        size: Int64?,
        modificationDate: Date?,
        isEncrypted: Bool,
        hasHardlink: Bool
    ) {
        self.id = id
        self.path = path
        self.kind = kind
        self.size = size
        self.modificationDate = modificationDate
        self.isEncrypted = isEncrypted
        self.hasHardlink = hasHardlink
    }
}

public struct ArchiveWarning: Sendable, Equatable, Codable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct ExtractRequest: Sendable {
    public let taskID: UUID
    public let archiveURL: URL
    public let destinationDirectory: URL
    public let selectedEntryIDs: Set<UInt64>?
    /// Optional explicit directory paths (relative, normalized with `/`) to expand alongside `selectedEntryIDs`
    /// so implicit/synthetic directories (omitted from ZIP central directory) extract all descendants cleanly.
    public let selectedDirectoryPaths: Set<String>?
    /// Optional archive-relative directory prefix (e.g. `"Docs"` or `"Docs/Sub"`) stripped from
    /// extracted paths so drag-out extraction commits selected items directly at destination root
    /// without re-creating parent ancestor directories.
    public let stripPathPrefix: String?
    public let encoding: FilenameEncoding
    public let password: String?
    public let outputMode: ExtractOutputMode
    public let budget: ResourceBudget

    public init(
        taskID: UUID = UUID(),
        archiveURL: URL,
        destinationDirectory: URL,
        selectedEntryIDs: Set<UInt64>? = nil,
        selectedDirectoryPaths: Set<String>? = nil,
        stripPathPrefix: String? = nil,
        encoding: FilenameEncoding = .auto,
        password: String? = nil,
        outputMode: ExtractOutputMode = .intoSubfolder,
        budget: ResourceBudget = .default
    ) {
        self.taskID = taskID
        self.archiveURL = archiveURL
        self.destinationDirectory = destinationDirectory
        self.selectedEntryIDs = selectedEntryIDs
        self.selectedDirectoryPaths = selectedDirectoryPaths
        self.stripPathPrefix = stripPathPrefix
        self.encoding = encoding
        self.password = password
        self.outputMode = outputMode
        self.budget = budget
    }
}

public struct ExtractResult: Sendable, Equatable {
    public let outputURL: URL
    public let outputURLs: [URL]
    public let extractedFiles: Int
    public let extractedDirectories: Int
    public let totalBytesWritten: UInt64
    public let warnings: [ArchiveWarning]

    public init(
        outputURL: URL,
        outputURLs: [URL]? = nil,
        extractedFiles: Int,
        extractedDirectories: Int,
        totalBytesWritten: UInt64,
        warnings: [ArchiveWarning] = []
    ) {
        self.outputURL = outputURL
        self.outputURLs = outputURLs ?? [outputURL]
        self.extractedFiles = extractedFiles
        self.extractedDirectories = extractedDirectories
        self.totalBytesWritten = totalBytesWritten
        self.warnings = warnings
    }
}

public struct CreateRequest: Sendable {
    public let taskID: UUID
    public let inputURLs: [URL]
    public let destinationDirectory: URL
    public let baseName: String
    public let format: WritableArchiveFormat
    public let level: CompressionLevel
    public let ignoreMacOSMetadata: Bool
    public let password: String?
    public let encryption: ArchiveWriteEncryption
    public let splitVolumeSizeBytes: UInt64?
    public let budget: ResourceBudget

    public init(
        taskID: UUID = UUID(),
        inputURLs: [URL],
        destinationDirectory: URL,
        baseName: String,
        format: WritableArchiveFormat = .zip,
        level: CompressionLevel = .standard,
        ignoreMacOSMetadata: Bool = true,
        password: String? = nil,
        encryption: ArchiveWriteEncryption = .none,
        splitVolumeSizeBytes: UInt64? = nil,
        budget: ResourceBudget = .default
    ) {
        self.taskID = taskID
        self.inputURLs = inputURLs
        self.destinationDirectory = destinationDirectory
        self.baseName = baseName
        self.format = format
        self.level = level
        self.ignoreMacOSMetadata = ignoreMacOSMetadata
        self.password = password
        self.encryption = encryption
        self.splitVolumeSizeBytes = splitVolumeSizeBytes
        self.budget = budget
    }
}

public struct CreateResult: Sendable, Equatable {
    public let outputURL: URL
    public let splitPartURLs: [URL]
    public let archivedFiles: Int
    public let archivedDirectories: Int
    public let inputBytesRead: UInt64
    public let outputFileSize: UInt64
    public let warnings: [ArchiveWarning]

    public init(
        outputURL: URL,
        splitPartURLs: [URL] = [],
        archivedFiles: Int,
        archivedDirectories: Int,
        inputBytesRead: UInt64,
        outputFileSize: UInt64,
        warnings: [ArchiveWarning] = []
    ) {
        self.outputURL = outputURL
        self.splitPartURLs = splitPartURLs.isEmpty ? [outputURL] : splitPartURLs
        self.archivedFiles = archivedFiles
        self.archivedDirectories = archivedDirectories
        self.inputBytesRead = inputBytesRead
        self.outputFileSize = outputFileSize
        self.warnings = warnings
    }
}

public enum ArchiveError: Error, Sendable, Equatable, CustomStringConvertible {
    case unsupportedFormat(String)
    case passwordRequired
    case passwordIncorrectOrCorrupt(String)
    case checksumFailed(String)
    case memoryBudgetExceeded(String)
    case permissionDenied(String)
    case insufficientDiskSpace(String)
    case sourceChanged(String)
    case outputConflict(String)
    case unsupportedFilesystemCommit(String)
    case unsafeEntry(String)
    case pathCollision(String)
    case budgetExceeded(String)
    case corruptedArchive(String)
    case cancelled
    case ioError(String)
    case internalError(String)

    public var description: String {
        switch self {
        case .unsupportedFormat(let msg): return "UnsupportedFormat: \(msg)"
        case .passwordRequired: return "PasswordRequired"
        case .passwordIncorrectOrCorrupt(let msg): return "PasswordIncorrectOrCorrupt: \(msg)"
        case .checksumFailed(let msg): return "ChecksumFailed: \(msg)"
        case .memoryBudgetExceeded(let msg): return "MemoryBudgetExceeded: \(msg)"
        case .permissionDenied(let msg): return "PermissionDenied: \(msg)"
        case .insufficientDiskSpace(let msg): return "InsufficientDiskSpace: \(msg)"
        case .sourceChanged(let msg): return "SourceChanged: \(msg)"
        case .outputConflict(let msg): return "OutputConflict: \(msg)"
        case .unsupportedFilesystemCommit(let msg): return "UnsupportedFilesystemCommit: \(msg)"
        case .unsafeEntry(let msg): return "UnsafeEntry: \(msg)"
        case .pathCollision(let msg): return "PathCollision: \(msg)"
        case .budgetExceeded(let msg): return "BudgetExceeded: \(msg)"
        case .corruptedArchive(let msg): return "CorruptedArchive: \(msg)"
        case .cancelled: return "Cancelled"
        case .ioError(let msg): return "IOError: \(msg)"
        case .internalError(let msg): return "InternalError: \(msg)"
        }
    }
}
