import Darwin
import Foundation

public enum AppLanguageMode: String, Codable, CaseIterable, Sendable {
    case system
    case zhHans
    case en

    public var displayTitle: String {
        switch self {
        case .system: return "跟随系统"
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }
}

public enum FinderIntegrationMode: String, Codable, CaseIterable, Sendable {
    /// When QuickExtensions is installed and its QuickZip linkage is enabled, QuickZip's own Finder extension
    /// yields automatically so Finder never shows duplicate archive context menus.
    case autoYieldToQuickExtensions
    /// Always show QuickZip's built-in Finder Sync menu regardless of QuickExtensions.
    case alwaysStandalone
    /// Do not display items from QuickZip's built-in Finder Sync extension.
    case disabled

    public var displayTitle: String {
        switch self {
        case .autoYieldToQuickExtensions: return "智能防重（快捷扩展联动时自动让位）"
        case .alwaysStandalone: return "始终显示快捷压缩自带右键菜单"
        case .disabled: return "关闭自带 Finder 扩展菜单"
        }
    }
}

public enum FinderScopeMode: String, Codable, CaseIterable, Sendable {
    case systemAndExternal
    case systemOnly

    public var displayTitle: String {
        switch self {
        case .systemAndExternal: return "系统磁盘 + 外接磁盘"
        case .systemOnly: return "仅系统磁盘"
        }
    }
}

public enum QuickCompressPasswordMode: String, Codable, CaseIterable, Sendable {
    case noPassword
    case promptEveryTime
    case useDefaultKeychainPassword

    public var displayTitle: String {
        switch self {
        case .noPassword: return "不加密（直接静默压缩）"
        case .promptEveryTime: return "每次右键压缩时询问密码"
        case .useDefaultKeychainPassword: return "使用钥匙串中保存的默认密码"
        }
    }
}

public enum SplitSizePreset: String, Codable, CaseIterable, Sendable {
    case none
    case mb10
    case mb50
    case mb100
    case mb500
    case gb1
    case gb4
    case custom

    public var displayTitle: String {
        switch self {
        case .none: return "不分卷"
        case .mb10: return "10 MB"
        case .mb50: return "50 MB"
        case .mb100: return "100 MB"
        case .mb500: return "500 MB"
        case .gb1: return "1 GB"
        case .gb4: return "4 GB (FAT32)"
        case .custom: return "自定义…"
        }
    }

    public func byteLimit(customMB: Int) -> UInt64? {
        let mb: UInt64 = 1024 * 1024
        switch self {
        case .none: return nil
        case .mb10: return 10 * mb
        case .mb50: return 50 * mb
        case .mb100: return 100 * mb
        case .mb500: return 500 * mb
        case .gb1: return 1024 * mb
        case .gb4: return 4000 * mb
        case .custom:
            let clamped = max(1, min(customMB, 65_536))
            return UInt64(clamped) * mb
        }
    }
}

public struct FinderMenuActionConfig: Codable, Equatable, Sendable {
    public var compressHere: Bool
    public var compressToFolder: Bool
    public var compressCustom: Bool
    public var extractHere: Bool
    public var extractToSubfolder: Bool
    public var extractToFolder: Bool
    public var browseArchive: Bool

    public init(
        compressHere: Bool = true,
        compressToFolder: Bool = true,
        compressCustom: Bool = true,
        extractHere: Bool = true,
        extractToSubfolder: Bool = true,
        extractToFolder: Bool = true,
        browseArchive: Bool = true
    ) {
        self.compressHere = compressHere
        self.compressToFolder = compressToFolder
        self.compressCustom = compressCustom
        self.extractHere = extractHere
        self.extractToSubfolder = extractToSubfolder
        self.extractToFolder = extractToFolder
        self.browseArchive = browseArchive
    }
}

public struct QuickZipPreferences: Codable, Equatable, Sendable {
    public static let currentSchemaVersion: UInt32 = 1

    public var schemaVersion: UInt32

    // General & Background
    public var showInDock: Bool
    public var showMenuBarIcon: Bool
    public var launchAtLogin: Bool
    public var language: AppLanguageMode

    // Finder & QuickExtensions Integration
    public var finderMode: FinderIntegrationMode
    public var finderScopeMode: FinderScopeMode
    public var groupContextMenuInSubmenu: Bool
    public var menuActions: FinderMenuActionConfig

    // Compression Defaults
    public var defaultFormatRaw: String        // "zip" | "7z" | "tar.gz"
    public var defaultLevelRaw: String         // "fast" | "standard" | "high"
    public var defaultIgnoreMacOSMetadata: Bool
    public var defaultEnablePassword: Bool
    public var defaultEncryptionRaw: String    // "aes256" | "zipCrypto"
    public var quickCompressPasswordMode: QuickCompressPasswordMode
    public var defaultSplitPreset: SplitSizePreset
    public var customSplitSizeMB: Int

    // Extraction & Safety
    public var smartAntiNesting: Bool
    public var revealInFinderAfterComplete: Bool
    public var moveArchiveToTrashAfterExtract: Bool
    public var playCompletionSound: Bool
    public var decoderMemoryLimitMiB: Int
    public var maxExpandedSizeGiB: Int

    public init(
        schemaVersion: UInt32 = QuickZipPreferences.currentSchemaVersion,
        showInDock: Bool = false,
        showMenuBarIcon: Bool = true,
        launchAtLogin: Bool = false,
        language: AppLanguageMode = .system,
        finderMode: FinderIntegrationMode = .autoYieldToQuickExtensions,
        finderScopeMode: FinderScopeMode = .systemAndExternal,
        groupContextMenuInSubmenu: Bool = true,
        menuActions: FinderMenuActionConfig = FinderMenuActionConfig(),
        defaultFormatRaw: String = "zip",
        defaultLevelRaw: String = "standard",
        defaultIgnoreMacOSMetadata: Bool = true,
        defaultEnablePassword: Bool = false,
        defaultEncryptionRaw: String = "aes256",
        quickCompressPasswordMode: QuickCompressPasswordMode = .noPassword,
        defaultSplitPreset: SplitSizePreset = .none,
        customSplitSizeMB: Int = 100,
        smartAntiNesting: Bool = true,
        revealInFinderAfterComplete: Bool = true,
        moveArchiveToTrashAfterExtract: Bool = false,
        playCompletionSound: Bool = true,
        decoderMemoryLimitMiB: Int = 256,
        maxExpandedSizeGiB: Int = 32
    ) {
        self.schemaVersion = schemaVersion
        self.showInDock = showInDock
        self.showMenuBarIcon = showMenuBarIcon
        self.launchAtLogin = launchAtLogin
        self.language = language
        self.finderMode = finderMode
        self.finderScopeMode = finderScopeMode
        self.groupContextMenuInSubmenu = groupContextMenuInSubmenu
        self.menuActions = menuActions
        self.defaultFormatRaw = defaultFormatRaw
        self.defaultLevelRaw = defaultLevelRaw
        self.defaultIgnoreMacOSMetadata = defaultIgnoreMacOSMetadata
        self.defaultEnablePassword = defaultEnablePassword
        self.defaultEncryptionRaw = defaultEncryptionRaw
        self.quickCompressPasswordMode = quickCompressPasswordMode
        self.defaultSplitPreset = defaultSplitPreset
        self.customSplitSizeMB = customSplitSizeMB
        self.smartAntiNesting = smartAntiNesting
        self.revealInFinderAfterComplete = revealInFinderAfterComplete
        self.moveArchiveToTrashAfterExtract = moveArchiveToTrashAfterExtract
        self.playCompletionSound = playCompletionSound
        self.decoderMemoryLimitMiB = decoderMemoryLimitMiB
        self.maxExpandedSizeGiB = maxExpandedSizeGiB
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = QuickZipPreferences()
        self.schemaVersion = try c.decodeIfPresent(UInt32.self, forKey: .schemaVersion) ?? d.schemaVersion
        self.showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? d.showInDock
        self.showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? d.showMenuBarIcon
        self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? d.launchAtLogin
        self.language = try c.decodeIfPresent(AppLanguageMode.self, forKey: .language) ?? d.language
        self.finderMode = try c.decodeIfPresent(FinderIntegrationMode.self, forKey: .finderMode) ?? d.finderMode
        self.finderScopeMode = try c.decodeIfPresent(FinderScopeMode.self, forKey: .finderScopeMode) ?? d.finderScopeMode
        self.groupContextMenuInSubmenu = try c.decodeIfPresent(Bool.self, forKey: .groupContextMenuInSubmenu) ?? d.groupContextMenuInSubmenu
        self.menuActions = try c.decodeIfPresent(FinderMenuActionConfig.self, forKey: .menuActions) ?? d.menuActions
        self.defaultFormatRaw = try c.decodeIfPresent(String.self, forKey: .defaultFormatRaw) ?? d.defaultFormatRaw
        self.defaultLevelRaw = try c.decodeIfPresent(String.self, forKey: .defaultLevelRaw) ?? d.defaultLevelRaw
        self.defaultIgnoreMacOSMetadata = try c.decodeIfPresent(Bool.self, forKey: .defaultIgnoreMacOSMetadata) ?? d.defaultIgnoreMacOSMetadata
        self.defaultEnablePassword = try c.decodeIfPresent(Bool.self, forKey: .defaultEnablePassword) ?? d.defaultEnablePassword
        self.defaultEncryptionRaw = try c.decodeIfPresent(String.self, forKey: .defaultEncryptionRaw) ?? d.defaultEncryptionRaw
        self.quickCompressPasswordMode = try c.decodeIfPresent(QuickCompressPasswordMode.self, forKey: .quickCompressPasswordMode) ?? d.quickCompressPasswordMode
        self.defaultSplitPreset = try c.decodeIfPresent(SplitSizePreset.self, forKey: .defaultSplitPreset) ?? d.defaultSplitPreset
        self.customSplitSizeMB = try c.decodeIfPresent(Int.self, forKey: .customSplitSizeMB) ?? d.customSplitSizeMB
        self.smartAntiNesting = try c.decodeIfPresent(Bool.self, forKey: .smartAntiNesting) ?? d.smartAntiNesting
        self.revealInFinderAfterComplete = try c.decodeIfPresent(Bool.self, forKey: .revealInFinderAfterComplete) ?? d.revealInFinderAfterComplete
        self.moveArchiveToTrashAfterExtract = try c.decodeIfPresent(Bool.self, forKey: .moveArchiveToTrashAfterExtract) ?? d.moveArchiveToTrashAfterExtract
        self.playCompletionSound = try c.decodeIfPresent(Bool.self, forKey: .playCompletionSound) ?? d.playCompletionSound
        self.decoderMemoryLimitMiB = try c.decodeIfPresent(Int.self, forKey: .decoderMemoryLimitMiB) ?? d.decoderMemoryLimitMiB
        self.maxExpandedSizeGiB = try c.decodeIfPresent(Int.self, forKey: .maxExpandedSizeGiB) ?? d.maxExpandedSizeGiB
    }
}

public struct QuickExtensionsLinkageStatus: Equatable, Sendable {
    public let isInstalled: Bool
    public let appPath: String?
    public let isLinkageEnabledInQuickExtensions: Bool

    public init(isInstalled: Bool, appPath: String?, isLinkageEnabledInQuickExtensions: Bool) {
        self.isInstalled = isInstalled
        self.appPath = appPath
        self.isLinkageEnabledInQuickExtensions = isLinkageEnabledInQuickExtensions
    }
}

public struct RecentArchiveActivity: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let kind: String // "create" | "extract"
    public let title: String
    public let outputPath: String
    public let inputBytes: UInt64
    public let outputBytes: UInt64
    public let splitPartCount: Int
    public let isEncrypted: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: String,
        title: String,
        outputPath: String,
        inputBytes: UInt64,
        outputBytes: UInt64,
        splitPartCount: Int = 1,
        isEncrypted: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.title = title
        self.outputPath = outputPath
        self.inputBytes = inputBytes
        self.outputBytes = outputBytes
        self.splitPartCount = splitPartCount
        self.isEncrypted = isEncrypted
    }
}

/// Shared configuration and handoff container under `~/Library/Application Support/QuickZip/`,
/// accessible by both the unsandboxed `QuickZip.app` and the sandboxed `QuickZipFinder.appex`.
public final class QuickZipSharedStore: @unchecked Sendable {
    private let overrideRootURL: URL?

    public init(overrideRootURL: URL? = nil) {
        self.overrideRootURL = overrideRootURL
    }

    public static func realUserHomeURL() -> URL {
        if let pw = Darwin.getpwuid(Darwin.getuid()), let cDir = pw.pointee.pw_dir {
            let path = String(cString: cDir)
            if !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    public func containerDirectory() throws -> URL {
        let root = overrideRootURL ?? Self.realUserHomeURL()
            .appendingPathComponent("Library/Application Support/QuickZip", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    public func settingsFileURL() throws -> URL {
        try containerDirectory().appendingPathComponent("settings.json", isDirectory: false)
    }

    public func recentHistoryFileURL() throws -> URL {
        try containerDirectory().appendingPathComponent("recent_history.json", isDirectory: false)
    }

    public func requestsDirectoryURL() throws -> URL {
        let dir = try containerDirectory().appendingPathComponent("requests", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public func claimedDirectoryURL() throws -> URL {
        let dir = try containerDirectory().appendingPathComponent("claimed", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public func settingsModificationDate() -> Date? {
        guard let url = try? settingsFileURL(),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return attrs[.modificationDate] as? Date
    }

    public func readPreferences() -> QuickZipPreferences {
        guard let url = try? settingsFileURL(),
              let data = try? Data(contentsOf: url),
              let prefs = try? JSONDecoder().decode(QuickZipPreferences.self, from: data) else {
            return QuickZipPreferences()
        }
        return prefs
    }

    public func writePreferencesAtomically(_ prefs: QuickZipPreferences) throws {
        let url = try settingsFileURL()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(prefs)
        try atomicReplace(data: data, destination: url)
    }

    public func readRecentHistory() -> [RecentArchiveActivity] {
        guard let url = try? recentHistoryFileURL(),
              let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([RecentArchiveActivity].self, from: data) else {
            return []
        }
        return items
    }

    public func appendRecentActivity(_ item: RecentArchiveActivity, maxCount: Int = 12) {
        guard let url = try? recentHistoryFileURL() else { return }
        var list = readRecentHistory()
        list.removeAll { $0.outputPath == item.outputPath && $0.kind == item.kind }
        list.insert(item, at: 0)
        if list.count > maxCount {
            list = Array(list.prefix(maxCount))
        }
        if let data = try? JSONEncoder().encode(list) {
            try? atomicReplace(data: data, destination: url)
        }
    }

    public func clearRecentHistory() {
        guard let url = try? recentHistoryFileURL() else { return }
        if let data = try? JSONEncoder().encode([RecentArchiveActivity]()) {
            try? atomicReplace(data: data, destination: url)
        }
    }

    /// Reads QuickExtensions' shared settings (read-only) to determine whether QuickExtensions is
    /// currently managing the Finder right-click QuickZip actions (for zero-duplicate auto-yield).
    public func isQuickZipLinkageEnabledInQuickExtensions() -> Bool {
        let home = Self.realUserHomeURL()
        let settingsURL = home.appendingPathComponent("Library/Application Support/QuickExtensions/settings.json")
        guard let data = try? Data(contentsOf: settingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let toolbox = json["toolbox"] as? [String: Any],
              let items = toolbox["items"] as? [[String: Any]] else {
            return false
        }
        for item in items {
            if let kind = item["kind"] as? String, kind == "quickZipArchive" {
                return (item["enabled"] as? Bool) ?? false
            }
        }
        return false
    }

    public func atomicReplace(data: Data, destination: URL) throws {
        let dir = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
        try data.write(to: tmp, options: [.atomic])
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: tmp, backupItemName: nil, options: [])
    }
}
