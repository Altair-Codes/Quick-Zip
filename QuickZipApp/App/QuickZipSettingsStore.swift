import AppKit
import ArchiveCore
import Foundation
import Observation
import ServiceManagement

enum MainNavSection: String, CaseIterable, Identifiable {
    case browser
    case compress
    case integration
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .browser: return "归档浏览"
        case .compress: return "快捷压缩"
        case .integration: return "右键与联动"
        case .settings: return "设置"
        }
    }

    var systemImage: String {
        switch self {
        case .browser: return "archivebox"
        case .compress: return "doc.badge.plus"
        case .integration: return "cursorarrow.click.2"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
@Observable
final class QuickZipSettingsStore {
    static let shared = QuickZipSettingsStore()

    @ObservationIgnored let sharedStore = QuickZipSharedStore()

    var preferences: QuickZipPreferences
    var recentActivities: [RecentArchiveActivity] = []
    var finderExtensionEnabled: Bool? = nil
    var quickExtensionsStatus = QuickExtensionsLinkageStatus(
        isInstalled: false,
        appPath: nil,
        isLinkageEnabledInQuickExtensions: false
    )
    var hasSavedKeychainPassword: Bool = false
    var statusBannerMessage: String? = nil
    var statusBannerIsError: Bool = false
    var selectedSection: MainNavSection = .browser
    var pendingCompressInputs: [URL] = []

    @ObservationIgnored private var statusDismissWorkItem: DispatchWorkItem?
    @ObservationIgnored private var externalConfigObserver: NSObjectProtocol?

    private init() {
        let loaded = sharedStore.readPreferences()
        self.preferences = loaded
        self.recentActivities = sharedStore.readRecentHistory()
        self.hasSavedKeychainPassword = KeychainPasswordStore.hasSavedPassword()
        refreshIntegrationStatus()

        externalConfigObserver = DistributedNotificationCenter.default().addObserver(
            forName: QuickZipConstants.quickExtensionsConfigUpdatedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshIntegrationStatus()
            }
        }
    }

    // MARK: - Typed Engine Accessors

    var defaultFormat: WritableArchiveFormat {
        WritableArchiveFormat(rawValue: preferences.defaultFormatRaw) ?? .zip
    }

    var defaultCompressionLevel: CompressionLevel {
        CompressionLevel(rawValue: preferences.defaultLevelRaw) ?? .standard
    }

    var defaultEncryption: ArchiveWriteEncryption {
        ArchiveWriteEncryption(rawValue: preferences.defaultEncryptionRaw) ?? .aes256
    }

    var engineConfig: ArchiveEngineConfig {
        let mib = max(128, min(preferences.decoderMemoryLimitMiB, 1024))
        return ArchiveEngineConfig(
            decoderMemoryLimitBytes: UInt64(mib) * 1024 * 1024,
            ioBufferSize: ArchiveEngineConfig.defaultIOBufferSize
        )
    }

    var resourceBudget: ResourceBudget {
        let gib = max(4, min(preferences.maxExpandedSizeGiB, 128))
        let limitBytes = UInt64(gib) * 1024 * 1024 * 1024
        return ResourceBudget(
            maxEntries: ResourceBudget.default.maxEntries,
            maxDirectoryDepth: ResourceBudget.default.maxDirectoryDepth,
            maxTotalWrittenBytes: limitBytes,
            maxDeclaredLogicalBytes: limitBytes,
            minFreeSpaceReserveBytes: ResourceBudget.default.minFreeSpaceReserveBytes
        )
    }

    var defaultSplitByteLimit: UInt64? {
        preferences.defaultSplitPreset.byteLimit(customMB: preferences.customSplitSizeMB)
    }

    // MARK: - Persistence & System Application

    func persistPreferences(notifyExtension: Bool = true) {
        do {
            try sharedStore.writePreferencesAtomically(preferences)
            if notifyExtension {
                DistributedNotificationCenter.default().postNotificationName(
                    QuickZipConstants.configUpdatedNotification,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
            }
        } catch {
            showBanner("保存设置失败：\(error.localizedDescription)", isError: true)
        }
    }

    func setShowInDock(_ show: Bool, keepWindowFront: Bool = true) {
        preferences.showInDock = show
        persistPreferences(notifyExtension: false)
        applyDockVisibility(show, keepWindowFront: keepWindowFront)
    }

    func applyDockVisibility(_ show: Bool, keepWindowFront: Bool) {
        let policy: NSApplication.ActivationPolicy = show ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
        if keepWindowFront {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func setShowMenuBarIcon(_ show: Bool) {
        preferences.showMenuBarIcon = show
        persistPreferences(notifyExtension: false)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        preferences.launchAtLogin = enabled
        if #available(macOS 13.0, *) {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                showBanner("开机启动设置未生效（需将应用放入「应用程序」文件夹后生效）。", isError: true)
                preferences.launchAtLogin = (SMAppService.mainApp.status == .enabled)
            }
        }
        persistPreferences(notifyExtension: false)
    }

    func saveDefaultKeychainPassword(_ password: String) {
        if KeychainPasswordStore.savePassword(password) {
            hasSavedKeychainPassword = KeychainPasswordStore.hasSavedPassword()
            showBanner(hasSavedKeychainPassword ? "默认加密密码已安全保存至 macOS 钥匙串。" : "已清除默认加密密码。", isError: false)
        } else {
            showBanner("保存密码至钥匙串失败。", isError: true)
        }
    }

    func clearDefaultKeychainPassword() {
        KeychainPasswordStore.deletePassword()
        hasSavedKeychainPassword = false
        if preferences.quickCompressPasswordMode == .useDefaultKeychainPassword {
            preferences.quickCompressPasswordMode = .noPassword
            persistPreferences()
        }
        showBanner("已从钥匙串移除默认压缩密码。", isError: false)
    }

    func recordRecentActivity(_ activity: RecentArchiveActivity) {
        sharedStore.appendRecentActivity(activity)
        recentActivities = sharedStore.readRecentHistory()
    }

    func clearRecentHistory() {
        sharedStore.clearRecentHistory()
        recentActivities = []
    }

    func showBanner(_ message: String, isError: Bool = false) {
        statusDismissWorkItem?.cancel()
        statusBannerMessage = message
        statusBannerIsError = isError
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.statusBannerMessage = nil
            }
        }
        statusDismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 5.0 : 3.2), execute: item)
    }

    func dismissBanner() {
        statusDismissWorkItem?.cancel()
        statusBannerMessage = nil
    }

    // MARK: - Extension & QuickExtensions Linkage Detection

    func refreshIntegrationStatus() {
        let qeAppURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: QuickZipConstants.quickExtensionsBundleIdentifier)
            ?? [
                "/Applications/QuickExtensions.app",
                "\(QuickZipSharedStore.realUserHomeURL().path)/Applications/QuickExtensions.app",
            ].map { URL(fileURLWithPath: $0) }.first { FileManager.default.fileExists(atPath: $0.path) }

        let linkageEnabled = (qeAppURL != nil) && sharedStore.isQuickZipLinkageEnabledInQuickExtensions()
        quickExtensionsStatus = QuickExtensionsLinkageStatus(
            isInstalled: qeAppURL != nil,
            appPath: qeAppURL?.path,
            isLinkageEnabledInQuickExtensions: linkageEnabled
        )

        if #available(macOS 13.0, *) {
            preferences.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let enabled = Self.queryFinderExtensionEnabled()
            Task { @MainActor in
                self?.finderExtensionEnabled = enabled
            }
        }
    }

    private nonisolated static func queryFinderExtensionEnabled() -> Bool? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        proc.arguments = ["-m", "-v", "-i", QuickZipConstants.finderExtensionBundleIdentifier]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let text = String(data: data, encoding: .utf8) ?? ""
            for line in text.split(separator: "\n") {
                if line.contains(QuickZipConstants.finderExtensionBundleIdentifier) {
                    return line.trimmingCharacters(in: .whitespaces).hasPrefix("+")
                }
            }
            return false
        } catch {
            return nil
        }
    }

    func openFinderExtensionSettings() {
        // Attempt to register bundled plug-in first so macOS System Settings displays it immediately
        if let plugInsURL = Bundle.main.builtInPlugInsURL {
            let extURL = plugInsURL.appendingPathComponent("QuickZipFinder.appex")
            if FileManager.default.fileExists(atPath: extURL.path) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
                proc.arguments = ["-a", extURL.path]
                try? proc.run()
                proc.waitUntilExit()
            }
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences?Extensions") {
            NSWorkspace.shared.open(url)
        }
    }

    func openQuickExtensionsApp() {
        if let path = quickExtensionsStatus.appPath {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
        } else if let url = URL(string: QuickZipConstants.quickExtensionsReleasesURL) {
            NSWorkspace.shared.open(url)
        }
    }

    var effectiveIntegrationBadgeText: String {
        if quickExtensionsStatus.isInstalled && quickExtensionsStatus.isLinkageEnabledInQuickExtensions && preferences.finderMode == .autoYieldToQuickExtensions {
            return "已联动快捷扩展"
        }
        if finderExtensionEnabled == true && preferences.finderMode != .disabled {
            return "Finder 扩展已启用"
        }
        return "右键扩展未启用"
    }

    var isEffectiveIntegrationActive: Bool {
        if quickExtensionsStatus.isInstalled && quickExtensionsStatus.isLinkageEnabledInQuickExtensions && preferences.finderMode == .autoYieldToQuickExtensions {
            return true
        }
        return finderExtensionEnabled == true && preferences.finderMode != .disabled
    }
}
