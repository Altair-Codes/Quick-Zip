import AppKit
import ArchiveCore
import Foundation

/// Receives macOS Services menu invocations (`用快捷压缩处理…`) for directories where
/// Finder Sync extensions may be shadowed (e.g., iCloud Drive / OneDrive).
final class QuickZipSystemServiceProvider: NSObject, @unchecked Sendable {
    var onReceiveURLs: (@MainActor @Sendable ([URL]) -> Void)?

    @objc func handleQuickZipService(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = extractFileURLs(from: pboard)
        guard !urls.isEmpty else { return }
        let handler = onReceiveURLs
        Task { @MainActor in
            handler?(urls)
        }
    }

    private func extractFileURLs(from pboard: NSPasteboard) -> [URL] {
        if let objs = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !objs.isEmpty {
            return objs
        }
        if let names = pboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            return names.map { URL(fileURLWithPath: $0) }
        }
        return []
    }
}

/// Central execution router for Finder Sync handoffs, QuickExtensions `quickzip://` actions,
/// Finder "Open With", and macOS Services. Executes background actions silently without
/// popping open the main window unless UI interaction is explicitly requested.
@MainActor
final class QuickZipActionRouter {
    static let shared = QuickZipActionRouter()

    private let store = QuickZipSharedStore()
    private lazy var queue = QuickZipHandoffQueue(store: store)
    private let watcher = QuickZipRequestsWatcher()
    private var dncObserver: NSObjectProtocol?
    private var started = false

    var onPresentMainWindow: ((MainNavSection) -> Void)?
    var onOpenArchiveInBrowser: ((URL) -> Void)?
    var onStartCustomCompress: (([URL]) -> Void)?

    private init() {}

    func startListening() {
        guard !started else { return }
        started = true
        queue.sweepExpiredRequests()

        if let reqDir = try? store.requestsDirectoryURL() {
            watcher.start(directoryURL: reqDir) { [weak self] in
                Task { @MainActor in
                    self?.drainPendingQueue()
                }
            }
        }

        dncObserver = DistributedNotificationCenter.default().addObserver(
            forName: QuickZipConstants.handoffRequestedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reqId = note.object as? String
            Task { @MainActor in
                if let reqId {
                    self?.consumeRequest(id: reqId)
                } else {
                    self?.drainPendingQueue()
                }
            }
        }

        drainPendingQueue()
    }

    func handleIncomingURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == QuickZipConstants.urlScheme else {
            return false
        }
        let host = url.host?.lowercased() ?? ""
        if host == QuickZipConstants.handoffHost {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let reqId = components.queryItems?.first(where: { $0.name == "id" })?.value {
                consumeRequest(id: reqId)
            } else {
                drainPendingQueue()
            }
            return true
        }
        if host == QuickZipConstants.actionHost {
            if let cmd = QuickZipHandoffQueue.parseActionURL(url) {
                execute(command: cmd)
                return true
            }
        }
        return false
    }

    func drainPendingQueue() {
        for reqId in queue.pendingRequestIDs() {
            consumeRequest(id: reqId)
        }
    }

    private func consumeRequest(id: String) {
        guard let cmd = queue.claim(requestId: id) else { return }
        execute(command: cmd)
    }

    func execute(command: QuickZipHandoffCommand) {
        let targetURLs = command.targetPaths.map { URL(fileURLWithPath: $0) }
        let containerURL = command.containerPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let settings = QuickZipSettingsStore.shared
        let coord = GlobalArchiveTaskCoordinator.shared

        switch command.action {
        case .openSettings:
            onPresentMainWindow?(.settings)

        case .browseArchive:
            if let first = targetURLs.first {
                onPresentMainWindow?(.browser)
                onOpenArchiveInBrowser?(first)
            } else {
                onPresentMainWindow?(.browser)
            }

        case .compressCustom:
            onPresentMainWindow?(.compress)
            onStartCustomCompress?(targetURLs)

        case .compressHere:
            guard !targetURLs.isEmpty else { return }
            let destDir = containerURL ?? targetURLs[0].deletingLastPathComponent()
            executeQuickCompress(inputs: targetURLs, destination: destDir, settings: settings, coordinator: coord)

        case .compressToFolder:
            guard !targetURLs.isEmpty else { return }
            let hintDir = containerURL ?? targetURLs[0].deletingLastPathComponent()
            if let chosenDir = pickDestinationFolder(title: "选择压缩包保存位置", hintDirectory: hintDir) {
                executeQuickCompress(inputs: targetURLs, destination: chosenDir, settings: settings, coordinator: coord)
            }

        case .extractHere:
            guard let archiveURL = targetURLs.first else { return }
            let destDir = containerURL ?? archiveURL.deletingLastPathComponent()
            _ = coord.startExtract(
                ownerWindowID: GlobalArchiveTaskCoordinator.backgroundTaskOwnerID,
                archiveURL: archiveURL,
                destinationDirectory: destDir,
                selectedEntryIDs: nil,
                encoding: .auto,
                outputMode: .directIntoDestination,
                isBackgroundSilent: true
            )

        case .extractToSubfolder:
            guard let archiveURL = targetURLs.first else { return }
            let destDir = containerURL ?? archiveURL.deletingLastPathComponent()
            let mode: ExtractOutputMode = settings.preferences.smartAntiNesting ? .smartIntoDestination : .intoSubfolder
            _ = coord.startExtract(
                ownerWindowID: GlobalArchiveTaskCoordinator.backgroundTaskOwnerID,
                archiveURL: archiveURL,
                destinationDirectory: destDir,
                selectedEntryIDs: nil,
                encoding: .auto,
                outputMode: mode,
                isBackgroundSilent: true
            )

        case .extractToFolder:
            guard let archiveURL = targetURLs.first else { return }
            let hintDir = containerURL ?? archiveURL.deletingLastPathComponent()
            if let chosenDir = pickDestinationFolder(title: "选择解压目标文件夹", hintDirectory: hintDir) {
                let mode: ExtractOutputMode = settings.preferences.smartAntiNesting ? .smartIntoDestination : .intoSubfolder
                _ = coord.startExtract(
                    ownerWindowID: GlobalArchiveTaskCoordinator.backgroundTaskOwnerID,
                    archiveURL: archiveURL,
                    destinationDirectory: chosenDir,
                    selectedEntryIDs: nil,
                    encoding: .auto,
                    outputMode: mode,
                    isBackgroundSilent: true
                )
            }
        }
    }

    private func executeQuickCompress(
        inputs: [URL],
        destination: URL,
        settings: QuickZipSettingsStore,
        coordinator: GlobalArchiveTaskCoordinator
    ) {
        let format = settings.defaultFormat
        let level = settings.defaultCompressionLevel
        let ignoreMeta = settings.preferences.defaultIgnoreMacOSMetadata
        let splitBytes = settings.defaultSplitByteLimit
        let baseName = suggestedBaseName(for: inputs)

        var password: String? = nil
        var encryption: ArchiveWriteEncryption = .none

        if format == .zip {
            switch settings.preferences.quickCompressPasswordMode {
            case .noPassword:
                break
            case .useDefaultKeychainPassword:
                if let saved = KeychainPasswordStore.loadPassword(), !saved.isEmpty {
                    password = saved
                    encryption = settings.defaultEncryption
                }
            case .promptEveryTime:
                guard let prompted = promptCompressPasswordModal(baseName: baseName) else {
                    return // User cancelled
                }
                if !prompted.isEmpty {
                    password = prompted
                    encryption = settings.defaultEncryption
                }
            }
        }

        _ = coordinator.startCreate(
            ownerWindowID: GlobalArchiveTaskCoordinator.backgroundTaskOwnerID,
            inputURLs: inputs,
            destinationDirectory: destination,
            baseName: baseName,
            format: format,
            level: level,
            ignoreMacOSMetadata: ignoreMeta,
            password: password,
            encryption: encryption,
            splitVolumeSizeBytes: splitBytes,
            isBackgroundSilent: true
        )
    }

    private func suggestedBaseName(for inputs: [URL]) -> String {
        if inputs.count == 1, let single = inputs.first {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: single.path, isDirectory: &isDir), isDir.boolValue {
                return single.lastPathComponent
            }
            let stem = single.deletingPathExtension().lastPathComponent
            return stem.isEmpty ? single.lastPathComponent : stem
        }
        if let parent = inputs.first?.deletingLastPathComponent().lastPathComponent, !parent.isEmpty {
            return parent
        }
        return "归档"
    }

    private func pickDestinationFolder(title: String, hintDirectory: URL) -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "选择此文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = hintDirectory
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Returns `nil` if cancelled, `""` if user proceeds without password, or non-empty password.
    private func promptCompressPasswordModal(baseName: String) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "设置压缩密码（可选）"
        alert.informativeText = "即将压缩「\(baseName).zip」（留空则不加密）。"
        alert.addButton(withTitle: "开始压缩")
        alert.addButton(withTitle: "取消")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "留空不加密，或输入 ZIP 密码"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else {
            return nil
        }
        return field.stringValue
    }
}
