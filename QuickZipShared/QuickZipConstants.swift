import Foundation

public enum QuickZipConstants {
    public static let hostBundleIdentifier = "com.altair.quickzip"
    public static let finderExtensionBundleIdentifier = "com.altair.quickzip.finder"
    public static let quickExtensionsBundleIdentifier = "com.altair.quickextensions"
    public static let quickZipReleasesURL = "https://github.com/Altair-Codes/Quick-Zip/releases"
    public static let quickExtensionsReleasesURL = "https://github.com/Altair-Codes/Quick-Extensions/releases"

    public static let urlScheme = "quickzip"
    public static let handoffHost = "handoff"
    public static let actionHost = "action"

    public static let configUpdatedNotification = Notification.Name("com.altair.quickzip.configUpdated")
    public static let handoffRequestedNotification = Notification.Name("com.altair.quickzip.handoffRequested")
    public static let quickExtensionsConfigUpdatedNotification = Notification.Name("com.altair.quickextensions.configUpdated")

    public static let requestMaxAgeMs: UInt64 = 30_000

    public static let archiveSingleExtensions: Set<String> = [
        "zip", "7z", "rar", "tar", "tgz", "txz", "tbz2", "tbz", "gz", "xz", "bz2"
    ]

    public static let compoundArchiveSuffixes: [String] = [
        ".tar.gz", ".tar.xz", ".tar.bz2"
    ]

    /// Returns `true` if the path looks like a supported archive or a `.001`..`.999` split archive volume.
    public static func isArchiveURL(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return false
        }
        let lower = url.lastPathComponent.lowercased()
        if compoundArchiveSuffixes.contains(where: { lower.hasSuffix($0) && lower.count > $0.count }) {
            return true
        }
        // Check `.001`..`.999` split volume wrapping a known archive suffix
        if lower.count > 4 {
            let suffixStart = lower.index(lower.endIndex, offsetBy: -4)
            let tail = lower[suffixStart...]
            if tail.first == "." {
                let digits = tail.dropFirst()
                if digits.count == 3, digits.allSatisfy({ $0.isASCII && $0.isNumber }), digits != "000" {
                    let inner = String(lower[..<suffixStart])
                    if compoundArchiveSuffixes.contains(where: { inner.hasSuffix($0) && inner.count > $0.count }) {
                        return true
                    }
                    let innerExt = URL(fileURLWithPath: inner).pathExtension.lowercased()
                    if !innerExt.isEmpty && archiveSingleExtensions.contains(innerExt) {
                        return true
                    }
                }
            }
        }
        let ext = url.pathExtension.lowercased()
        return !ext.isEmpty && archiveSingleExtensions.contains(ext)
    }
}
