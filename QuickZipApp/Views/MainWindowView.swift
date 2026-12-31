import AppKit
import ArchiveCore
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowHostView: View {
    @State private var model = ArchiveWindowModel()

    var body: some View {
        MainWindowView(
            model: model,
            busyState: GlobalArchiveTaskCoordinator.shared.busyState,
            coordinator: GlobalArchiveTaskCoordinator.shared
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

struct MainWindowView: View {
    @Bindable var model: ArchiveWindowModel
    @Bindable var busyState: EngineBusyState
    /// Passed through to isolated child views (`BottomStatusBarHostView` / sheets) WITHOUT reading
    /// `coordinator.activeTask` inside `MainWindowView.body`, avoiding 5 Hz whole-window recomputation.
    let coordinator: GlobalArchiveTaskCoordinator

    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var isRootFolderExpanded = true
    @State private var isWindowDropTargeted = false
    @State private var isNewArchiveDropTargeted = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarView
                .navigationSplitViewColumnWidth(min: 175, ideal: 200, max: 260)
        } detail: {
            VStack(spacing: 0) {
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
                        onOpen: { model.presentOpenPanel() },
                        onNewArchive: { model.presentNewArchiveSheet() }
                    )
                }

                BottomStatusBarHostView(
                    windowID: model.windowID,
                    visibleItemCount: model.visibleRows.count,
                    selectedCount: model.selectedEntryIDs.count,
                    isSearching: model.isSearching,
                    hasOpenArchive: model.hasOpenArchive,
                    coordinator: coordinator
                )
            }
            .overlay {
                if isWindowDropTargeted && model.hasOpenArchive {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 2.5)
                        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(8)
                        .allowsHitTesting(false)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isWindowDropTargeted)
                }
            }
        }
        .navigationTitle("")
        .searchable(
            text: $model.searchQuery,
            placement: .toolbar,
            prompt: L10n.text("toolbar.search_prompt")
        )
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 6) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 14, weight: .medium))
                    Text(L10n.text("app.name"))
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.trailing, 4)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.presentNewArchiveSheet()
                } label: {
                    Label(L10n.text("toolbar.new_archive"), systemImage: "doc.badge.plus")
                }
                .labelStyle(.titleAndIcon)
                .disabled(busyState.isBusy)
                .onDrop(of: [.fileURL], isTargeted: $isNewArchiveDropTargeted) { providers in
                    handleDropProviders(providers, forceCreateArchive: true)
                }

                Button {
                    model.presentOpenPanel()
                } label: {
                    Label(L10n.text("toolbar.open"), systemImage: "folder")
                }
                .labelStyle(.titleAndIcon)
            }

            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }

            ToolbarItem(placement: .primaryAction) {
                extractToolbarButton
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isWindowDropTargeted) { providers in
            handleDropProviders(providers, forceCreateArchive: false)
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

    @ViewBuilder
    private var extractToolbarButton: some View {
        let isDisabled = !model.canExtract || busyState.isBusy
        if #available(macOS 26.0, *) {
            Button {
                model.presentExtractSheet(preferSelected: false)
            } label: {
                Label(L10n.text("toolbar.extract"), systemImage: "arrow.down.to.line")
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.glassProminent)
            .tint(Color.accentColor)
            .disabled(isDisabled)
        } else {
            Button {
                model.presentExtractSheet(preferSelected: false)
            } label: {
                Label(L10n.text("toolbar.extract"), systemImage: "arrow.down.to.line")
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.borderedProminent)
            .tint(Color.accentColor)
            .disabled(isDisabled)
        }
    }

    /// Sidebar starts directly with the single expanded `归档 / Archive` root node (no duplicate header).
    @ViewBuilder
    private var sidebarView: some View {
        if model.hasOpenArchive,
           let rootNode = model.rootFolderNodes.first,
           !(model.inspection?.isSingleFileStream ?? false) {
            List(selection: folderSelectionBinding) {
                if let children = rootNode.children, !children.isEmpty {
                    DisclosureGroup(isExpanded: $isRootFolderExpanded) {
                        OutlineGroup(children, children: \.children) { node in
                            Label(node.name, systemImage: "folder")
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .tag(node.id)
                        }
                    } label: {
                        Label(rootNode.name, systemImage: "archivebox")
                            .lineLimit(1)
                            .tag(rootNode.id)
                    }
                    .tag(rootNode.id)
                } else {
                    Label(rootNode.name, systemImage: "archivebox")
                        .lineLimit(1)
                        .tag(rootNode.id)
                }
            }
            .listStyle(.sidebar)
            .padding(.top, 4)
        } else {
            List {
                EmptyView()
            }
            .listStyle(.sidebar)
        }
    }

    private func handleDropProviders(_ providers: [NSItemProvider], forceCreateArchive: Bool) -> Bool {
        let validProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !validProviders.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in validProviders {
                if let url = await loadDroppedFileURL(from: provider) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                await MainActor.run {
                    model.handleIncomingURLs(urls, forceCreateArchive: forceCreateArchive)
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
