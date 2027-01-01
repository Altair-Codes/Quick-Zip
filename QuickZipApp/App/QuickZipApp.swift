import AppKit
import ArchiveCore
import SwiftUI

/// Bridges Finder "Open With", Dock drag-and-drop, and QuickZipActionRouter UI intents into SwiftUI windows.
@MainActor
final class AppIncomingFileRouter {
    static let shared = AppIncomingFileRouter()

    private var activeModels: [UUID: ArchiveWindowModel] = [:]
    private var pendingBrowseURLs: [URL] = []
    var openNewWindowAction: (() -> Void)?

    var primaryModel: ArchiveWindowModel? {
        activeModels.values.first
    }

    private init() {}

    func register(_ model: ArchiveWindowModel) {
        activeModels[model.windowID] = model
        if !pendingBrowseURLs.isEmpty {
            let queued = pendingBrowseURLs
            pendingBrowseURLs.removeAll()
            routeFiles(queued, into: model)
        }
    }

    func unregister(windowID: UUID) {
        activeModels.removeValue(forKey: windowID)
    }

    func routeExternalOpen(urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let model = activeModels.values.first {
            routeFiles(urls, into: model)
            MainWindowPresenter.shared.show(section: QuickZipSettingsStore.shared.selectedSection)
            return
        }
        pendingBrowseURLs.append(contentsOf: urls)
        openNewWindowAction?()
        NSApp.activate(ignoringOtherApps: true)
    }

    func openArchiveInPrimaryWindow(_ url: URL) {
        QuickZipSettingsStore.shared.selectedSection = .browser
        if let model = activeModels.values.first {
            model.openArchive(at: url)
            MainWindowPresenter.shared.show(section: .browser)
            return
        }
        pendingBrowseURLs.append(url)
        openNewWindowAction?()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func routeFiles(_ urls: [URL], into model: ArchiveWindowModel) {
        if urls.count == 1, QuickZipConstants.isArchiveURL(urls[0]) {
            QuickZipSettingsStore.shared.selectedSection = .browser
            model.openArchive(at: urls[0])
        } else {
            QuickZipSettingsStore.shared.pendingCompressInputs = urls
            QuickZipSettingsStore.shared.selectedSection = .compress
        }
    }
}

/// Manages the primary QuickZip workbench window directly via AppKit so:
/// 1. Silent `quickzip://` or login-item background launches NEVER flash or create a window.
/// 2. Foreground intents (`browseArchive`, `compressCustom`, `openSettings`, Menu Bar button, Finder Open With)
///    present the window deterministically on cold start with zero SwiftUI scene race conditions.
/// 3. Closing the window releases the view hierarchy to keep idle Menu Bar memory minimal.
@MainActor
final class MainWindowPresenter: NSObject, NSWindowDelegate {
    static let shared = MainWindowPresenter()

    static let topBarHeight: CGFloat = 48
    static let trafficLightLeading: CGFloat = 16

    private var window: NSWindow?
    private var titlebarObservers: [NSObjectProtocol] = []
    private var isAligningTrafficLights = false

    private override init() {
        super.init()
    }

    func show(section: MainNavSection? = nil) {
        if let section {
            QuickZipSettingsStore.shared.selectedSection = section
        }

        if let existing = window {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            alignTrafficLights(for: existing)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: MainWindowHostView().frame(minWidth: 880, minHeight: 580))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "快捷压缩 · QuickZip"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = false
        win.minSize = NSSize(width: 880, height: 580)
        win.contentViewController = hosting
        win.isReleasedWhenClosed = false
        win.delegate = self

        switch QuickSuiteThemeStore.shared.appearanceMode {
        case .light: win.appearance = NSAppearance(named: .aqua)
        case .dark: win.appearance = NSAppearance(named: .darkAqua)
        case .system: win.appearance = nil
        }

        if !win.setFrameAutosaveName("QuickZipMainWindow") {
            win.center()
        } else if win.frame.width < 880 || win.frame.height < 580 {
            win.setContentSize(NSSize(width: 980, height: 660))
            win.center()
        }

        self.window = win
        installTrafficLightObservers(for: win)
        win.makeKeyAndOrderFront(nil)
        alignTrafficLights(for: win)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func installTrafficLightObservers(for win: NSWindow) {
        removeTitlebarObservers()
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didExitFullScreenNotification,
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: win, queue: .main) { [weak self, weak win] _ in
                guard let self, let win else { return }
                Task { @MainActor in
                    self.alignTrafficLights(for: win)
                }
            }
            titlebarObservers.append(token)
        }
        if let container = win.standardWindowButton(.closeButton)?.superview?.superview {
            container.postsFrameChangedNotifications = true
            let token = center.addObserver(forName: NSView.frameDidChangeNotification, object: container, queue: .main) { [weak self, weak win] _ in
                guard let self, let win else { return }
                Task { @MainActor in
                    self.alignTrafficLights(for: win)
                }
            }
            titlebarObservers.append(token)
        }
    }

    private func removeTitlebarObservers() {
        let center = NotificationCenter.default
        for token in titlebarObservers {
            center.removeObserver(token)
        }
        titlebarObservers.removeAll()
    }

    /// Keeps macOS traffic lights strictly coaxial with the 48 pt topbar (`centerY = 24 pt`).
    func alignTrafficLights(for win: NSWindow) {
        guard !isAligningTrafficLights,
              !win.styleMask.contains(.fullScreen),
              let close = win.standardWindowButton(.closeButton),
              let tbView = close.superview,
              let container = tbView.superview else { return }

        isAligningTrafficLights = true
        defer { isAligningTrafficLights = false }

        let barH = Self.topBarHeight
        let targetContainer = NSRect(x: 0, y: win.frame.height - barH, width: win.frame.width, height: barH)
        if container.frame != targetContainer {
            container.frame = targetContainer
        }
        let targetTB = NSRect(x: 0, y: 0, width: targetContainer.width, height: barH)
        if tbView.frame != targetTB {
            tbView.frame = targetTB
        }
        let pitch: CGFloat = close.frame.width >= 14 ? 23 : 20
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (idx, kind) in buttons.enumerated() {
            guard let btn = win.standardWindowButton(kind) else { continue }
            let targetOrigin = NSPoint(
                x: Self.trafficLightLeading + CGFloat(idx) * pitch,
                y: round((barH - btn.frame.height) / 2.0)
            )
            if btn.frame.origin != targetOrigin {
                btn.setFrameOrigin(targetOrigin)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        removeTitlebarObservers()
        closing.contentViewController = nil
        window = nil
    }
}

final class QuickZipAppDelegate: NSObject, NSApplicationDelegate {
    let serviceProvider = QuickZipSystemServiceProvider()
    private var launchedViaExternalEvent = false
    private var launchedAsLoginItem = false
    private var finishedLaunching = false
    private var pendingURLs: [URL] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        if let appleEvent = NSAppleEventManager.shared().currentAppleEvent {
            // kAEGetURL ('GURL') or kAEOpenDocuments ('odoc')
            if appleEvent.eventID == 0x4755524c || appleEvent.eventID == 0x6f646f63 {
                launchedViaExternalEvent = true
            }
            // Detect macOS login-item silent startup ('oapp' + keyAEPropData == 'litm')
            if appleEvent.eventID == 0x6f617070,
               let propData = appleEvent.paramDescriptor(forKeyword: 0x70726474), // keyAEPropData
               propData.enumCodeValue == 0x6c69746d { // keyAELaunchedAsLogInItem
                launchedAsLoginItem = true
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--background") {
            launchedAsLoginItem = true
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = QuickZipSettingsStore.shared
        if !settings.preferences.showInDock && !P3VerificationDriver.isEnabled {
            NSApp.setActivationPolicy(.accessory)
        }
        NSApp.servicesProvider = serviceProvider
        NSUpdateDynamicServices()

        Task { @MainActor in
            wireGlobalRouters()
            QuickZipActionRouter.shared.startListening()
            QuickZipUpdateManager.shared.triggerStartupCheckIfNeeded()
            finishedLaunching = true

            if !pendingURLs.isEmpty {
                let urls = pendingURLs
                pendingURLs.removeAll()
                processIncomingURLs(urls)
            } else if P3VerificationDriver.isEnabled || (!launchedViaExternalEvent && !launchedAsLoginItem) {
                MainWindowPresenter.shared.show(section: .browser)
            }
        }

        // Deferred orphaned staging & preview cleanup so cold launch stays instant
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            SecurityScopedBookmarkStore.shared.cleanupOrphanedStagingOnStartup()
            DispatchQueue.global(qos: .utility).async {
                ArchivePreviewService.cleanupOrphanedPreviewDirectories()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            QuickLookPreviewCoordinator.shared.closePanel(cleanupOwner: true)
            AppIncomingFileRouter.shared.primaryModel?.previewService.cleanupSession()
        }
        ArchivePreviewService.cleanupOrphanedPreviewDirectories(forceIgnorePID: true)
    }

    @MainActor
    private func wireGlobalRouters() {
        AppIncomingFileRouter.shared.openNewWindowAction = {
            MainWindowPresenter.shared.show()
        }

        let router = QuickZipActionRouter.shared
        router.onPresentMainWindow = { section in
            MainWindowPresenter.shared.show(section: section)
        }
        router.onOpenArchiveInBrowser = { url in
            AppIncomingFileRouter.shared.openArchiveInPrimaryWindow(url)
        }
        router.onStartCustomCompress = { urls in
            QuickZipSettingsStore.shared.pendingCompressInputs = urls
            MainWindowPresenter.shared.show(section: .compress)
        }

        serviceProvider.onReceiveURLs = { urls in
            AppIncomingFileRouter.shared.routeExternalOpen(urls: urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor in
            MainWindowPresenter.shared.show()
        }
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Task { @MainActor in
            QuickZipSettingsStore.shared.refreshIntegrationStatus()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            if !finishedLaunching {
                pendingURLs.append(contentsOf: urls)
                return
            }
            processIncomingURLs(urls)
        }
    }

    @MainActor
    private func processIncomingURLs(_ urls: [URL]) {
        var fileURLs: [URL] = []

        for url in urls {
            if url.scheme?.lowercased() == QuickZipConstants.urlScheme {
                _ = QuickZipActionRouter.shared.handleIncomingURL(url)
            } else if url.isFileURL {
                fileURLs.append(url)
            }
        }

        if !fileURLs.isEmpty {
            AppIncomingFileRouter.shared.routeExternalOpen(urls: fileURLs)
        }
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

    @State private var settings = QuickZipSettingsStore.shared
    @State private var coordinator = GlobalArchiveTaskCoordinator.shared
    @State private var updateManager = QuickZipUpdateManager.shared

    var body: some Scene {
        MenuBarExtra(
            "快捷压缩",
            systemImage: coordinator.isEngineBusy ? "archivebox.fill" : "archivebox",
            isInserted: Binding(
                get: { settings.preferences.showMenuBarIcon },
                set: { newValue in
                    guard newValue != settings.preferences.showMenuBarIcon else { return }
                    settings.setShowMenuBarIcon(newValue)
                }
            )
        ) {
            MenuBarPanelView(
                settings: settings,
                coordinator: coordinator,
                updateManager: updateManager,
                onOpenMainWindow: { section in
                    MainWindowPresenter.shared.show(section: section)
                },
                onOpenArchiveViaPanel: {
                    MainWindowPresenter.shared.show(section: .browser)
                    openArchiveViaSystemPanel()
                },
                onQuickCompressFilesViaPanel: {
                    MainWindowPresenter.shared.show(section: .compress)
                    pickFilesToCompressViaSystemPanel()
                }
            )
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L10n.text("about.title")) {
                    MainWindowPresenter.shared.show(section: .settings)
                }
                Button("检查更新…") {
                    MainWindowPresenter.shared.show(section: .settings)
                    Task {
                        await updateManager.checkForUpdates(silent: false)
                    }
                }
            }

            CommandGroup(after: .appSettings) {
                Button("偏好设置…") {
                    MainWindowPresenter.shared.show(section: .settings)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .newItem) {
                Button("快捷压缩") {
                    MainWindowPresenter.shared.show(section: .compress)
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(coordinator.isEngineBusy)

                Button("打开压缩包…") {
                    MainWindowPresenter.shared.show(section: .browser)
                    if let model = AppIncomingFileRouter.shared.primaryModel {
                        model.presentOpenPanel()
                    } else {
                        openArchiveViaSystemPanel()
                    }
                }
                .keyboardShortcut("o", modifiers: .command)

                Divider()

                Button(L10n.text("toolbar.extract_all")) {
                    AppIncomingFileRouter.shared.primaryModel?.presentExtractSheet(preferSelected: false)
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!(AppIncomingFileRouter.shared.primaryModel?.canExtract ?? false) || coordinator.isEngineBusy)

                Button(L10n.text("toolbar.extract_selected")) {
                    AppIncomingFileRouter.shared.primaryModel?.presentExtractSheet(preferSelected: true)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!(AppIncomingFileRouter.shared.primaryModel?.canExtractSelected ?? false) || coordinator.isEngineBusy)

                Button("快速预览所选文件") {
                    AppIncomingFileRouter.shared.primaryModel?.quickLookPreview(toggleIfSame: true)
                }
                .keyboardShortcut("y", modifiers: .command)
                .disabled(!(AppIncomingFileRouter.shared.primaryModel?.canExtract ?? false))
            }

            CommandMenu("视图导航") {
                Button("归档浏览") { MainWindowPresenter.shared.show(section: .browser) }
                    .keyboardShortcut("1", modifiers: .command)
                Button("快捷压缩") { MainWindowPresenter.shared.show(section: .compress) }
                    .keyboardShortcut("2", modifiers: .command)
                Button("右键与联动") { MainWindowPresenter.shared.show(section: .integration) }
                    .keyboardShortcut("3", modifiers: .command)
                Button("设置") { MainWindowPresenter.shared.show(section: .settings) }
                    .keyboardShortcut("4", modifiers: .command)
            }

            CommandGroup(after: .sidebar) {
                Menu(L10n.text("menu.view.encoding")) {
                    ForEach(FilenameEncoding.allCases, id: \.self) { enc in
                        Button {
                            AppIncomingFileRouter.shared.primaryModel?.switchEncoding(enc)
                        } label: {
                            if AppIncomingFileRouter.shared.primaryModel?.selectedEncoding == enc {
                                Label(L10n.encodingDisplayName(enc), systemImage: "checkmark")
                            } else {
                                Text(L10n.encodingDisplayName(enc))
                            }
                        }
                    }
                }
                .disabled(!(AppIncomingFileRouter.shared.primaryModel?.canChangeEncoding ?? false))
            }
        }
    }

    private func openArchiveViaSystemPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            AppIncomingFileRouter.shared.openArchiveInPrimaryWindow(url)
        }
    }

    private func pickFilesToCompressViaSystemPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            settings.pendingCompressInputs = panel.urls
        }
    }
}
