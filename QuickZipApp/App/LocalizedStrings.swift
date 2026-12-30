import ArchiveCore
import Foundation

enum L10n {
    static func text(_ key: String) -> String {
        NSLocalizedString(key, bundle: .main, comment: "")
    }

    static func format(_ key: String, _ args: CVarArg...) -> String {
        let template = text(key)
        return String(format: template, locale: Locale.current, arguments: args)
    }

    static func userMessage(for error: Error) -> String {
        if let archiveErr = error as? ArchiveError {
            switch archiveErr {
            case .passwordRequired:
                return text("password_sheet.title")
            case .passwordIncorrectOrCorrupt:
                return text("error.password_incorrect_or_corrupt")
            case .memoryBudgetExceeded:
                return text("error.memory_budget_exceeded")
            case .unsupportedFormat:
                return text("error.unsupported_format")
            case .permissionDenied:
                return text("error.permission_denied")
            case .insufficientDiskSpace:
                return text("error.insufficient_space")
            case .sourceChanged:
                return text("error.source_changed")
            case .unsafeEntry:
                return text("error.unsafe_entry")
            case .pathCollision:
                return text("error.path_collision")
            case .checksumFailed, .corruptedArchive:
                return text("error.corrupted_or_checksum")
            case .unsupportedFilesystemCommit:
                return text("error.unsupported_fs_commit")
            case .cancelled:
                return text("task.cancelled")
            case .outputConflict(let msg), .budgetExceeded(let msg), .ioError(let msg), .internalError(let msg):
                return msg.isEmpty ? text("task.failed") : msg
            }
        }
        return error.localizedDescription
    }

    static func encodingDisplayName(_ encoding: FilenameEncoding) -> String {
        switch encoding {
        case .auto: return text("encoding.auto")
        case .gbk: return text("encoding.gbk")
        case .cp437: return text("encoding.cp437")
        case .shiftJIS: return text("encoding.shift_jis")
        }
    }

    static func compressionLevelName(_ level: CompressionLevel) -> String {
        switch level {
        case .fast: return text("level.fast")
        case .standard: return text("level.standard")
        case .high: return text("level.high")
        }
    }

    static func compressionLevelHelp(_ level: CompressionLevel) -> String {
        switch level {
        case .fast: return text("level.fast.help")
        case .standard: return text("level.standard.help")
        case .high: return text("level.high.help")
        }
    }
}
