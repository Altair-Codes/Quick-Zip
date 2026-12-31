import AppKit
import ArchiveCore
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowHostView: View {
    @State private var model = ArchiveWindowModel()

    var body: some View {
        MainWindowView(
            model: model,
            settings: QuickZipSettingsStore.shared,
            busyState: GlobalArchiveTaskCoordinator.shared.busyState,
            coordinator: GlobalArchiveTaskCoordinator.shared,
            updateManager: QuickZipUpdateManager.shared
        )
        .focusedSceneValue(\.archiveWindowModel, model)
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

/// Harmonized Apple-native sidebar workbench (same family visual language as QuickExtensions):
/// - Fixed 196 pt navigation sidebar with contextual archive folder tree when browsing
/// - Zero toolbar overflow (`>>` eliminated)
/// - Crisp Bento cards, tabular metrics, and isolated floating Liquid Glass task status capsule.
struct MainWindowView: View {
    @Bindable var model: ArchiveWindowModel
    @Bindable var settings: QuickZipSettingsStore
    @Bindable var busyState: EngineBusyState
    let coordinator: GlobalArchiveTaskCoordinator
    @Bindable var updateManager: QuickZipUpdateManager

    @State private var isRootFolderExpanded = true
    @State private var isWindowDropTargeted = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
    }

    private var detailBackground: Color {
        colorScheme == .dark
            ? Color(nsColor: .windowBackgroundColor)
            : Color(red: 0.968, green: 0.975, blue: 0.985)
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
        HStack(spacing: 0) {
            sidebarColumn
                .frame(width: 196)
                .frame(maxHeight: .infinity)
                .background(colorScheme == .dark ? Color.black.opacity(0.16) : Color(nsColor: .windowBackgroundColor))

            Divider()

            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    activeContentView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    BottomStatusBarHostView(
                        windowID: model.windowID,
                        visibleItemCount: model.visibleRows.count,
                        selectedCount: model.selectedEntryIDs.count,
                        isSearching: model.isSearching,
                        hasOpenArchive: model.hasOpenArchive && settings.selectedSection == .browser,
                        coordinator: coordinator
                    )
                }

                if let banner = settings.statusBannerMessage {
                    statusToastBanner(text: banner, isError: settings.statusBannerIsError)
                        .padding(.bottom, 56)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(detailBackground)
            .overlay {
                if isWindowDropTargeted && model.hasOpenArchive && settings.selectedSection == .browser {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.70), lineWidth: 2.5)
                        .background(Color.accentColor.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(10)
                        .allowsHitTesting(false)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isWindowDropTargeted)
                }
            }
        }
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
        }
        .preferredColorScheme(model.debugColorSchemeOverride)
    }

    // MARK: - Sidebar

    private var sidebarColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Compact brand header inside sidebar
            HStack(spacing: 8) {
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 0) {
                    Text("快捷压缩")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("QuickZip")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            // Primary 4-section navigation
            VStack(alignment: .leading, spacing: 4) {
                ForEach(MainNavSection.allCases) { section in
                    sidebarNavButton(section)
                }
            }
            .padding(.horizontal, 10)

            // Contextual archive folder tree (ONLY when browsing an open multi-entry archive)
            if settings.selectedSection == .browser,
               model.hasOpenArchive,
               let rootNode = model.rootFolderNodes.first,
               !(model.inspection?.isSingleFileStream ?? false) {
                Divider()
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)

                Text("当前归档目录")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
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

            // Status footer (visual harmony with QuickExtensions)
            VStack(alignment: .leading, spacing: 0) {
                Divider()
                Button {
                    settings.selectedSection = .integration
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(settings.isEffectiveIntegrationActive ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(settings.effectiveIntegrationBadgeText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("v\(appVersion)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func sidebarNavButton(_ section: MainNavSection) -> some View {
        let isSelected = settings.selectedSection == section
        return Button {
            settings.selectedSection = section
        } label: {
            HStack(spacing: 10) {
                Image(systemName: section.systemImage)
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 18, alignment: .center)
                Text(section.title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if section == .browser && model.hasOpenArchive {
                    Circle()
                        .fill(isSelected ? Color.white : Color.accentColor)
                        .frame(width: 6, height: 6)
                } else if section == .settings && updateManager.phase.hasAvailableUpdate {
                    Circle()
                        .fill(isSelected ? Color.white : Color.orange)
                        .frame(width: 6, height: 6)
                }
            }
            .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.88))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                    onNewArchive: { settings.selectedSection = .compress },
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
            SettingsView(settings: settings, updateManager: updateManager)
        }
    }

    private func statusToastBanner(text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.accentColor)
            Text(text)
                .font(.caption)
                .lineLimit(1)
            Button {
                settings.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            reduceTransparency
                ? AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
                : AnyShapeStyle(.regularMaterial),
            in: Capsule()
        )
        .overlay(Capsule().strokeBorder(Color.primary.opacity(reduceTransparency ? 0.25 : 0.08), lineWidth: 1))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: text)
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
