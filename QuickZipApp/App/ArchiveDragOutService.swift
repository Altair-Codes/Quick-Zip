import AppKit
import ArchiveCore
import Foundation
import UniformTypeIdentifiers

/// Captures a complete drag-out extraction request so failures can be retried with one click
/// directly from the Dynamic Island task capsule.
struct DragOutExtractContext: Equatable, Sendable {
    let ownerWindowID: UUID
    let archiveURL: URL
    let destinationDirectory: URL
    let selectedEntryIDs: Set<UInt64>
    let selectedDirectoryPaths: Set<String>
    let stripPathPrefix: String?
    let encoding: FilenameEncoding
    let itemDisplaySummary: String
}

/// Coordinates native macOS `NSFilePromiseProvider` drag-out from `ArchiveBrowserView` to Finder
/// or any file-accepting app without blocking the main thread.
///
/// Key safety & UX guarantees:
/// - Defers extraction until the OS delivers the real drop destination URL in
///   `filePromiseProvider(_:writePromiseTo:completionHandler:)`.
/// - When multiple rows are dragged together, the first promised item performs one safe transactional
///   multi-item extraction (via `GlobalArchiveTaskCoordinator.startDragOutExtract`) into the drop
///   directory so progress appears live in `TaskStatusCapsuleView` and all items preserve atomic
///   non-overwriting auto-increment naming (`Name (2)`).
/// - On failure (permission, disk space, corrupt archive, or cancellation), records the failed
///   `DragOutExtractContext` so the Dynamic Island capsule displays a one-click **「重试」** button.
final class ArchiveDragOutPromiseDelegate: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    struct DragBatch: Sendable {
        let batchID: UUID
        let ownerWindowID: UUID
        let archiveURL: URL
        let rows: [ArchiveTableRow]
        let encoding: FilenameEncoding
        let stripPathPrefix: String?

        var selectedEntryIDs: Set<UInt64> {
            Set(rows.filter { $0.kind == .file }.map(\.id))
        }

        var selectedDirectoryPaths: Set<String> {
            Set(rows.filter { $0.kind == .directory }.map(\.relativePath))
        }

        var summaryTitle: String {
            if rows.count == 1, let only = rows.first {
                return only.displayName
            }
            return "\(rows.count) 个项目"
        }
    }

    static let shared = ArchiveDragOutPromiseDelegate()

    private let operationQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.altair.quickzip.dragout"
        q.qualityOfService = .userInitiated
        q.maxConcurrentOperationCount = 2
        return q
    }()

    private let lock = NSLock()
    private var batchesByID: [UUID: DragBatch] = [:]
    private var triggeredBatchIDs: Set<UUID> = []

    private override init() {
        super.init()
    }

    /// Builds one `NSFilePromiseProvider` per dragged row (sharing a single `DragBatch`)
    /// so Finder sees the accurate file/folder type and count during drag hover.
    func makePromiseProviders(
        ownerWindowID: UUID,
        archiveURL: URL,
        rows: [ArchiveTableRow],
        encoding: FilenameEncoding,
        stripPathPrefix: String?
    ) -> [NSFilePromiseProvider] {
        guard !rows.isEmpty else { return [] }
        let batchID = UUID()
        let batch = DragBatch(
            batchID: batchID,
            ownerWindowID: ownerWindowID,
            archiveURL: archiveURL,
            rows: rows,
            encoding: encoding,
            stripPathPrefix: stripPathPrefix
        )
        lock.lock()
        batchesByID[batchID] = batch
        // Prune stale unfulfilled drag sessions if many drags were cancelled mid-air
        if batchesByID.count > 24 {
            let keep = Set([batchID])
            batchesByID = batchesByID.filter { keep.contains($0.key) }
            triggeredBatchIDs = triggeredBatchIDs.intersection(keep)
        }
        lock.unlock()

        return rows.map { row in
            let fileType = utTypeIdentifier(for: row)
            let provider = NSFilePromiseProvider(fileType: fileType, delegate: self)
            provider.userInfo = [
                "batchID": batchID.uuidString,
                "rowName": row.displayName,
                "isDirectory": row.kind == .directory,
            ]
            return provider
        }
    }

    private func utTypeIdentifier(for row: ArchiveTableRow) -> String {
        if row.kind == .directory {
            return UTType.folder.identifier
        }
        let ext = URL(fileURLWithPath: row.displayName).pathExtension
        if !ext.isEmpty, let ut = UTType(filenameExtension: ext) {
            return ut.identifier
        }
        return UTType.data.identifier
    }

    // MARK: - NSFilePromiseProviderDelegate

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        operationQueue
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        if let info = filePromiseProvider.userInfo as? [String: Any],
           let name = info["rowName"] as? String,
           !name.isEmpty {
            return StagingWorkspace.sanitizeTopLevelName(name)
        }
        return "ExtractedItem"
    }

    func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider,
        writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        guard let info = filePromiseProvider.userInfo as? [String: Any],
              let idStr = info["batchID"] as? String,
              let batchID = UUID(uuidString: idStr) else {
            completionHandler(ArchiveError.internalError("Missing drag batch metadata"))
            return
        }

        let batch: DragBatch?
        let shouldDispatchBatch: Bool
        lock.lock()
        batch = batchesByID[batchID]
        if batch != nil && !triggeredBatchIDs.contains(batchID) {
            triggeredBatchIDs.insert(batchID)
            shouldDispatchBatch = true
        } else {
            shouldDispatchBatch = false
        }
        lock.unlock()

        guard let batch else {
            completionHandler(ArchiveError.internalError("Drag batch expired"))
            return
        }

        // Subsequent providers in the same multi-selection drag complete immediately while the
        // primary batch extraction writes all selected entries atomically into `destinationDirectory`.
        guard shouldDispatchBatch else {
            completionHandler(nil)
            return
        }

        let destinationDir = url.deletingLastPathComponent()
        let context = DragOutExtractContext(
            ownerWindowID: batch.ownerWindowID,
            archiveURL: batch.archiveURL,
            destinationDirectory: destinationDir,
            selectedEntryIDs: batch.selectedEntryIDs,
            selectedDirectoryPaths: batch.selectedDirectoryPaths,
            stripPathPrefix: batch.stripPathPrefix,
            encoding: batch.encoding,
            itemDisplaySummary: batch.summaryTitle
        )

        final class PromiseCompletionBox: @unchecked Sendable {
            private let handler: (Error?) -> Void
            init(_ handler: @escaping (Error?) -> Void) { self.handler = handler }
            func finish(_ error: Error?) { handler(error) }
        }
        let completionBox = PromiseCompletionBox(completionHandler)

        // Dispatch asynchronously on GlobalArchiveTaskCoordinator so progress renders live in
        // TaskStatusCapsuleView without blocking the main thread; complete promise once committed.
        Task { @MainActor in
            let started = GlobalArchiveTaskCoordinator.shared.startDragOutExtract(
                context: context,
                completion: { result in
                    switch result {
                    case .success:
                        completionBox.finish(nil)
                    case .failure(let error):
                        completionBox.finish(error)
                    }
                }
            )
            if !started {
                let busyError = ArchiveError.ioError("当前已有归档任务正在运行，请稍候再拖出")
                QuickZipSettingsStore.shared.showBanner("当前已有归档任务正在运行，请稍候再拖出。", isError: true)
                completionBox.finish(busyError)
            }
        }
    }
}
