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
    var outputFileSize: UInt64?
    var inputBytesRead: UInt64?
    var splitPartCount: Int = 1
    var isEncrypted: Bool = false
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
    let id = UUID()
    let ownerWindowID: UUID
    let archiveURL: URL
    let destinationDirectory: URL
    let selectedEntryIDs: Set<UInt64>?
    let encoding: FilenameEncoding
    let outputMode: ExtractOutputMode
    let isBackgroundSilent: Bool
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
    var pendingPasswordChallenge: PendingPasswordChallenge?

    @ObservationIgnored private var activeCancellationToken: CancellationToken?
    @ObservationIgnored private var pendingWindowCloseHandlers: [UUID: () -> Void] = [:]
    @ObservationIgnored private var pausedVisualWindowIDs: Set<UUID> = []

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

    // MARK: - Start Extract

    @discardableResult
    func startExtract(
        ownerWindowID: UUID,
        archiveURL: URL,
        destinationDirectory: URL,
        selectedEntryIDs: Set<UInt64>?,
        encoding: FilenameEncoding,
        password: String? = nil,
        outputMode: ExtractOutputMode = .intoSubfolder,
        isBackgroundSilent: Bool = false
    ) -> Bool {
        guard !isEngineBusy else { return false }

        let settings = QuickZipSettingsStore.shared
        let engineConfig = settings.engineConfig
        let budget = settings.resourceBudget
        let revealAfter = settings.preferences.revealInFinderAfterComplete
        let trashAfter = settings.preferences.moveArchiveToTrashAfterExtract && (selectedEntryIDs == nil)
        let playSound = settings.preferences.playCompletionSound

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
                    coordinator.finishTask(
                        taskID: taskID,
                        ownerWindowID: ownerWindowID,
                        kind: .extract,
                        phase: .succeeded,
                        outputURL: result.outputURL,
                        outputFileSize: result.totalBytesWritten,
                        inputBytesRead: archiveFileSize,
                        splitPartCount: 1,
                        isEncrypted: !(password?.isEmpty ?? true),
                        errorMessage: nil
                    )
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
                        archiveURL: archiveURL,
                        destinationDirectory: destinationDirectory,
                        selectedEntryIDs: selectedEntryIDs,
                        encoding: encoding,
                        outputMode: outputMode,
                        isBackgroundSilent: isBackgroundSilent,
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
        _ = startExtract(
            ownerWindowID: challenge.ownerWindowID,
            archiveURL: challenge.archiveURL,
            destinationDirectory: challenge.destinationDirectory,
            selectedEntryIDs: challenge.selectedEntryIDs,
            encoding: challenge.encoding,
            password: password,
            outputMode: challenge.outputMode,
            isBackgroundSilent: challenge.isBackgroundSilent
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
        archiveURL: URL,
        destinationDirectory: URL,
        selectedEntryIDs: Set<UInt64>?,
        encoding: FilenameEncoding,
        outputMode: ExtractOutputMode,
        isBackgroundSilent: Bool,
        hadPassword: Bool
    ) {
        switch error {
        case .cancelled:
            finishTask(taskID: taskID, ownerWindowID: ownerWindowID, kind: .extract, phase: .cancelled, outputURL: nil, errorMessage: nil)

        case .passwordRequired:
            clearActiveTaskOnly(taskID: taskID)
            let challenge = PendingPasswordChallenge(
                ownerWindowID: ownerWindowID,
                archiveURL: archiveURL,
                destinationDirectory: destinationDirectory,
                selectedEntryIDs: selectedEntryIDs,
                encoding: encoding,
                outputMode: outputMode,
                isBackgroundSilent: isBackgroundSilent,
                errorMessage: nil
            )
            if isBackgroundSilent {
                promptPasswordModally(for: challenge)
            } else {
                pendingPasswordChallenge = challenge
            }

        case .passwordIncorrectOrCorrupt:
            clearActiveTaskOnly(taskID: taskID)
            let challenge = PendingPasswordChallenge(
                ownerWindowID: ownerWindowID,
                archiveURL: archiveURL,
                destinationDirectory: destinationDirectory,
                selectedEntryIDs: selectedEntryIDs,
                encoding: encoding,
                outputMode: outputMode,
                isBackgroundSilent: isBackgroundSilent,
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
                let challenge = PendingPasswordChallenge(
                    ownerWindowID: ownerWindowID,
                    archiveURL: archiveURL,
                    destinationDirectory: destinationDirectory,
                    selectedEntryIDs: selectedEntryIDs,
                    encoding: encoding,
                    outputMode: outputMode,
                    isBackgroundSilent: isBackgroundSilent,
                    errorMessage: L10n.text("error.password_incorrect_or_corrupt")
                )
                if isBackgroundSilent {
                    promptPasswordModally(for: challenge)
                } else {
                    pendingPasswordChallenge = challenge
                }
            } else {
                finishTask(taskID: taskID, ownerWindowID: ownerWindowID, kind: .extract, phase: .failed, outputURL: nil, errorMessage: L10n.userMessage(for: error))
                if isBackgroundSilent {
                    QuickZipSettingsStore.shared.showBanner("解压失败：\(L10n.userMessage(for: error))", isError: true)
                }
            }
        }
    }

    /// Presents a compact native macOS password alert when a silent background Finder right-click
    /// encounters a password-protected archive (avoids forcing the entire main window open).
    private func promptPasswordModally(for challenge: PendingPasswordChallenge) {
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
                    destinationDirectory: challenge.destinationDirectory,
                    selectedEntryIDs: challenge.selectedEntryIDs,
                    encoding: challenge.encoding,
                    password: pwd,
                    outputMode: challenge.outputMode,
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
        errorMessage: String?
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
