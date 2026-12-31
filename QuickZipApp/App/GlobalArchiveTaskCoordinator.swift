import AppKit
import ArchiveCore
import Foundation
import Observation

enum ArchiveTaskKind: Equatable, Sendable {
    case extract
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
    var errorMessage: String?

    var isRunning: Bool {
        switch phase {
        case .preparing, .waitingForPassword, .running, .cancelling, .finalizing:
            return true
        case .succeeded, .cancelled, .failed:
            return false
        }
    }

    var fractionCompleted: Double? {
        guard let total = totalBytes, total > 0 else { return nil }
        return min(1.0, max(0.0, Double(processedBytes) / Double(total)))
    }
}

struct PendingPasswordChallenge: Equatable, Identifiable {
    let id = UUID()
    let ownerWindowID: UUID
    let archiveURL: URL
    let destinationDirectory: URL
    let selectedEntryIDs: Set<UInt64>?
    let encoding: FilenameEncoding
    var errorMessage: String?
}

/// Coarse-grained busy indicator that ONLY flips on task start and completion (2 times per task),
/// preventing 5 Hz progress updates from invalidating MainWindowView, NavigationSplitView, or Table.
@MainActor
@Observable
final class EngineBusyState {
    var isBusy: Bool = false
    var ownerWindowID: UUID? = nil

    func isBusyForOtherWindow(_ windowID: UUID) -> Bool {
        isBusy && ownerWindowID != windowID
    }
}

/// Coordinates the single active archive engine task across all open windows.
/// Engine execution is strictly serialized onto a dedicated `.utility` queue so UI stays responsive
/// and other windows can continue browsing open archive lists without contention.
@MainActor
@Observable
final class GlobalArchiveTaskCoordinator {
    static let shared = GlobalArchiveTaskCoordinator()

    @ObservationIgnored let busyState = EngineBusyState()

    private(set) var activeTask: TaskCapsuleState?
    private(set) var completedByWindow: [UUID: TaskCapsuleState] = [:]
    var pendingPasswordChallenge: PendingPasswordChallenge?

    @ObservationIgnored private var activeCancellationToken: CancellationToken?
    @ObservationIgnored private var pendingWindowCloseHandlers: [UUID: () -> Void] = [:]
    @ObservationIgnored private var pausedVisualWindowIDs: Set<UUID> = []

    /// Lazily instantiated only when the first archive task is requested (keeps cold start lightweight).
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
        if let active = activeTask, active.ownerWindowID == windowID {
            return active
        }
        return completedByWindow[windowID]
    }

    func dismissCompletedCapsule(for windowID: UUID) {
        completedByWindow.removeValue(forKey: windowID)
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
        pendingWindowCloseHandlers.removeValue(forKey: windowID)
        if pendingPasswordChallenge?.ownerWindowID == windowID {
            pendingPasswordChallenge = nil
        }
        if isWindowOwningActiveTask(windowID) {
            cancelActiveTask()
        }
    }

    /// Cancels the active task owned by `windowID` and invokes `onCleanedUp` once engine teardown finishes.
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
            // Point of no return: let atomic commit finish cleanly rather than leaving partial state.
            return
        }
        activeCancellationToken?.cancel()
        current.phase = .cancelling
        activeTask = current
    }

    // MARK: - Start Extract

    @discardableResult
    func startExtract(
        ownerWindowID: UUID,
        archiveURL: URL,
        destinationDirectory: URL,
        selectedEntryIDs: Set<UInt64>?,
        encoding: FilenameEncoding,
        password: String? = nil
    ) -> Bool {
        guard !isEngineBusy else { return false }

        let taskID = UUID()
        let token = CancellationToken()
        activeCancellationToken = token
        completedByWindow.removeValue(forKey: ownerWindowID)
        if pendingPasswordChallenge?.ownerWindowID == ownerWindowID {
            pendingPasswordChallenge = nil
        }

        let initial = TaskCapsuleState(
            id: taskID,
            ownerWindowID: ownerWindowID,
            kind: .extract,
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
            encoding: encoding,
            password: password
        )

        let coordinator = self
        engineQueue.async {
            let archScoped = archiveURL.startAccessingSecurityScopedResource()
            let destScoped = destinationDirectory.startAccessingSecurityScopedResource()
            defer {
                if destScoped { destinationDirectory.stopAccessingSecurityScopedResource() }
                if archScoped { archiveURL.stopAccessingSecurityScopedResource() }
            }

            let engine = ArchiveEngine()
            do {
                let result = try engine.extract(request, cancellation: token) { progress in
                    Task { @MainActor in
                        coordinator.applyProgress(progress, ownerWindowID: ownerWindowID)
                    }
                }
                Task { @MainActor in
                    coordinator.finishTask(
                        taskID: taskID,
                        ownerWindowID: ownerWindowID,
                        kind: .extract,
                        phase: .succeeded,
                        outputURL: result.outputURL,
                        errorMessage: nil
                    )
                }
            } catch let err as ArchiveError {
                Task { @MainActor in
                    coordinator.handleExtractError(
                        err,
                        taskID: taskID,
                        ownerWindowID: ownerWindowID,
                        archiveURL: archiveURL,
                        destinationDirectory: destinationDirectory,
                        selectedEntryIDs: selectedEntryIDs,
                        encoding: encoding,
                        hadPassword: password != nil && !(password?.isEmpty ?? true)
                    )
                }
            } catch {
                Task { @MainActor in
                    coordinator.finishTask(
                        taskID: taskID,
                        ownerWindowID: ownerWindowID,
                        kind: .extract,
                        phase: .failed,
                        outputURL: nil,
                        errorMessage: L10n.userMessage(for: error)
                    )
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
        ignoreMacOSMetadata: Bool
    ) -> Bool {
        guard !isEngineBusy else { return false }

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
            totalItems: nil
        )

        let request = CreateRequest(
            taskID: taskID,
            inputURLs: inputURLs,
            destinationDirectory: destinationDirectory,
            baseName: baseName,
            format: format,
            level: level,
            ignoreMacOSMetadata: ignoreMacOSMetadata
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

            let engine = ArchiveEngine()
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
                        errorMessage: nil
                    )
                }
            } catch let err as ArchiveError {
                Task { @MainActor in
                    if err == .cancelled {
                        coordinator.finishTask(taskID: taskID, ownerWindowID: ownerWindowID, kind: .create, phase: .cancelled, outputURL: nil, errorMessage: nil)
                    } else {
                        coordinator.finishTask(taskID: taskID, ownerWindowID: ownerWindowID, kind: .create, phase: .failed, outputURL: nil, errorMessage: L10n.userMessage(for: err))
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
        _ = startExtract(
            ownerWindowID: challenge.ownerWindowID,
            archiveURL: challenge.archiveURL,
            destinationDirectory: challenge.destinationDirectory,
            selectedEntryIDs: challenge.selectedEntryIDs,
            encoding: challenge.encoding,
            password: password
        )
    }

    func cancelPasswordChallenge() {
        guard let challenge = pendingPasswordChallenge else { return }
        pendingPasswordChallenge = nil
        let cancelled = TaskCapsuleState(
            id: UUID(),
            ownerWindowID: challenge.ownerWindowID,
            kind: .extract,
            phase: .cancelled,
            processedBytes: 0,
            totalBytes: nil,
            processedItems: 0,
            totalItems: nil
        )
        completedByWindow[challenge.ownerWindowID] = cancelled
    }

    // MARK: - Private State Updates

    private func applyProgress(_ progress: TaskProgress, ownerWindowID: UUID) {
        guard var current = activeTask, current.id == progress.taskID else { return }
        // While minimized, skip intermediate visual redraws (terminal states always land via finishTask)
        if pausedVisualWindowIDs.contains(ownerWindowID) && progress.phase == .running {
            return
        }
        // Keep cancelling visible once user requested cancel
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
        archiveURL: URL,
        destinationDirectory: URL,
        selectedEntryIDs: Set<UInt64>?,
        encoding: FilenameEncoding,
        hadPassword: Bool
    ) {
        switch error {
        case .cancelled:
            finishTask(taskID: taskID, ownerWindowID: ownerWindowID, kind: .extract, phase: .cancelled, outputURL: nil, errorMessage: nil)

        case .passwordRequired:
            clearActiveTaskOnly(taskID: taskID)
            pendingPasswordChallenge = PendingPasswordChallenge(
                ownerWindowID: ownerWindowID,
                archiveURL: archiveURL,
                destinationDirectory: destinationDirectory,
                selectedEntryIDs: selectedEntryIDs,
                encoding: encoding,
                errorMessage: nil
            )

        case .passwordIncorrectOrCorrupt:
            clearActiveTaskOnly(taskID: taskID)
            pendingPasswordChallenge = PendingPasswordChallenge(
                ownerWindowID: ownerWindowID,
                archiveURL: archiveURL,
                destinationDirectory: destinationDirectory,
                selectedEntryIDs: selectedEntryIDs,
                encoding: encoding,
                errorMessage: L10n.text("error.password_incorrect_or_corrupt")
            )

        default:
            // If a password was supplied and checksum/corrupt failed on encrypted ZIP, keep password sheet open with required message
            if hadPassword && (error == .checksumFailed("") || { if case .corruptedArchive = error { return true }; if case .checksumFailed = error { return true }; return false }()) {
                clearActiveTaskOnly(taskID: taskID)
                pendingPasswordChallenge = PendingPasswordChallenge(
                    ownerWindowID: ownerWindowID,
                    archiveURL: archiveURL,
                    destinationDirectory: destinationDirectory,
                    selectedEntryIDs: selectedEntryIDs,
                    encoding: encoding,
                    errorMessage: L10n.text("error.password_incorrect_or_corrupt")
                )
            } else {
                finishTask(taskID: taskID, ownerWindowID: ownerWindowID, kind: .extract, phase: .failed, outputURL: nil, errorMessage: L10n.userMessage(for: error))
            }
        }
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
        errorMessage: String?
    ) {
        guard let current = activeTask, current.id == taskID else { return }
        var terminal = current
        terminal.phase = phase
        terminal.outputURL = outputURL
        terminal.errorMessage = errorMessage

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
