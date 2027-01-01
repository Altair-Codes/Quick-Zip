import AppKit
import ArchiveCore
import Foundation
import Observation

enum ArchiveTaskKind: Equatable, Sendable {
    case extract
    case dragOutExtract
    case create
}

struct TaskCapsuleState: Equatable, Identifiable {
    let id: UUID
    let ownerWindowID: UUID
    let kind: ArchiveTaskKind
    var phase: TaskPhase
    var processedBytes: UInt64
    var totalBytes: UInt64?
    var processedItems: Int
    var totalItems: Int?
    var outputURL: URL?
    var outputFileSize: UInt64?
    var inputBytesRead: UInt64?
    var splitPartCount: Int = 1
    var isEncrypted: Bool = false
    var errorMessage: String?
    /// Non-nil when a drag-out extraction fails or is cancelled and can be retried with one click.
    var retryableDragOutContext: DragOutExtractContext? = nil

    var isRunning: Bool {
        switch phase {
        case .preparing, .waitingForPassword, .running, .cancelling, .finalizing:
            return true
        case .succeeded, .cancelled, .failed:
            return false
        }
    }

    var canRetry: Bool {
        retryableDragOutContext != nil && (phase == .failed || phase == .cancelled)
    }

    var fractionCompleted: Double? {
        guard let total = totalBytes, total > 0 else { return nil }
        return min(1.0, max(0.0, Double(processedBytes) / Double(total)))
    }

    var compressionSummaryText: String? {
        guard kind == .create, phase == .succeeded,
              let inBytes = inputBytesRead, let outBytes = outputFileSize, inBytes > 0 else {
            return nil
        }
        let inStr = ByteCountFormatter.string(fromByteCount: Int64(inBytes), countStyle: .file)
        let outStr = ByteCountFormatter.string(fromByteCount: Int64(outBytes), countStyle: .file)
        let savedPct = Int(((Double(inBytes) - Double(outBytes)) / Double(inBytes)) * 100.0)
        var parts = ["\(inStr) → \(outStr)"]
        if savedPct > 0 {
            parts.append("节省 \(savedPct)%")
        }
        if splitPartCount > 1 {
            parts.append("\(splitPartCount) 分卷")
        }
        if isEncrypted {
            parts.append("已加密")
        }
        return parts.joined(separator: " · ")
    }
}

struct PendingPasswordChallenge: Equatable, Identifiable {
    enum Purpose: Equatable {
        case extract(
            destinationDirectory: URL,
            selectedEntryIDs: Set<UInt64>?,
            selectedDirectoryPaths: Set<String>?,
            stripPathPrefix: String?,
            outputMode: ExtractOutputMode,
            isBackgroundSilent: Bool,
            dragOutContext: DragOutExtractContext?
        )
        case preview(row: ArchiveTableRow)
    }

    let id = UUID()
    let ownerWindowID: UUID
    let archiveURL: URL
    let encoding: FilenameEncoding
    let purpose: Purpose
    var errorMessage: String?
}

/// Coarse-grained busy indicator that ONLY flips on task start and completion (2 times per task),
/// preventing 5 Hz progress updates from invalidating MainWindowView or Table.
@MainActor
@Observable
final class EngineBusyState {
    var isBusy: Bool = false
    var ownerWindowID: UUID? = nil

    func isBusyForOtherWindow(_ windowID: UUID) -> Bool {
        isBusy && ownerWindowID != windowID
    }
}

@MainActor
@Observable
final class GlobalArchiveTaskCoordinator {
    static let shared = GlobalArchiveTaskCoordinator()

    /// Dedicated pseudo-window ID for silent Finder / QuickExtensions background tasks.
    static let backgroundTaskOwnerID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    @ObservationIgnored let busyState = EngineBusyState()

    private(set) var activeTask: TaskCapsuleState?
    private(set) var completedByWindow: [UUID: TaskCapsuleState] = [:]
    private(set) var lastFailedDragOutByWindow: [UUID: DragOutExtractContext] = [:]
    var pendingPasswordChallenge: PendingPasswordChallenge?

    @ObservationIgnored private var activeCancellationToken: CancellationToken?
    @ObservationIgnored private var pendingWindowCloseHandlers: [UUID: () -> Void] = [:]
    @ObservationIgnored private var pausedVisualWindowIDs: Set<UUID> = []
    @ObservationIgnored private var pendingPreviewHandlers: [UUID: (String?) -> Void] = [:]
    @ObservationIgnored private var activeDragOutCompletions: [UUID: @Sendable (Result<ExtractResult, Error>) -> Void] = [:]

    @ObservationIgnored private lazy var engineQueue = DispatchQueue(label: "com.altair.quickzip.engine", qos: .utility)

    private init() {}

    var isEngineBusy: Bool {
        busyState.isBusy
    }

    func isBusyForOtherWindow(_ windowID: UUID) -> Bool {
        busyState.isBusyForOtherWindow(windowID)
    }

    func isWindowOwningActiveTask(_ windowID: UUID) -> Bool {
        busyState.isBusy && busyState.ownerWindowID == windowID
    }

    func capsuleState(for windowID: UUID) -> TaskCapsuleState? {
        if let active = activeTask,
           active.ownerWindowID == windowID || active.ownerWindowID == Self.backgroundTaskOwnerID {
            return active
        }
        return completedByWindow[windowID] ?? completedByWindow[Self.backgroundTaskOwnerID]
    }

    func dismissCompletedCapsule(for windowID: UUID) {
        completedByWindow.removeValue(forKey: windowID)
        completedByWindow.removeValue(forKey: Self.backgroundTaskOwnerID)
        lastFailedDragOutByWindow.removeValue(forKey: windowID)
    }

    func setVisualUpdatesPaused(_ paused: Bool, for windowID: UUID) {
        if paused {
            pausedVisualWindowIDs.insert(windowID)
        } else {
            pausedVisualWindowIDs.remove(windowID)
        }
    }

    func windowDidClose(_ windowID: UUID) {
        pausedVisualWindowIDs.remove(windowID)
        completedByWindow.removeValue(forKey: windowID)
        lastFailedDragOutByWindow.removeValue(forKey: windowID)
        pendingWindowCloseHandlers.removeValue(forKey: windowID)
        if let challenge = pendingPasswordChallenge, challenge.ownerWindowID == windowID {
            pendingPasswordChallenge = nil
            pendingPreviewHandlers.removeValue(forKey: challenge.id)?(nil)
        }
        if isWindowOwningActiveTask(windowID) {
            cancelActiveTask()
        }
    }

    func cancelTaskAndNotifyOnFinish(ownerWindowID: UUID, onCleanedUp: @escaping () -> Void) {
        guard isWindowOwningActiveTask(ownerWindowID) else {
            onCleanedUp()
            return
        }
        pendingWindowCloseHandlers[ownerWindowID] = onCleanedUp
        cancelActiveTask()
    }

    func cancelActiveTask() {
        guard var current = activeTask, current.isRunning else { return }
        if current.phase == .finalizing {
            return
        }
        activeCancellationToken?.cancel()
        current.phase = .cancelling
        activeTask = current
    }

    /// Requests the archive password using the existing window `PasswordSheet` for QuickLook preview.
    func requestPasswordForPreview(
        ownerWindowID: UUID,
        archiveURL: URL,
        row: ArchiveTableRow,
        encoding: FilenameEncoding,
        errorMessage: String? = nil,
        onResolution: @escaping (String?) -> Void
    ) {
        if let previous = pendingPasswordChallenge, previous.ownerWindowID == ownerWindowID {
            pendingPreviewHandlers.removeValue(forKey: previous.id)?(nil)
        }
        let challenge = PendingPasswordChallenge(
            ownerWindowID: ownerWindowID,
            archiveURL: archiveURL,
            encoding: encoding,
            purpose: .preview(row: row),
            errorMessage: errorMessage
        )
        pendingPreviewHandlers[challenge.id] = onResolution
        pendingPasswordChallenge = challenge
    }

    // MARK: - Start Drag-Out Extract & Retry

    /// Executes an asynchronous drag-out extraction via `ArchiveEngine` with live progress in the
    /// Dynamic Island task capsule and records failed context for one-click retry.
    @discardableResult
    func startDragOutExtract(
        context: DragOutExtractContext,
        password: String? = nil,
        completion: (@Sendable (Result<ExtractResult, Error>) -> Void)? = nil
    ) -> Bool {
        let entryIDs: Set<UInt64>? = context.selectedEntryIDs.isEmpty ? nil : context.selectedEntryIDs
        let dirPaths: Set<String>? = context.selectedDirectoryPaths.isEmpty ? nil : context.selectedDirectoryPaths
        return startExtractInternal(
            ownerWindowID: context.ownerWindowID,
            taskKind: .dragOutExtract,
            archiveURL: context.archiveURL,
            destinationDirectory: context.destinationDirectory,
            selectedEntryIDs: entryIDs,
            selectedDirectoryPaths: dirPaths,
            stripPathPrefix: context.stripPathPrefix,
            encoding: context.encoding,
            password: password,
            outputMode: .directIntoDestination,
            isBackgroundSilent: false,
            dragOutContext: context,
            completion: completion
        )
    }

    /// Retries the most recent failed or cancelled drag-out extraction for `windowID`.
    @discardableResult
    func retryLastFailedDragOut(for windowID: UUID, completion: (@Sendable (Result<ExtractResult, Error>) -> Void)? = nil) -> Bool {
        guard let context = completedByWindow[windowID]?.retryableDragOutContext ?? lastFailedDragOutByWindow[windowID] else {
            return false
        }
        return startDragOutExtract(context: context, password: nil, completion: completion)
    }

    // MARK: - Start Extract

    @discardableResult
    func startExtract(
        ownerWindowID: UUID,
        archiveURL: URL,
        destinationDirectory: URL,
        selectedEntryIDs: Set<UInt64>?,
        selectedDirectoryPaths: Set<String>? = nil,
        stripPathPrefix: String? = nil,
        encoding: FilenameEncoding,
        password: String? = nil,
        outputMode: ExtractOutputMode = .intoSubfolder,
        isBackgroundSilent: Bool = false
    ) -> Bool {
        startExtractInternal(
            ownerWindowID: ownerWindowID,
            taskKind: .extract,
            archiveURL: archiveURL,
            destinationDirectory: destinationDirectory,
            selectedEntryIDs: selectedEntryIDs,
            selectedDirectoryPaths: selectedDirectoryPaths,
            stripPathPrefix: stripPathPrefix,
            encoding: encoding,
            password: password,
            outputMode: outputMode,
            isBackgroundSilent: isBackgroundSilent,
            dragOutContext: nil,
            completion: nil
        )
    }

    private func startExtractInternal(
        ownerWindowID: UUID,
        taskKind: ArchiveTaskKind,
        archiveURL: URL,
        destinationDirectory: URL,
        selectedEntryIDs: Set<UInt64>?,
        selectedDirectoryPaths: Set<String>?,
        stripPathPrefix: String?,
        encoding: FilenameEncoding,
        password: String?,
        outputMode: ExtractOutputMode,
        isBackgroundSilent: Bool,
        dragOutContext: DragOutExtractContext?,
        completion: (@Sendable (Result<ExtractResult, Error>) -> Void)?
    ) -> Bool {
        guard !isEngineBusy else { return false }

        let settings = QuickZipSettingsStore.shared
        let engineConfig = settings.engineConfig
        let budget = settings.resourceBudget
        let revealAfter = settings.preferences.revealInFinderAfterComplete
        let trashAfter = taskKind == .extract
            && settings.preferences.moveArchiveToTrashAfterExtract
            && (selectedEntryIDs == nil)
            && (selectedDirectoryPaths == nil)
        let playSound = settings.preferences.playCompletionSound

        let taskID = UUID()
        let token = CancellationToken()
        activeCancellationToken = token
        completedByWindow.removeValue(forKey: ownerWindowID)
        if taskKind == .dragOutExtract {
            lastFailedDragOutByWindow.removeValue(forKey: ownerWindowID)
        }
        if let completion {
            activeDragOutCompletions[taskID] = completion
        }
        if let existingChallenge = pendingPasswordChallenge, existingChallenge.ownerWindowID == ownerWindowID {
            pendingPasswordChallenge = nil
            pendingPreviewHandlers.removeValue(forKey: existingChallenge.id)?(nil)
        }

        let initial = TaskCapsuleState(
            id: taskID,
            ownerWindowID: ownerWindowID,
            kind: taskKind,
            phase: .preparing,
            processedBytes: 0,
            totalBytes: nil,
            processedItems: 0,
            totalItems: nil
        )
        busyState.isBusy = true
        busyState.ownerWindowID = ownerWindowID
        activeTask = initial

        let request = ExtractRequest(
            taskID: taskID,
            archiveURL: archiveURL,
            destinationDirectory: destinationDirectory,
            selectedEntryIDs: selectedEntryIDs,
            selectedDirectoryPaths: selectedDirectoryPaths,
            stripPathPrefix: stripPathPrefix,
            encoding: encoding,
            password: password,
            outputMode: outputMode,
            budget: budget
        )

        let archiveFileSize: UInt64 = ((try? FileManager.default.attributesOfItem(atPath: archiveURL.path)[.size] as? NSNumber)?.uint64Value) ?? 0
        let coordinator = self

        engineQueue.async {
            let archScoped = archiveURL.startAccessingSecurityScopedResource()
            let destScoped = destinationDirectory.startAccessingSecurityScopedResource()
            defer {
                if destScoped { destinationDirectory.stopAccessingSecurityScopedResource() }
                if archScoped { archiveURL.stopAccessingSecurityScopedResource() }
            }

            let engine = ArchiveEngine(config: engineConfig)
            do {
                let result = try engine.extract(request, cancellation: token) { progress in
                    Task { @MainActor in
                        coordinator.applyProgress(progress, ownerWindowID: ownerWindowID)
                    }
                }
                if trashAfter {
                    try? FileManager.default.trashItem(at: archiveURL, resultingItemURL: nil)
                }
                Task { @MainActor in
                    coordinator.lastFailedDragOutByWindow.removeValue(forKey: ownerWindowID)
                    coordinator.finishTask(
                        taskID: taskID,
                        ownerWindowID: ownerWindowID,
                        kind: taskKind,
                        phase: .succeeded,
                        outputURL: result.outputURL,
                        outputFileSize: result.totalBytesWritten,
                        inputBytesRead: archiveFileSize,
                        splitPartCount: 1,
                        isEncrypted: !(password?.isEmpty ?? true),
                        errorMessage: nil,
                        retryableDragOutContext: nil
                    )
                    coordinator.deliverDragOutCompletion(taskID: taskID, result: .success(result))
                    settings.recordRecentActivity(RecentArchiveActivity(
                        kind: "extract",
                        title: result.outputURL.lastPathComponent,
                        outputPath: result.outputURL.path,
                        inputBytes: archiveFileSize,
                        outputBytes: result.totalBytesWritten,
                        isEncrypted: !(password?.isEmpty ?? true)
                    ))
                    if isBackgroundSilent {
                        if playSound { NSSound(named: "Glass")?.play() }
                        if revealAfter {
                            NSWorkspace.shared.activateFileViewerSelecting(result.outputURLs)
                        }
                    } else if playSound {
                        NSSound(named: "Tink")?.play()
                    }
                }
            } catch let err as ArchiveError {
                Task { @MainActor in
                    coordinator.handleExtractError(
                        err,
                        taskID: taskID,
                        ownerWindowID: ownerWindowID,
                        taskKind: taskKind,
                        archiveURL: archiveURL,
                        destinationDirectory: destinationDirectory,
                        selectedEntryIDs: selectedEntryIDs,
                        selectedDirectoryPaths: selectedDirectoryPaths,
                        stripPathPrefix: stripPathPrefix,
                        encoding: encoding,
                        outputMode: outputMode,
                        isBackgroundSilent: isBackgroundSilent,
                        hadPassword: password != nil && !(password?.isEmpty ?? true),
                        dragOutContext: dragOutContext
                    )
                }
            } catch {
                Task { @MainActor in
                    if let dragOutContext {
                        coordinator.lastFailedDragOutByWindow[ownerWindowID] = dragOutContext
                    }
                    coordinator.finishTask(
                        taskID: taskID,
                        ownerWindowID: ownerWindowID,
                        kind: taskKind,
                        phase: .failed,
                        outputURL: nil,
                        errorMessage: L10n.userMessage(for: error),
                        retryableDragOutContext: dragOutContext
                    )
                    coordinator.deliverDragOutCompletion(taskID: taskID, result: .failure(error))
                }
            }
        }
        return true
    }

    // MARK: - Start Create

    @discardableResult
    func startCreate(
        ownerWindowID: UUID,
        inputURLs: [URL],
        destinationDirectory: URL,
        baseName: String,
        format: WritableArchiveFormat,
        level: CompressionLevel,
        ignoreMacOSMetadata: Bool,
        password: String? = nil,
        encryption: ArchiveWriteEncryption = .none,
        splitVolumeSizeBytes: UInt64? = nil,
        isBackgroundSilent: Bool = false
    ) -> Bool {
        guard !isEngineBusy else { return false }

        let settings = QuickZipSettingsStore.shared
        let engineConfig = settings.engineConfig
        let budget = settings.resourceBudget
        let revealAfter = settings.preferences.revealInFinderAfterComplete
        let playSound = settings.preferences.playCompletionSound

        let effectivePassword = (format == .zip && !(password?.isEmpty ?? true)) ? password : nil
        let effectiveEncryption: ArchiveWriteEncryption = effectivePassword != nil
            ? (encryption == .none ? .aes256 : encryption)
            : .none

        let taskID = UUID()
        let token = CancellationToken()
        activeCancellationToken = token
        completedByWindow.removeValue(forKey: ownerWindowID)

        busyState.isBusy = true
        busyState.ownerWindowID = ownerWindowID
        activeTask = TaskCapsuleState(
            id: taskID,
            ownerWindowID: ownerWindowID,
            kind: .create,
            phase: .preparing,
            processedBytes: 0,
            totalBytes: nil,
            processedItems: 0,
            totalItems: nil,
            isEncrypted: effectivePassword != nil
        )

        let request = CreateRequest(
            taskID: taskID,
            inputURLs: inputURLs,
            destinationDirectory: destinationDirectory,
            baseName: baseName,
            format: format,
            level: level,
            ignoreMacOSMetadata: ignoreMacOSMetadata,
            password: effectivePassword,
            encryption: effectiveEncryption,
            splitVolumeSizeBytes: splitVolumeSizeBytes,
            budget: budget
        )

        let coordinator = self
        engineQueue.async {
            var scopedInputs: [URL] = []
            for u in inputURLs {
                if u.startAccessingSecurityScopedResource() {
                    scopedInputs.append(u)
                }
            }
            let destScoped = destinationDirectory.startAccessingSecurityScopedResource()
            defer {
                if destScoped { destinationDirectory.stopAccessingSecurityScopedResource() }
                for u in scopedInputs { u.stopAccessingSecurityScopedResource() }
            }

            let engine = ArchiveEngine(config: engineConfig)
            do {
                let result = try engine.create(request, cancellation: token) { progress in
                    Task { @MainActor in
                        coordinator.applyProgress(progress, ownerWindowID: ownerWindowID)
                    }
                }
                Task { @MainActor in
                    coordinator.finishTask(
                        taskID: taskID,
                        ownerWindowID: ownerWindowID,
                        kind: .create,
                        phase: .succeeded,
                        outputURL: result.outputURL,
                        outputFileSize: result.outputFileSize,
                        inputBytesRead: result.inputBytesRead,
                        splitPartCount: result.splitPartURLs.count,
                        isEncrypted: effectivePassword != nil,
                        errorMessage: nil
                    )
                    settings.recordRecentActivity(RecentArchiveActivity(
                        kind: "create",
                        title: result.outputURL.lastPathComponent,
                        outputPath: result.outputURL.path,
                        inputBytes: result.inputBytesRead,
                        outputBytes: result.outputFileSize,
                        splitPartCount: result.splitPartURLs.count,
                        isEncrypted: effectivePassword != nil
                    ))
                    if isBackgroundSilent {
                        if playSound { NSSound(named: "Glass")?.play() }
                        if revealAfter {
                            NSWorkspace.shared.activateFileViewerSelecting(result.splitPartURLs)
                        }
                    } else if playSound {
                        NSSound(named: "Tink")?.play()
                    }
                }
            } catch let err as ArchiveError {
                Task { @MainActor in
                    if err == .cancelled {
                        coordinator.finishTask(taskID: taskID, ownerWindowID: ownerWindowID, kind: .create, phase: .cancelled, outputURL: nil, errorMessage: nil)
                    } else {
                        coordinator.finishTask(taskID: taskID, ownerWindowID: ownerWindowID, kind: .create, phase: .failed, outputURL: nil, errorMessage: L10n.userMessage(for: err))
                        if isBackgroundSilent {
                            settings.showBanner("压缩失败：\(L10n.userMessage(for: err))", isError: true)
                        }
                    }
                }
            } catch {
                Task { @MainActor in
                    coordinator.finishTask(taskID: taskID, ownerWindowID: ownerWindowID, kind: .create, phase: .failed, outputURL: nil, errorMessage: L10n.userMessage(for: error))
                }
            }
        }
        return true
    }

    // MARK: - Password Retry

    func submitPassword(_ password: String) {
        guard let challenge = pendingPasswordChallenge else { return }
        pendingPasswordChallenge = nil
        switch challenge.purpose {
        case .preview:
            let handler = pendingPreviewHandlers.removeValue(forKey: challenge.id)
            handler?(password)

        case let .extract(
            destinationDirectory,
            selectedEntryIDs,
            selectedDirectoryPaths,
            stripPathPrefix,
            outputMode,
            isBackgroundSilent,
            dragOutContext
        ):
            let kind: ArchiveTaskKind = dragOutContext != nil ? .dragOutExtract : .extract
            _ = startExtractInternal(
                ownerWindowID: challenge.ownerWindowID,
                taskKind: kind,
                archiveURL: challenge.archiveURL,
                destinationDirectory: destinationDirectory,
                selectedEntryIDs: selectedEntryIDs,
                selectedDirectoryPaths: selectedDirectoryPaths,
                stripPathPrefix: stripPathPrefix,
                encoding: challenge.encoding,
                password: password,
                outputMode: outputMode,
                isBackgroundSilent: isBackgroundSilent,
                dragOutContext: dragOutContext,
                completion: nil
            )
        }
    }

    func cancelPasswordChallenge() {
        guard let challenge = pendingPasswordChallenge else { return }
        pendingPasswordChallenge = nil
        switch challenge.purpose {
        case .preview:
            pendingPreviewHandlers.removeValue(forKey: challenge.id)?(nil)

        case let .extract(_, _, _, _, _, _, dragOutContext):
            if let dragOutContext {
                lastFailedDragOutByWindow[challenge.ownerWindowID] = dragOutContext
            }
            let cancelled = TaskCapsuleState(
                id: UUID(),
                ownerWindowID: challenge.ownerWindowID,
                kind: dragOutContext != nil ? .dragOutExtract : .extract,
                phase: .cancelled,
                processedBytes: 0,
                totalBytes: nil,
                processedItems: 0,
                totalItems: nil,
                retryableDragOutContext: dragOutContext
            )
            completedByWindow[challenge.ownerWindowID] = cancelled
        }
    }

    // MARK: - Private State Updates

    private func deliverDragOutCompletion(taskID: UUID, result: Result<ExtractResult, Error>) {
        guard let completion = activeDragOutCompletions.removeValue(forKey: taskID) else { return }
        completion(result)
    }

    private func applyProgress(_ progress: TaskProgress, ownerWindowID: UUID) {
        guard var current = activeTask, current.id == progress.taskID else { return }
        if pausedVisualWindowIDs.contains(ownerWindowID) && progress.phase == .running {
            return
        }
        if current.phase == .cancelling && progress.phase == .running {
            return
        }
        current.phase = progress.phase
        current.processedBytes = progress.processedBytes
        current.totalBytes = progress.totalBytes
        current.processedItems = progress.processedItems
        current.totalItems = progress.totalItems
        activeTask = current
    }

    private func handleExtractError(
        _ error: ArchiveError,
        taskID: UUID,
        ownerWindowID: UUID,
        taskKind: ArchiveTaskKind,
        archiveURL: URL,
        destinationDirectory: URL,
        selectedEntryIDs: Set<UInt64>?,
        selectedDirectoryPaths: Set<String>?,
        stripPathPrefix: String?,
        encoding: FilenameEncoding,
        outputMode: ExtractOutputMode,
        isBackgroundSilent: Bool,
        hadPassword: Bool,
        dragOutContext: DragOutExtractContext?
    ) {
        let purpose: PendingPasswordChallenge.Purpose = .extract(
            destinationDirectory: destinationDirectory,
            selectedEntryIDs: selectedEntryIDs,
            selectedDirectoryPaths: selectedDirectoryPaths,
            stripPathPrefix: stripPathPrefix,
            outputMode: outputMode,
            isBackgroundSilent: isBackgroundSilent,
            dragOutContext: dragOutContext
        )

        switch error {
        case .cancelled:
            if let dragOutContext {
                lastFailedDragOutByWindow[ownerWindowID] = dragOutContext
            }
            finishTask(
                taskID: taskID,
                ownerWindowID: ownerWindowID,
                kind: taskKind,
                phase: .cancelled,
                outputURL: nil,
                errorMessage: nil,
                retryableDragOutContext: dragOutContext
            )
            deliverDragOutCompletion(taskID: taskID, result: .failure(error))

        case .passwordRequired:
            clearActiveTaskOnly(taskID: taskID)
            deliverDragOutCompletion(taskID: taskID, result: .failure(error))
            let challenge = PendingPasswordChallenge(
                ownerWindowID: ownerWindowID,
                archiveURL: archiveURL,
                encoding: encoding,
                purpose: purpose,
                errorMessage: nil
            )
            if isBackgroundSilent {
                promptPasswordModally(for: challenge)
            } else {
                pendingPasswordChallenge = challenge
            }

        case .passwordIncorrectOrCorrupt:
            clearActiveTaskOnly(taskID: taskID)
            deliverDragOutCompletion(taskID: taskID, result: .failure(error))
            let challenge = PendingPasswordChallenge(
                ownerWindowID: ownerWindowID,
                archiveURL: archiveURL,
                encoding: encoding,
                purpose: purpose,
                errorMessage: L10n.text("error.password_incorrect_or_corrupt")
            )
            if isBackgroundSilent {
                promptPasswordModally(for: challenge)
            } else {
                pendingPasswordChallenge = challenge
            }

        default:
            let isLikelyWrongPassword: Bool = {
                guard hadPassword else { return false }
                if case .corruptedArchive = error { return true }
                if case .checksumFailed = error { return true }
                return false
            }()
            if isLikelyWrongPassword {
                clearActiveTaskOnly(taskID: taskID)
                deliverDragOutCompletion(taskID: taskID, result: .failure(error))
                let challenge = PendingPasswordChallenge(
                    ownerWindowID: ownerWindowID,
                    archiveURL: archiveURL,
                    encoding: encoding,
                    purpose: purpose,
                    errorMessage: L10n.text("error.password_incorrect_or_corrupt")
                )
                if isBackgroundSilent {
                    promptPasswordModally(for: challenge)
                } else {
                    pendingPasswordChallenge = challenge
                }
            } else {
                if let dragOutContext {
                    lastFailedDragOutByWindow[ownerWindowID] = dragOutContext
                }
                finishTask(
                    taskID: taskID,
                    ownerWindowID: ownerWindowID,
                    kind: taskKind,
                    phase: .failed,
                    outputURL: nil,
                    errorMessage: L10n.userMessage(for: error),
                    retryableDragOutContext: dragOutContext
                )
                deliverDragOutCompletion(taskID: taskID, result: .failure(error))
                if isBackgroundSilent {
                    QuickZipSettingsStore.shared.showBanner("解压失败：\(L10n.userMessage(for: error))", isError: true)
                }
            }
        }
    }

    /// Presents a compact native macOS password alert when a silent background Finder right-click
    /// encounters a password-protected archive (avoids forcing the entire main window open).
    private func promptPasswordModally(for challenge: PendingPasswordChallenge) {
        guard case let .extract(
            destinationDirectory,
            selectedEntryIDs,
            selectedDirectoryPaths,
            stripPathPrefix,
            outputMode,
            _,
            _
        ) = challenge.purpose else {
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "输入解压密码"
        if let err = challenge.errorMessage {
            alert.informativeText = "\(err)\n文件：\(challenge.archiveURL.lastPathComponent)"
        } else {
            alert.informativeText = "请输入密码以解压「\(challenge.archiveURL.lastPathComponent)」"
        }
        alert.addButton(withTitle: "继续解压")
        alert.addButton(withTitle: "取消")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "输入密码"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        if alert.runModal() == .alertFirstButtonReturn {
            let pwd = field.stringValue
            if !pwd.isEmpty {
                _ = startExtract(
                    ownerWindowID: challenge.ownerWindowID,
                    archiveURL: challenge.archiveURL,
                    destinationDirectory: destinationDirectory,
                    selectedEntryIDs: selectedEntryIDs,
                    selectedDirectoryPaths: selectedDirectoryPaths,
                    stripPathPrefix: stripPathPrefix,
                    encoding: challenge.encoding,
                    password: pwd,
                    outputMode: outputMode,
                    isBackgroundSilent: true
                )
                return
            }
        }
        finishTask(taskID: UUID(), ownerWindowID: challenge.ownerWindowID, kind: .extract, phase: .cancelled, outputURL: nil, errorMessage: nil)
    }

    private func clearActiveTaskOnly(taskID: UUID) {
        if activeTask?.id == taskID {
            activeTask = nil
            activeCancellationToken = nil
            busyState.isBusy = false
            busyState.ownerWindowID = nil
        }
    }

    private func finishTask(
        taskID: UUID,
        ownerWindowID: UUID,
        kind: ArchiveTaskKind,
        phase: TaskPhase,
        outputURL: URL?,
        outputFileSize: UInt64? = nil,
        inputBytesRead: UInt64? = nil,
        splitPartCount: Int = 1,
        isEncrypted: Bool = false,
        errorMessage: String?,
        retryableDragOutContext: DragOutExtractContext? = nil
    ) {
        var terminal = activeTask ?? TaskCapsuleState(
            id: taskID,
            ownerWindowID: ownerWindowID,
            kind: kind,
            phase: phase,
            processedBytes: 0,
            totalBytes: nil,
            processedItems: 0,
            totalItems: nil
        )
        terminal.phase = phase
        terminal.outputURL = outputURL
        terminal.outputFileSize = outputFileSize
        terminal.inputBytesRead = inputBytesRead
        terminal.splitPartCount = splitPartCount
        terminal.isEncrypted = isEncrypted
        terminal.errorMessage = errorMessage
        terminal.retryableDragOutContext = retryableDragOutContext

        activeTask = nil
        activeCancellationToken = nil
        busyState.isBusy = false
        busyState.ownerWindowID = nil
        completedByWindow[ownerWindowID] = terminal

        if let closeHandler = pendingWindowCloseHandlers.removeValue(forKey: ownerWindowID) {
            closeHandler()
        }
    }
}
