import Cocoa
import FinderSync

private final class CapturedZipAction: NSObject {
    let action: QuickZipActionKind
    let targetPaths: [String]
    let containerPath: String?

    init(action: QuickZipActionKind, targetPaths: [String], containerPath: String?) {
        self.action = action
        self.targetPaths = targetPaths
        self.containerPath = containerPath
    }
}

final class QuickZipFinderSyncController: FIFinderSync {
    private let store = QuickZipSharedStore()
    private lazy var queue = QuickZipHandoffQueue(store: store)
    private var preferences: QuickZipPreferences = QuickZipPreferences()
    private var lastSettingsMtime: Date?
    private var observerTokens: [NSObjectProtocol] = []
    private var tagPayloads: [Int: CapturedZipAction] = [:]
    private var nextTag = 1

    override init() {
        super.init()
        reloadSettings(force: true)

        let dnc = DistributedNotificationCenter.default()
        observerTokens.append(dnc.addObserver(
            forName: QuickZipConstants.configUpdatedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reloadSettings(force: true)
        })
        observerTokens.append(dnc.addObserver(
            forName: QuickZipConstants.quickExtensionsConfigUpdatedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reloadSettings(force: true)
        })

        let wsnc = NSWorkspace.shared.notificationCenter
        observerTokens.append(wsnc.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyObservedDirectories()
        })
        observerTokens.append(wsnc.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyObservedDirectories()
        })
    }

    deinit {
        let dnc = DistributedNotificationCenter.default()
        let wsnc = NSWorkspace.shared.notificationCenter
        for token in observerTokens {
            dnc.removeObserver(token)
            wsnc.removeObserver(token)
        }
    }

    private func reloadSettings(force: Bool) {
        let mtime = store.settingsModificationDate()
        if !force, let mtime, let lastSettingsMtime, mtime <= lastSettingsMtime {
            return
        }
        preferences = store.readPreferences()
        lastSettingsMtime = mtime
        applyObservedDirectories()
    }

    private func applyObservedDirectories() {
        var urls: Set<URL> = [URL(fileURLWithPath: "/", isDirectory: true)]
        if preferences.finderScopeMode == .systemAndExternal {
            let volumesDir = URL(fileURLWithPath: "/Volumes", isDirectory: true)
            if let mounted = try? FileManager.default.contentsOfDirectory(
                at: volumesDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                for vol in mounted {
                    urls.insert(vol)
                }
            }
        }
        FIFinderSyncController.default().directoryURLs = urls
    }

    private var isEnglishLocale: Bool {
        switch preferences.language {
        case .en: return true
        case .zhHans: return false
        case .system:
            return (Locale.preferredLanguages.first?.lowercased() ?? "zh-hans").hasPrefix("en")
        }
    }

    private var brandTitle: String {
        isEnglishLocale ? "QuickZip" : "快捷压缩"
    }

    override var toolbarItemName: String { brandTitle }

    override var toolbarItemToolTip: String {
        isEnglishLocale ? "QuickZip archive actions" : "快捷压缩与解压操作"
    }

    override var toolbarItemImage: NSImage {
        NSImage(systemSymbolName: "archivebox", accessibilityDescription: brandTitle)
            ?? NSImage(named: NSImage.actionTemplateName)
            ?? NSImage()
    }

    private func shouldYieldToQuickExtensions() -> Bool {
        switch preferences.finderMode {
        case .disabled:
            return true
        case .alwaysStandalone:
            return false
        case .autoYieldToQuickExtensions:
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: QuickZipConstants.quickExtensionsBundleIdentifier) != nil else {
                return false
            }
            return store.isQuickZipLinkageEnabledInQuickExtensions()
        }
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        reloadSettings(force: false)
        if shouldYieldToQuickExtensions() {
            return nil
        }

        tagPayloads.removeAll(keepingCapacity: true)
        nextTag = 1

        let controller = FIFinderSyncController.default()
        let selectedURLs = controller.selectedItemURLs() ?? []
        let targetedURL = controller.targetedURL()

        let effectiveURLs: [URL]
        if !selectedURLs.isEmpty {
            effectiveURLs = selectedURLs
        } else if menuKind == .contextualMenuForItems, let targetedURL {
            effectiveURLs = [targetedURL]
        } else {
            effectiveURLs = []
        }

        guard !effectiveURLs.isEmpty else {
            return nil
        }

        let targetPaths = effectiveURLs.map(\.path)
        let containerPath = effectiveURLs.first?.deletingLastPathComponent().path ?? targetedURL?.path
        let allArchives = effectiveURLs.allSatisfy { QuickZipConstants.isArchiveURL($0) }
        let singleArchive = (effectiveURLs.count == 1) && allArchives
        let actions = preferences.menuActions
        let en = isEnglishLocale

        var builtItems: [NSMenuItem] = []

        if allArchives {
            if actions.extractHere {
                builtItems.append(makeItem(
                    title: en ? "Extract Here" : "解压到当前文件夹",
                    symbolName: "arrow.down.to.line",
                    payload: CapturedZipAction(action: .extractHere, targetPaths: targetPaths, containerPath: containerPath)
                ))
            }
            if actions.extractToSubfolder {
                let stem = extractStemPreview(for: effectiveURLs.first!)
                let title = singleArchive
                    ? (en ? "Extract to \"\(stem)/\"" : "解压到「\(stem)/」")
                    : (en ? "Extract Each to Subfolder" : "解压到同名文件夹")
                builtItems.append(makeItem(
                    title: title,
                    symbolName: "folder.badge.plus",
                    payload: CapturedZipAction(action: .extractToSubfolder, targetPaths: targetPaths, containerPath: containerPath)
                ))
            }
            if actions.extractToFolder {
                builtItems.append(makeItem(
                    title: en ? "Extract to Other Folder…" : "解压到其他文件夹…",
                    symbolName: "folder",
                    payload: CapturedZipAction(action: .extractToFolder, targetPaths: targetPaths, containerPath: containerPath)
                ))
            }
            if singleArchive && actions.browseArchive {
                builtItems.append(makeItem(
                    title: en ? "Browse in QuickZip" : "在快捷压缩中浏览",
                    symbolName: "eye",
                    payload: CapturedZipAction(action: .browseArchive, targetPaths: targetPaths, containerPath: containerPath)
                ))
            }
        }

        var compressItems: [NSMenuItem] = []
        if actions.compressHere {
            compressItems.append(makeItem(
                title: en ? "Compress Here" : "压缩到此文件夹",
                symbolName: "archivebox",
                payload: CapturedZipAction(action: .compressHere, targetPaths: targetPaths, containerPath: containerPath)
            ))
        }
        if actions.compressToFolder {
            compressItems.append(makeItem(
                title: en ? "Compress to Other Folder…" : "压缩到其他文件夹…",
                symbolName: "folder.badge.gearshape",
                payload: CapturedZipAction(action: .compressToFolder, targetPaths: targetPaths, containerPath: containerPath)
            ))
        }
        if actions.compressCustom {
            compressItems.append(makeItem(
                title: en ? "Custom Compress (Password / Split)…" : "自定义压缩（密码 / 分卷）…",
                symbolName: "slider.horizontal.3",
                payload: CapturedZipAction(action: .compressCustom, targetPaths: targetPaths, containerPath: containerPath)
            ))
        }

        if !builtItems.isEmpty && !compressItems.isEmpty {
            builtItems.append(.separator())
        }
        builtItems.append(contentsOf: compressItems)

        guard !builtItems.isEmpty else { return nil }

        let rootMenu = NSMenu(title: brandTitle)
        if preferences.groupContextMenuInSubmenu && builtItems.count > 1 {
            let groupItem = NSMenuItem(title: brandTitle, action: nil, keyEquivalent: "")
            groupItem.image = symbolIcon("archivebox.fill")
            let sub = NSMenu(title: brandTitle)
            builtItems.forEach { sub.addItem($0) }
            groupItem.submenu = sub
            rootMenu.addItem(groupItem)
        } else {
            builtItems.forEach { rootMenu.addItem($0) }
        }
        return rootMenu
    }

    private func makeItem(title: String, symbolName: String, payload: CapturedZipAction) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(handleAction(_:)), keyEquivalent: "")
        item.target = self
        item.image = symbolIcon(symbolName)
        let tag = nextTag
        nextTag += 1
        item.tag = tag
        tagPayloads[tag] = payload
        item.representedObject = payload
        return item
    }

    private func symbolIcon(_ name: String) -> NSImage? {
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        img.isTemplate = true
        return img
    }

    private func extractStemPreview(for url: URL) -> String {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        let baseName: String
        if lower.count > 4 {
            let suffixStart = lower.index(lower.endIndex, offsetBy: -4)
            let tail = lower[suffixStart...]
            if tail.first == ".", tail.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) {
                baseName = String(name[..<suffixStart])
            } else {
                baseName = name
            }
        } else {
            baseName = name
        }
        let lowerBase = baseName.lowercased()
        for suffix in [".tar.gz", ".tar.xz", ".tar.bz2", ".tgz", ".txz", ".tbz2", ".zip", ".7z", ".rar", ".tar", ".gz", ".xz", ".bz2"] {
            if lowerBase.hasSuffix(suffix) && baseName.count > suffix.count {
                let stem = String(baseName.dropLast(suffix.count))
                return stem.count > 24 ? String(stem.prefix(24)) + "…" : stem
            }
        }
        return baseName.count > 24 ? String(baseName.prefix(24)) + "…" : baseName
    }

    @objc private func handleAction(_ sender: NSMenuItem) {
        let payload = tagPayloads[sender.tag] ?? (sender.representedObject as? CapturedZipAction)
        guard let payload else { return }

        let cmd = QuickZipHandoffCommand(
            action: payload.action,
            targetPaths: payload.targetPaths,
            containerPath: payload.containerPath,
            source: "quickzipFinder"
        )
        do {
            try queue.enqueue(cmd)
        } catch {
            return
        }

        DistributedNotificationCenter.default().postNotificationName(
            QuickZipConstants.handoffRequestedNotification,
            object: cmd.requestId,
            userInfo: nil,
            deliverImmediately: true
        )

        var components = URLComponents()
        components.scheme = QuickZipConstants.urlScheme
        components.host = QuickZipConstants.handoffHost
        components.queryItems = [URLQueryItem(name: "id", value: cmd.requestId)]
        guard let handoffURL = components.url else { return }

        let openSilently = {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = (payload.action == .browseArchive || payload.action == .compressCustom || payload.action == .openSettings)
            config.hides = !config.activates
            NSWorkspace.shared.open(handoffURL, configuration: config, completionHandler: nil)
        }

        let hostRunning = !NSRunningApplication.runningApplications(
            withBundleIdentifier: QuickZipConstants.hostBundleIdentifier
        ).isEmpty

        if hostRunning {
            let reqId = cmd.requestId
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard self?.queue.isRequestPending(requestId: reqId) == true else { return }
                openSilently()
            }
        } else {
            openSilently()
        }
    }
}
