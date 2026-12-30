import ArchiveCore
import Foundation

/// Persists user-confirmed destination folders via App Sandbox security-scoped bookmarks
/// in `UserDefaults`, refreshing stale bookmarks and running orphaned staging cleanup safely.
@MainActor
final class SecurityScopedBookmarkStore {
    static let shared = SecurityScopedBookmarkStore()

    private let defaults = UserDefaults.standard
    private let lastDestinationKey = "com.altair.quickzip.lastDestinationBookmark"
    private let recentCleanupBookmarksKey = "com.altair.quickzip.recentCleanupBookmarks"

    private init() {}

    func saveConfirmedDestination(_ url: URL) {
        let dirURL = url.standardizedFileURL
        guard let data = try? dirURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else {
            return
        }
        defaults.set(data, forKey: lastDestinationKey)

        // Keep up to 5 recent confirmed folders for crash-orphaned staging cleanup on next launch
        var list = (defaults.array(forKey: recentCleanupBookmarksKey) as? [Data]) ?? []
        list.removeAll { $0 == data }
        list.insert(data, at: 0)
        if list.count > 5 {
            list = Array(list.prefix(5))
        }
        defaults.set(list, forKey: recentCleanupBookmarksKey)
    }

    /// Resolves the last confirmed destination folder, returning `nil` if missing or invalid.
    /// Caller MUST NOT hold the security scope permanently; acquire only around file operations.
    func resolveLastDestination() -> URL? {
        guard let data = defaults.data(forKey: lastDestinationKey) else {
            return nil
        }
        var isStale = false
        guard let url = try? URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            defaults.removeObject(forKey: lastDestinationKey)
            return nil
        }

        // Verify directory still exists while briefly scoped
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            defaults.removeObject(forKey: lastDestinationKey)
            return nil
        }

        if isStale {
            saveConfirmedDestination(url)
        }
        return url
    }

    /// Runs lightweight orphan staging cleanup across recently confirmed output directories.
    func cleanupOrphanedStagingOnStartup() {
        let bookmarks = (defaults.array(forKey: recentCleanupBookmarksKey) as? [Data]) ?? []
        guard !bookmarks.isEmpty else { return }

        DispatchQueue.global(qos: .utility).async {
            for data in bookmarks {
                var isStale = false
                guard let url = try? URL(
                    resolvingBookmarkData: data,
                    options: [.withSecurityScope],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ) else {
                    continue
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                StagingCleaner.cleanupOrphanedStaging(in: url)
            }
        }
    }
}
