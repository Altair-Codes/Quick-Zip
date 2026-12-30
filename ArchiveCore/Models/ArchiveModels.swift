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
}

public enum CompressionLevel: String, Sendable, CaseIterable, Codable {
    case fast
    case standard
    case high

    /// Initial P0 mapping to be empirically validated and locked.
    public func engineLevel(for format: WritableArchiveFormat) -> Int32 {
        switch format {
        case .zip:
            switch self {
            case .fast: return 1
            case .standard: return 3
            case .high: return 6
            }
        case .sevenZip:
            // Conservative LZMA2 presets keeping memory well within 256 MiB budget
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

public struct ArchiveInspection: Sendable, Codable {
    public let format: ArchiveFormat
    public let encryption: ArchiveEncryptionKind
    public let isSingleFileStream: Bool
    public let hasEncryptedEntries: Bool
    public let hasEncryptedHeaders: Bool
    public let hasLegacyNonUTF8Names: Bool
    public let isZip64: Bool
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

public enum ArchiveError: Error, Sendable, Equatable, CustomStringConvertible {
    case unsupportedFormat(String)
    case passwordRequired
    case passwordIncorrectOrCorrupt(String)
    case memoryBudgetExceeded(String)
    case corruptedArchive(String)
    case cancelled
    case ioError(String)
    case unsafeEntry(String)
    case internalError(String)

    public var description: String {
        switch self {
        case .unsupportedFormat(let msg): return "UnsupportedFormat: \(msg)"
        case .passwordRequired: return "PasswordRequired"
        case .passwordIncorrectOrCorrupt(let msg): return "PasswordIncorrectOrCorrupt: \(msg)"
        case .memoryBudgetExceeded(let msg): return "MemoryBudgetExceeded: \(msg)"
        case .corruptedArchive(let msg): return "CorruptedArchive: \(msg)"
        case .cancelled: return "Cancelled"
        case .ioError(let msg): return "IOError: \(msg)"
        case .unsafeEntry(let msg): return "UnsafeEntry: \(msg)"
        case .internalError(let msg): return "InternalError: \(msg)"
        }
    }
}
