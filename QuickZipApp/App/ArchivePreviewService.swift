import AppKit
import ArchiveCore
import Darwin
import Foundation
import Observation
@preconcurrency import Quartz

/// Security-hardened temporary preview extraction and native `QLPreviewPanel` coordinator.
/// - Extracts only individual regular files into a private `0700` session directory
///   (`temporaryDirectory/QuickZipPreview-<sessionUUID>/`) using `ArchiveEngine` safety guards
///   (path traversal rejection, symlink refusal, FD-confined writes, memory & size budgets).
/// - Automatically cleans up session files on QuickLook panel close, archive switch/close,
///   window close, app termination, and sweeps orphaned `QuickZipPreview-*` directories at launch.
@MainActor
@Observable
final class ArchivePreviewService {
    nonisolated static let previewDirectoryPrefix = "QuickZipPreview-"
    nonisolated static let markerFileName = ".quickzip-preview-marker"
    /// Hard preview extraction size ceiling (128 MiB) to keep Spacebar QuickLook responsive & safe.
    nonisolated static let defaultMaxPreviewBytes: UInt64 = 128 * 1024 * 1024

    enum PreviewError: Error, Equatable {
        case directoryNotPreviewable
        case encryptedArchiveRequiresPassword
        case entryTooLarge(actualBytes: UInt64, limitBytes: UInt64)
        case extractionFailed(String)

        var userMessage: String {
            switch self {
            case .directoryNotPreviewable:
                return "文件夹不支持快速预览，请双击进入查看目录内容。"
            case .encryptedArchiveRequiresPassword:
                return "此文件已加密，请输入密码后预览。"
            case let .entryTooLarge(actual, limit):
                let actualStr = ByteCountFormatter.string(fromByteCount: Int64(clamping: actual), countStyle: .file)
                let limitStr = ByteCountFormatter.string(fromByteCount: Int64(clamping: limit), countStyle: .file)
                return "文件体积（\(actualStr)）超出安全快速预览上限（\(limitStr)），请先解压后查看。"
            case let .extractionFailed(msg):
                return "无法生成预览：\(msg)"
            }
        }
    }

    struct PreviewCacheKey: Hashable, Sendable {
        let archivePath: String
        let entryID: UInt64
        let encoding: FilenameEncoding
    }

    let maxPreviewBytes: UInt64
    private let baseTemporaryDirectory: URL

    private(set) var sessionDirectoryURL: URL?
    private(set) var cachedPreviewURLs: [PreviewCacheKey: URL] = [:]
    private(set) var isExtractingPreview: Bool = false
    private(set) var activePreviewItemURL: URL?
    private(set) var activePreviewEntryID: UInt64?

    @ObservationIgnored private var extractionTask: Task<Void, Never>?

    init(
        baseTemporaryDirectory: URL = FileManager.default.temporaryDirectory,
        maxPreviewBytes: UInt64 = ArchivePreviewService.defaultMaxPreviewBytes
    ) {
        self.baseTemporaryDirectory = baseTemporaryDirectory
        self.maxPreviewBytes = maxPreviewBytes
    }

    /// Creates (if needed) an exclusive `0700` session preview directory with PID ownership marker.
    func ensureSessionDirectory() throws -> URL {
        if let existing = sessionDirectoryURL,
           FileManager.default.fileExists(atPath: existing.path) {
            return existing
        }

        try FileManager.default.createDirectory(at: baseTemporaryDirectory, withIntermediateDirectories: true)

        let dirName = Self.previewDirectoryPrefix + UUID().uuidString
        let parentFD = baseTemporaryDirectory.path.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_DIRECTORY)
        }
        guard parentFD >= 0 else {
            throw ArchiveError.ioError("Failed to open temporary preview root: \(String(cString: strerror(errno)))")
        }
        defer { Darwin.close(parentFD) }

        let mkRC = dirName.withCString { cName in
            Darwin.mkdirat(parentFD, cName, 0o700)
        }
        guard mkRC == 0 else {
            throw ArchiveError.ioError("Failed to create preview session directory: \(String(cString: strerror(errno)))")
        }

        let dirFD = dirName.withCString { cName in
            Darwin.openat(parentFD, cName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        }
        guard dirFD >= 0 else {
            _ = dirName.withCString { Darwin.unlinkat(parentFD, $0, AT_REMOVEDIR) }
            throw ArchiveError.ioError("Failed to open preview session directory: \(String(cString: strerror(errno)))")
        }
        defer { Darwin.close(dirFD) }

        let markerFD = Self.markerFileName.withCString { cName in
            Darwin.openat(dirFD, cName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        }
        if markerFD >= 0 {
            let marker = "quickzip-preview-v1\npid=\(getpid())\ntimestamp=\(Int(Date().timeIntervalSince1970))\n"
            _ = marker.withCString { cStr in
                Darwin.write(markerFD, cStr, strlen(cStr))
            }
            Darwin.close(markerFD)
        }

        let url = baseTemporaryDirectory.appendingPathComponent(dirName, isDirectory: true)
        sessionDirectoryURL = url
        return url
    }

    /// Safely extracts a single regular file from `archiveURL` into the session's `0700` preview directory.
    /// Uses `ArchiveEngine` with full path validation, symlink refusal, and a strict byte budget.
    func extractEntryForPreview(
        archiveURL: URL,
        row: ArchiveTableRow,
        encoding: FilenameEncoding,
        password: String? = nil,
        engineConfig: ArchiveEngineConfig = ArchiveEngineConfig()
    ) async throws -> URL {
        guard row.kind == .file else {
            throw PreviewError.directoryNotPreviewable
        }

        if let declaredSize = row.size, declaredSize >= 0, UInt64(declaredSize) > maxPreviewBytes {
            throw PreviewError.entryTooLarge(actualBytes: UInt64(declaredSize), limitBytes: maxPreviewBytes)
        }

        let cacheKey = PreviewCacheKey(
            archivePath: archiveURL.standardizedFileURL.path,
            entryID: row.id,
            encoding: encoding
        )
        if let cached = cachedPreviewURLs[cacheKey],
           FileManager.default.fileExists(atPath: cached.path) {
            activePreviewItemURL = cached
            activePreviewEntryID = row.id
            return cached
        }

        let sessionDir = try ensureSessionDirectory()
        // Dedicated per-entry bucket so repeated previews with identical basenames never collide
        let entryBucket = sessionDir.appendingPathComponent("entry-\(row.id)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(
            at: entryBucket,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        let previewBudget = ResourceBudget(
            maxEntries: 64,
            maxDirectoryDepth: ResourceBudget.default.maxDirectoryDepth,
            maxTotalWrittenBytes: maxPreviewBytes,
            maxDeclaredLogicalBytes: maxPreviewBytes,
            minFreeSpaceReserveBytes: 64 * 1024 * 1024
        )

        let stripPrefix: String? = row.parentDirectory.isEmpty ? nil : row.parentDirectory
        let request = ExtractRequest(
            archiveURL: archiveURL,
            destinationDirectory: entryBucket,
            selectedEntryIDs: [row.id],
            stripPathPrefix: stripPrefix,
            encoding: encoding,
            password: password,
            outputMode: .directIntoDestination,
            budget: previewBudget
        )

        isExtractingPreview = true
        defer { isExtractingPreview = false }

        do {
            let extractedURL: URL = try await Task.detached(priority: .userInitiated) {
                let archScoped = archiveURL.startAccessingSecurityScopedResource()
                defer { if archScoped { archiveURL.stopAccessingSecurityScopedResource() } }

                let engine = ArchiveEngine(config: engineConfig)
                let result = try engine.extract(request)
                guard let firstURL = result.outputURLs.first ?? Optional(result.outputURL),
                      FileManager.default.fileExists(atPath: firstURL.path) else {
                    throw ArchiveError.ioError("未找到目标预览条目")
                }

                // If archive stored nested directories despite prefix stripping, locate the extracted regular file
                if let regularFile = Self.findFirstRegularFileSync(under: firstURL) {
                    return regularFile
                }
                throw ArchiveError.ioError("目标条目不是可预览的普通文件")
            }.value

            cachedPreviewURLs[cacheKey] = extractedURL
            activePreviewItemURL = extractedURL
            activePreviewEntryID = row.id
            return extractedURL
        } catch let err as ArchiveError {
            try? FileManager.default.removeItem(at: entryBucket)
            if err == .passwordRequired {
                throw PreviewError.encryptedArchiveRequiresPassword
            }
            if case .budgetExceeded = err {
                let size = UInt64(max(0, row.size ?? Int64(maxPreviewBytes + 1)))
                throw PreviewError.entryTooLarge(actualBytes: size, limitBytes: maxPreviewBytes)
            }
            throw PreviewError.extractionFailed(L10n.userMessage(for: err))
        } catch let previewErr as PreviewError {
            try? FileManager.default.removeItem(at: entryBucket)
            throw previewErr
        } catch {
            try? FileManager.default.removeItem(at: entryBucket)
            throw PreviewError.extractionFailed(error.localizedDescription)
        }
    }

    func cancelOngoingExtraction() {
        extractionTask?.cancel()
        extractionTask = nil
        isExtractingPreview = false
    }

    /// Deterministically removes the current session preview directory and clears cache.
    func cleanupSession() {
        cancelOngoingExtraction()
        cachedPreviewURLs.removeAll()
        activePreviewItemURL = nil
        activePreviewEntryID = nil
        if let dir = sessionDirectoryURL {
            try? FileManager.default.removeItem(at: dir)
            sessionDirectoryURL = nil
        }
    }

    /// Sweeps orphaned `QuickZipPreview-*` directories left behind by prior crashed/terminated sessions.
    @discardableResult
    nonisolated static func cleanupOrphanedPreviewDirectories(
        in rootDirectory: URL = FileManager.default.temporaryDirectory,
        forceIgnorePID: Bool = false
    ) -> Int {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return 0
        }

        var removed = 0
        for child in children {
            let name = child.lastPathComponent
            guard name.hasPrefix(previewDirectoryPrefix) else { continue }

            // Refuse to follow symlinks
            var st = stat()
            guard child.path.withCString({ Darwin.lstat($0, &st) }) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR else { continue }

            let markerURL = child.appendingPathComponent(markerFileName)
            guard let markerText = try? String(contentsOf: markerURL, encoding: .utf8),
                  markerText.hasPrefix("quickzip-preview-v1\n") else {
                continue
            }

            if !forceIgnorePID, let pid = parsePID(from: markerText) {
                if pid == getpid() { continue }
                if kill(pid, 0) == 0 || errno == EPERM {
                    continue
                }
            }

            if (try? fm.removeItem(at: child)) != nil {
                removed += 1
            }
        }
        return removed
    }

    private nonisolated static func findFirstRegularFileSync(under url: URL) -> URL? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return nil
        }
        if !isDir.boolValue {
            return url
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: []
        ) else {
            return nil
        }
        for case let candidate as URL in enumerator {
            if (try? candidate.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return candidate
            }
        }
        return nil
    }

    private nonisolated static func parsePID(from marker: String) -> pid_t? {
        for line in marker.split(separator: "\n") {
            if line.hasPrefix("pid="), let val = Int32(line.dropFirst(4)) {
                return pid_t(val)
            }
        }
        return nil
    }
}

// MARK: - Native QLPreviewPanel Coordinator

final class QuickLookPreviewItem: NSObject, QLPreviewItem, @unchecked Sendable {
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(url: URL, title: String) {
        self.previewItemURL = url
        self.previewItemTitle = title
        super.init()
    }
}

/// Bridges macOS `QLPreviewPanel` lifecycle, data source, and automatic temp-file cleanup
/// when the QuickLook panel is closed or the archive session changes.
@MainActor
final class QuickLookPreviewCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookPreviewCoordinator()

    private var currentItem: QuickLookPreviewItem?
    private weak var activeOwnerService: ArchivePreviewService?
    private var panelCloseObserver: NSObjectProtocol?

    var isPanelVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    private override init() {
        super.init()
    }

    func present(url: URL, title: String, ownerService: ArchivePreviewService) {
        currentItem = QuickLookPreviewItem(url: url, title: title)
        activeOwnerService = ownerService

        guard let panel = QLPreviewPanel.shared() else { return }
        installCloseObserverIfNeeded(for: panel)
        panel.dataSource = self
        panel.delegate = self
        panel.reloadData()

        if !panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.refreshCurrentPreviewItem()
        }
    }

    func updateIfVisible(url: URL, title: String, ownerService: ArchivePreviewService) {
        guard isPanelVisible else { return }
        present(url: url, title: title, ownerService: ownerService)
    }

    func closeIfOwned(by service: ArchivePreviewService) {
        guard activeOwnerService === service else { return }
        closePanel(cleanupOwner: true)
    }

    func closePanel(cleanupOwner: Bool = true) {
        if QLPreviewPanel.sharedPreviewPanelExists() {
            let panel = QLPreviewPanel.shared()
            if panel?.isVisible == true {
                panel?.orderOut(nil)
            }
            if panel?.dataSource === self {
                panel?.dataSource = nil
            }
            if panel?.delegate === self {
                panel?.delegate = nil
            }
        }
        currentItem = nil
        if cleanupOwner {
            activeOwnerService?.cleanupSession()
        }
        activeOwnerService = nil
    }

    private func installCloseObserverIfNeeded(for panel: QLPreviewPanel) {
        guard panelCloseObserver == nil else { return }
        panelCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handlePanelClosed()
            }
        }
    }

    private func handlePanelClosed() {
        currentItem = nil
        activeOwnerService?.cleanupSession()
        activeOwnerService = nil
    }

    // MARK: - QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            currentItem == nil ? 0 : 1
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated {
            currentItem
        }
    }

    // MARK: - QLPreviewPanelDelegate

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        // Spacebar (keyCode 49) or Escape (keyCode 53) closes the QuickLook panel cleanly
        if event.keyCode == 49 || event.keyCode == 53 {
            Task { @MainActor in
                self.closePanel(cleanupOwner: true)
            }
            return true
        }
        return false
    }
}
