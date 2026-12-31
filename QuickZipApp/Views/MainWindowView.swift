import AppKit
import ArchiveCore
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowHostView: View {
    @State private var model = ArchiveWindowModel()
    @State private var themeStore = QuickSuiteThemeStore.shared
    @Environment(\.colorScheme) private var systemColorScheme

    private var preferredScheme: ColorScheme? {
        themeStore.preferredColorScheme(debugOverride: model.debugColorSchemeOverride)
    }

    private var effectiveColorScheme: ColorScheme {
        themeStore.resolvedColorScheme(
            systemScheme: systemColorScheme,
            debugOverride: model.debugColorSchemeOverride
        )
    }

    var body: some View {
        let palette = themeStore.palette(for: effectiveColorScheme)
        MainWindowView(
            model: model,
            settings: QuickZipSettingsStore.shared,
            busyState: GlobalArchiveTaskCoordinator.shared.busyState,
            coordinator: GlobalArchiveTaskCoordinator.shared,
            updateManager: QuickZipUpdateManager.shared,
            themeStore: themeStore,
            effectiveColorScheme: effectiveColorScheme
        )
        .environment(\.quickSuitePalette, palette)
        .tint(palette.accent)
        .preferredColorScheme(preferredScheme)
        .focusedSceneValue(\.archiveWindowModel, model)
        .background(
            WindowAppearanceSyncView(colorScheme: preferredScheme)
        )
        .background(
            WindowLifecycleBridge(windowID: model.windowID) {
                AppIncomingFileRouter.shared.unregister(windowID: model.windowID)
                model.closeArchiveSession()
                GlobalArchiveTaskCoordinator.shared.windowDidClose(model.windowID)
            }
        )
        .onAppear {
            AppIncomingFileRouter.shared.register(model)
            P3VerificationDriver.shared.attachIfEnabled(model: model)
        }
    }
}

/// Harmonized macOS 26 Liquid Glass dual-mode workbench:
/// - 48 pt transparent topbar strictly coaxial with macOS traffic lights (`centerY = 24 pt`)
/// - Floating frosted glass sidebar card (`8 pt` inset, `14 pt` continuous radius) with spring nav slider
/// - Prominent bottom-left `gearshape` settings button with update indicator dot
/// - High-contrast content canvas & archive browser + bottom-centered Dynamic Island capsules.
struct MainWindowView: View {
    @Bindable var model: ArchiveWindowModel
    @Bindable var settings: QuickZipSettingsStore
    @Bindable var busyState: EngineBusyState
    let coordinator: GlobalArchiveTaskCoordinator
    @Bindable var updateManager: QuickZipUpdateManager
    @Bindable var themeStore: QuickSuiteThemeStore
    let effectiveColorScheme: ColorScheme

    @State private var isRootFolderExpanded = true
    @State private var isWindowDropTargeted = false
    @State private var isGearHovered = false
    @Namespace private var navSliderNamespace

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
    }

    private var preferredScheme: ColorScheme? {
        themeStore.preferredColorScheme(debugOverride: model.debugColorSchemeOverride)
    }

    private var isArchiveBrowserActive: Bool {
        model.hasOpenArchive && settings.selectedSection == .browser
    }

    private var isTaskCapsuleVisible: Bool {
        coordinator.capsuleState(for: model.windowID) != nil || coordinator.isBusyForOtherWindow(model.windowID)
    }

    private var topBarCenterTitle: String {
        if settings.selectedSection == .browser, let url = model.archiveURL {
            return url.lastPathComponent
        }
        return settings.selectedSection.title
    }

    private var folderSelectionBinding: Binding<String?> {
        Binding(
            get: { model.selectedFolderPath },
            set: { newValue in
                if let val = newValue {
                    model.selectedFolderPath = val
                }
            }
        )
    }

    private var windowPasswordChallengeBinding: Binding<PendingPasswordChallenge?> {
        Binding(
            get: {
                guard let challenge = coordinator.pendingPasswordChallenge,
                      challenge.ownerWindowID == model.windowID else { return nil }
                return challenge
            },
            set: { newValue in
                if newValue == nil, coordinator.pendingPasswordChallenge?.ownerWindowID == model.windowID {
                    coordinator.cancelPasswordChallenge()
                }
            }
        )
    }

    var body: some View {
        ZStack {
            ambientBackdrop

            VStack(spacing: 0) {
                topBar

                HStack(spacing: 8) {
                    sidebarColumn
                        .frame(width: 196)
                        .frame(maxHeight: .infinity)
                        .quickZipGlassSurface(cornerRadius: QuickSuiteRadii.shell)

                    ZStack(alignment: .bottom) {
                        VStack(spacing: 0) {
                            activeContentView
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            if isArchiveBrowserActive {
                                BottomStatusBarHostView(
                                    windowID: model.windowID,
                                    visibleItemCount: model.visibleRows.count,
                                    selectedCount: model.selectedEntryIDs.count,
                                    isSearching: model.isSearching,
                                    hasOpenArchive: true,
                                    coordinator: coordinator
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            isArchiveBrowserActive ? palette.canvas : Color.clear
                        )
                        .clipShape(RoundedRectangle(cornerRadius: QuickSuiteRadii.shell, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: QuickSuiteRadii.shell, style: .continuous)
                                .strokeBorder(
                                    isArchiveBrowserActive ? palette.border : Color.clear,
                                    lineWidth: isArchiveBrowserActive ? 1 : 0
                                )
                        )

                        if !isArchiveBrowserActive {
                            BottomStatusBarHostView(
                                windowID: model.windowID,
                                visibleItemCount: model.visibleRows.count,
                                selectedCount: model.selectedEntryIDs.count,
                                isSearching: model.isSearching,
                                hasOpenArchive: false,
                                coordinator: coordinator
                            )
                            .padding(.bottom, 14)
                        }

                        if let banner = settings.statusBannerMessage {
                            statusToastBanner(text: banner, isError: settings.statusBannerIsError)
                                .padding(.bottom, (isArchiveBrowserActive || isTaskCapsuleVisible) ? 62 : 14)
                                .transition(dynamicIslandTransition)
                                .zIndex(10)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .animation(
                        reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.22),
                        value: settings.statusBannerMessage
                    )
                    .overlay {
                        if isWindowDropTargeted && isArchiveBrowserActive {
                            RoundedRectangle(cornerRadius: QuickSuiteRadii.shell, style: .continuous)
                                .strokeBorder(palette.accent.opacity(0.70), lineWidth: 2.5)
                                .background(
                                    palette.accent.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: QuickSuiteRadii.shell, style: .continuous)
                                )
                                .allowsHitTesting(false)
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isWindowDropTargeted)
                        }
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 8)
                .padding(.bottom, 8)
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .foregroundStyle(palette.text)
        .onDrop(of: [.fileURL], isTargeted: $isWindowDropTargeted) { providers in
            handleDropProviders(providers)
        }
        .sheet(item: $model.activeSheet) { sheet in
            switch sheet {
            case .newArchive(let initialInputs):
                NewArchiveSheet(
                    windowID: model.windowID,
                    initialInputs: initialInputs,
                    coordinator: coordinator
                )
                .environment(\.quickSuitePalette, palette)
                .tint(palette.accent)
                .preferredColorScheme(preferredScheme)
            case .extract(let preferSelected):
                if let archiveURL = model.archiveURL, let inspection = model.inspection {
                    ExtractSheet(
                        windowID: model.windowID,
                        archiveURL: archiveURL,
                        inspection: inspection,
                        selectedEntryIDs: model.selectedEntryIDs,
                        preferSelected: preferSelected,
                        encoding: model.selectedEncoding,
                        coordinator: coordinator
                    )
                    .environment(\.quickSuitePalette, palette)
                    .tint(palette.accent)
                    .preferredColorScheme(preferredScheme)
                }
            }
        }
        .sheet(item: windowPasswordChallengeBinding) { challenge in
            PasswordSheet(
                archiveName: challenge.archiveURL.lastPathComponent,
                errorMessage: challenge.errorMessage,
                onSubmit: { password in
                    coordinator.submitPassword(password)
                },
                onCancel: {
                    coordinator.cancelPasswordChallenge()
                }
            )
            .environment(\.quickSuitePalette, palette)
            .tint(palette.accent)
            .preferredColorScheme(preferredScheme)
        }
    }

    // MARK: - Ambient Backdrop

    /// Very subtle tonal wash so floating frosted glass sidebar and capsules show crisp depth
    /// without reducing legibility on the main canvas.
    private var ambientBackdrop: some View {
        ZStack {
            palette.canvas

            if !reduceTransparency {
                RadialGradient(
                    colors: [
                        palette.accent.opacity(effectiveColorScheme == .dark ? 0.14 : 0.08),
                        .clear,
                    ],
                    center: .topLeading,
                    startRadius: 20,
                    endRadius: 520
                )

                RadialGradient(
                    colors: [
                        palette.surface.opacity(effectiveColorScheme == .dark ? 0.55 : 0.72),
                        .clear,
                    ],
                    center: .bottomTrailing,
                    startRadius: 40,
                    endRadius: 680
                )
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - 48 pt Coaxial Topbar

    private var topBar: some View {
        ZStack {
            // Centered title pill (strictly coaxial at centerY = 24 pt, hugs short titles & truncates long ones)
            HStack(spacing: 6) {
                Image(systemName: settings.selectedSection == .browser && model.hasOpenArchive ? "doc.zipper" : settings.selectedSection.systemImage)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.accent)
                Text(topBarCenterTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(
                reduceTransparency ? AnyShapeStyle(palette.surface) : AnyShapeStyle(palette.subtleFill),
                in: Capsule()
            )
            .overlay(
                Capsule().strokeBorder(palette.border, lineWidth: 1)
            )
            .padding(.horizontal, 196)
            .allowsHitTesting(false)

            HStack(spacing: 0) {
                // Safe zone for macOS traffic lights (x = 16 .. 76 pt) + compact brand mark
                HStack(spacing: 7) {
                    Image(systemName: "archivebox.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                        .frame(width: 22, height: 22)
                        .background(palette.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: QuickSuiteRadii.sm, style: .continuous))
                    Text("快捷压缩")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                }
                .padding(.leading, 88)

                Spacer(minLength: 16)

                // Right liquid glass capsule action group (height: 32 pt, padding: 2 pt, buttons: 28x28 pt)
                HStack(spacing: 2) {
                    Button {
                        model.presentOpenPanel()
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(QuickTopBarIconButtonStyle())
                    .help("打开压缩包…（⌘O）")
                    .accessibilityLabel("打开压缩包")

                    Button {
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.14)) {
                            settings.selectedSection = .compress
                        }
                    } label: {
                        Image(systemName: "doc.badge.plus")
                    }
                    .buttonStyle(QuickTopBarIconButtonStyle(isActive: settings.selectedSection == .compress))
                    .help("快捷压缩（⌘N）")
                    .accessibilityLabel("快捷压缩")
                    .disabled(busyState.isBusy)

                    Divider()
                        .frame(height: 14)
                        .padding(.horizontal, 1)
                        .opacity(0.45)

                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                            themeStore.toggleLightDark(currentScheme: effectiveColorScheme)
                        }
                    } label: {
                        Image(systemName: effectiveColorScheme == .dark ? "moon.stars.fill" : "sun.max.fill")
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    }
                    .buttonStyle(QuickTopBarIconButtonStyle())
                    .help(themeToggleHelpText)
                    .accessibilityLabel("切换白日或夜晚主题")
                    .contextMenu {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                themeStore.appearanceMode = .light
                            }
                        } label: {
                            if themeStore.appearanceMode == .light {
                                Label("白日模式", systemImage: "checkmark")
                            } else {
                                Label("白日模式", systemImage: "sun.max")
                            }
                        }
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                themeStore.appearanceMode = .dark
                            }
                        } label: {
                            if themeStore.appearanceMode == .dark {
                                Label("夜晚模式", systemImage: "checkmark")
                            } else {
                                Label("夜晚模式", systemImage: "moon.stars")
                            }
                        }
                        Divider()
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                themeStore.resetToSystemAppearance()
                            }
                        } label: {
                            if themeStore.appearanceMode == .system {
                                Label("跟随系统", systemImage: "checkmark")
                            } else {
                                Label("恢复跟随系统", systemImage: "circle.lefthalf.filled")
                            }
                        }
                    }
                }
                .quickZipGlassCapsuleGroup()
                .padding(.trailing, 12)
            }
        }
        .frame(height: 48)
        .frame(maxWidth: .infinity)
    }

    private var themeToggleHelpText: String {
        let current = themeStore.appearanceMode.displayTitle
        return "外观：\(current)（单击秒切白日/夜晚，右键恢复跟随系统）"
    }

    // MARK: - Floating Glass Sidebar

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Primary 4-section navigation with interruptible spring slider
            VStack(alignment: .leading, spacing: 3) {
                ForEach(MainNavSection.allCases) { section in
                    sidebarNavButton(section)
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 8)

            // Contextual archive folder tree (ONLY when browsing an open multi-entry archive)
            if settings.selectedSection == .browser,
               model.hasOpenArchive,
               let rootNode = model.rootFolderNodes.first,
               !(model.inspection?.isSingleFileStream ?? false) {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 1)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)

                Text("当前归档目录")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 4)

                List(selection: folderSelectionBinding) {
                    if let children = rootNode.children, !children.isEmpty {
                        DisclosureGroup(isExpanded: $isRootFolderExpanded) {
                            OutlineGroup(children, children: \.children) { node in
                                Label(node.name, systemImage: "folder")
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .tag(node.id)
                            }
                        } label: {
                            Label(rootNode.name, systemImage: "archivebox")
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                                .tag(rootNode.id)
                        }
                        .tag(rootNode.id)
                    } else {
                        Label(rootNode.name, systemImage: "archivebox")
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .tag(rootNode.id)
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            } else {
                Spacer(minLength: 0)
            }

            // Bottom bar: prominent leftmost gearshape + status indicator + monospaced version
            VStack(alignment: .leading, spacing: 0) {
                Rectangle()
                    .fill(palette.divider)
                    .frame(height: 1)

                HStack(spacing: 6) {
                    Button {
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.14)) {
                            settings.selectedSection = .settings
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: settings.selectedSection == .settings ? "gearshape.fill" : "gearshape")
                                .font(.system(size: 15.5, weight: .medium))
                                .foregroundStyle(
                                    settings.selectedSection == .settings
                                        ? palette.accent
                                        : palette.text.opacity(isGearHovered ? 1.0 : 0.78)
                                )
                                .rotationEffect(.degrees(isGearHovered && !reduceMotion ? 35 : 0))
                                .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.18), value: isGearHovered)
                                .frame(width: 26, height: 26)

                            if updateManager.phase.hasAvailableUpdate {
                                Circle()
                                    .fill(palette.accent)
                                    .frame(width: 6.5, height: 6.5)
                                    .offset(x: -1, y: 2)
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: QuickSuiteRadii.sm, style: .continuous)
                                .fill(isGearHovered ? palette.hoverFill : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isGearHovered = $0 }
                    .help(updateManager.phase.hasAvailableUpdate ? "设置（发现新版本可更新）" : "偏好设置（⌘,）")
                    .accessibilityLabel("设置")

                    Button {
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.14)) {
                            settings.selectedSection = .integration
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(settings.isEffectiveIntegrationActive ? Color.green : Color.orange)
                                .frame(width: 6.5, height: 6.5)
                            Text(settings.effectiveIntegrationBadgeText)
                                .font(.system(size: 11))
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text("v\(appVersion)")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(palette.tertiaryText)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("查看 Finder 右键与快捷扩展联动状态")
                }
                .padding(.horizontal, 8)
                .frame(height: 38)
            }
        }
    }

    private func sidebarNavButton(_ section: MainNavSection) -> some View {
        let isSelected = settings.selectedSection == section
        return Button {
            guard settings.selectedSection != section else { return }
            withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.14)) {
                settings.selectedSection = section
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: section.systemImage)
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 18, alignment: .center)
                Text(section.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if section == .browser && model.hasOpenArchive {
                    Circle()
                        .fill(isSelected ? palette.onAccent : palette.accent)
                        .frame(width: 6, height: 6)
                } else if section == .settings && updateManager.phase.hasAvailableUpdate {
                    Circle()
                        .fill(isSelected ? palette.onAccent : Color.orange)
                        .frame(width: 6, height: 6)
                }
            }
            .foregroundStyle(isSelected ? palette.onAccent : palette.text.opacity(0.86))
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                        .fill(palette.accent)
                        .overlay(
                            RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(0.28), .clear],
                                        startPoint: .top,
                                        endPoint: .center
                                    ),
                                    lineWidth: 0.75
                                )
                        )
                        .shadow(color: palette.accent.opacity(effectiveColorScheme == .dark ? 0.30 : 0.24), radius: 6, x: 0, y: 2)
                        .matchedGeometryEffect(id: "sidebarActiveNavPill", in: navSliderNamespace)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Detail Router

    @ViewBuilder
    private var activeContentView: some View {
        switch settings.selectedSection {
        case .browser:
            if model.hasOpenArchive || model.isLoadingArchive {
                ArchiveBrowserView(
                    model: model,
                    isEngineBusy: busyState.isBusy
                )
            } else {
                EmptyDropView(
                    isDropTargeted: isWindowDropTargeted,
                    isEngineBusy: busyState.isBusy,
                    loadErrorMessage: model.loadErrorMessage,
                    recentActivities: settings.recentActivities,
                    onOpen: { model.presentOpenPanel() },
                    onNewArchive: {
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.14)) {
                            settings.selectedSection = .compress
                        }
                    },
                    onOpenArchiveURL: { url in model.openArchive(at: url) },
                    onClearRecent: { settings.clearRecentHistory() }
                )
            }

        case .compress:
            CompressWorkspaceView(
                windowID: model.windowID,
                settings: settings,
                busyState: busyState,
                coordinator: coordinator
            )

        case .integration:
            IntegrationHubView(settings: settings)

        case .settings:
            SettingsView(
                settings: settings,
                updateManager: updateManager,
                themeStore: themeStore,
                effectiveColorScheme: effectiveColorScheme
            )
        }
    }

    // MARK: - Dynamic Island Status Toast

    private var dynamicIslandTransition: AnyTransition {
        if reduceMotion {
            return .identity
        }
        return .asymmetric(
            insertion: .scale(scale: 0.90).combined(with: .opacity).combined(with: .offset(y: 10)),
            removal: .scale(scale: 0.94).combined(with: .opacity)
        )
    }

    private func statusToastBanner(text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isError ? Color(hex: 0xFCA5A5) : Color(hex: 0x6EE7B7))
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.95))
                .lineLimit(1)
            Button {
                settings.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.65))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .quickZipDynamicIsland()
    }

    // MARK: - Window Drop Routing

    private func handleDropProviders(_ providers: [NSItemProvider]) -> Bool {
        let validProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !validProviders.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in validProviders {
                if let url = await loadDroppedFileURL(from: provider) {
                    urls.append(url)
                }
            }
            guard !urls.isEmpty else { return }
            await MainActor.run {
                if urls.count == 1, QuickZipConstants.isArchiveURL(urls[0]), settings.selectedSection != .compress {
                    settings.selectedSection = .browser
                    model.openArchive(at: urls[0])
                } else {
                    settings.pendingCompressInputs = urls
                    settings.selectedSection = .compress
                }
            }
        }
        return true
    }

    private func loadDroppedFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
