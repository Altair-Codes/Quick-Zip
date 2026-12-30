import AppKit
import ArchiveCore
import SwiftUI

/// Bridges Finder "Open With" and Dock drag-and-drop into SwiftUI window models without duplicating opens.
@MainActor
final class AppIncomingFileRouter {
    static let shared = AppIncomingFileRouter()

    private var activeModels: [UUID: ArchiveWindowModel] = [:]
    private var pendingURLs: [URL] = []
    var openNewWindowAction: (() -> Void)?

    private init() {}

    func register(_ model: ArchiveWindowModel) {
        activeModels[model.windowID] = model
        if !pendingURLs.isEmpty {
            let queued = pendingURLs
            pendingURLs.removeAll()
            model.handleIncomingURLs(queued)
        }
    }

    func unregister(windowID: UUID) {
        activeModels.removeValue(forKey: windowID)
    }

    func routeExternalOpen(urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Prefer an idle empty window first
        if let emptyModel = activeModels.values.first(where: { !$0.hasOpenArchive && !$0.isLoadingArchive && $0.activeSheet == nil }) {
            emptyModel.handleIncomingURLs(urls)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        // Otherwise queue and open a fresh window
        pendingURLs.append(contentsOf: urls)
        if let openWindow = openNewWindowAction {
            openWindow()
        } else if let anyModel = activeModels.values.first {
            let queued = pendingURLs
            pendingURLs.removeAll()
            anyModel.handleIncomingURLs(queued)
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

final class QuickZipAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Defer orphaned staging cleanup slightly so cold launch remains instantaneous
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            SecurityScopedBookmarkStore.shared.cleanupOrphanedStagingOnStartup()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            AppIncomingFileRouter.shared.routeExternalOpen(urls: urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

private struct FocusedWindowModelKey: FocusedValueKey {
    typealias Value = ArchiveWindowModel
}

extension FocusedValues {
    var archiveWindowModel: ArchiveWindowModel? {
        get { self[FocusedWindowModelKey.self] }
        set { self[FocusedWindowModelKey.self] = newValue }
    }
}

@main
struct QuickZipApp: App {
    @NSApplicationDelegateAdaptor(QuickZipAppDelegate.self) private var appDelegate
    @FocusedValue(\.archiveWindowModel) private var focusedModel
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup(id: "main") {
            MainWindowHostView()
                .onAppear {
                    AppIncomingFileRouter.shared.openNewWindowAction = {
                        openWindow(id: "main")
                    }
                }
        }
        .defaultSize(width: 920, height: 620)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L10n.text("about.title")) {
                    openWindow(id: "about")
                }
            }

            CommandGroup(replacing: .newItem) {
                Button(L10n.text("toolbar.new_archive")) {
                    focusedModel?.presentNewArchiveSheet()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(focusedModel == nil || GlobalArchiveTaskCoordinator.shared.isEngineBusy)

                Button(L10n.text("empty.open_button")) {
                    focusedModel?.presentOpenPanel()
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(focusedModel == nil)

                Divider()

                Button(L10n.text("toolbar.extract_all")) {
                    focusedModel?.presentExtractSheet(preferSelected: false)
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!(focusedModel?.canExtract ?? false) || GlobalArchiveTaskCoordinator.shared.isEngineBusy)

                Button(L10n.text("toolbar.extract_selected")) {
                    focusedModel?.presentExtractSheet(preferSelected: true)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!(focusedModel?.canExtractSelected ?? false) || GlobalArchiveTaskCoordinator.shared.isEngineBusy)
            }

            CommandGroup(after: .sidebar) {
                Menu(L10n.text("menu.view.encoding")) {
                    ForEach(FilenameEncoding.allCases, id: \.self) { enc in
                        Button {
                            focusedModel?.switchEncoding(enc)
                        } label: {
                            if focusedModel?.selectedEncoding == enc {
                                Label(L10n.encodingDisplayName(enc), systemImage: "checkmark")
                            } else {
                                Text(L10n.encodingDisplayName(enc))
                            }
                        }
                    }
                }
                .disabled(!(focusedModel?.canChangeEncoding ?? false))
            }
        }

        Window(L10n.text("about.title"), id: "about") {
            AboutQuickZipView()
        }
        .windowResizability(.contentSize)
    }
}
