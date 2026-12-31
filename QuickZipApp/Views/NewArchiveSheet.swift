import AppKit
import ArchiveCore
import SwiftUI
import UniformTypeIdentifiers

struct NewArchiveSheet: View {
    let windowID: UUID
    let initialInputs: [URL]
    @Bindable var coordinator: GlobalArchiveTaskCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.quickSuitePalette) private var palette

    private var formatSegmentItems: [QuickSpringSegmentItem<WritableArchiveFormat>] {
        [
            QuickSpringSegmentItem(value: .zip, title: "ZIP"),
            QuickSpringSegmentItem(value: .sevenZip, title: "7z"),
            QuickSpringSegmentItem(value: .tarGz, title: "TAR.GZ"),
        ]
    }

    private var levelSegmentItems: [QuickSpringSegmentItem<CompressionLevel>] {
        [
            QuickSpringSegmentItem(value: .fast, title: L10n.compressionLevelName(.fast)),
            QuickSpringSegmentItem(value: .standard, title: L10n.compressionLevelName(.standard)),
            QuickSpringSegmentItem(value: .high, title: L10n.compressionLevelName(.high)),
        ]
    }

    @State private var baseName: String = ""
    @State private var userEditedName = false
    @State private var format: WritableArchiveFormat = .zip
    @State private var compressionLevel: CompressionLevel = .standard
    @State private var inputURLs: [URL] = []
    @State private var selectedInputURLs: Set<URL> = []
    @State private var confirmedDestinationURL: URL?
    @State private var suggestedUnconfirmedDirectory: URL?
    @State private var ignoreMacOSMetadata: Bool = true
    @State private var enablePassword: Bool = false
    @State private var encryptionKind: ArchiveWriteEncryption = .aes256
    @State private var passwordText: String = ""
    @State private var splitPreset: SplitSizePreset = .none
    @State private var customSplitMB: Int = 100
    @State private var isListDropTargeted: Bool = false

    @FocusState private var isNameFieldFocused: Bool

    private let labelColumnWidth: CGFloat = 78

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("new_sheet.title"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.text)

            // 1. Name + dynamic extension badge
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(L10n.text("new_sheet.name"))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, alignment: .trailing)

                HStack(spacing: 6) {
                    TextField(L10n.text("new_sheet.default_multi_name"), text: $baseName)
                        .textFieldStyle(.roundedBorder)
                        .focused($isNameFieldFocused)
                        .onChange(of: baseName) { _, newVal in
                            if isNameFieldFocused {
                                userEditedName = true
                            }
                            let normalized = normalizeIfPastedArchiveExtension(newVal)
                            if normalized != newVal {
                                baseName = normalized
                            }
                        }
                        .accessibilityLabel(L10n.text("new_sheet.name"))
                        .accessibilityValue(finalFileNamePreview)

                    Text(format.fileExtension)
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.sm, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: QuickSuiteRadii.sm, style: .continuous)
                                .strokeBorder(palette.border, lineWidth: 1)
                        )
                        .fixedSize()
                }
            }

            // 2. Format segmented control (ZIP | 7z | TAR.GZ)
            HStack(alignment: .center, spacing: 12) {
                Text(L10n.text("new_sheet.format"))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, alignment: .trailing)

                QuickSpringSegmentedControl(
                    items: formatSegmentItems,
                    selection: $format,
                    expandFullWidth: true
                )
            }

            // 3. Compression level segmented control + helper line
            HStack(alignment: .top, spacing: 12) {
                Text(L10n.text("new_sheet.level"))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, alignment: .trailing)
                    .padding(.top, 5)

                VStack(alignment: .leading, spacing: 5) {
                    QuickSpringSegmentedControl(
                        items: levelSegmentItems,
                        selection: $compressionLevel,
                        expandFullWidth: true
                    )

                    Text(L10n.compressionLevelHelp(compressionLevel))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                }
            }

            // 4. Scrollable Files to Compress box with + / -
            VStack(alignment: .leading, spacing: 0) {
                Text(L10n.text("new_sheet.files_header"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.subtleFill)

                Rectangle().fill(palette.divider).frame(height: 1)

                if inputURLs.isEmpty {
                    VStack(spacing: 6) {
                        Text(L10n.text("new_sheet.files_empty"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, minHeight: 116)
                    .background(palette.elevatedSurface)
                } else {
                    List(inputURLs, id: \.self, selection: $selectedInputURLs) { url in
                        HStack(spacing: 8) {
                            Image(nsImage: SystemIconCache.shared.icon(forFileURL: url))
                                .resizable()
                                .frame(width: 18, height: 18)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(url.lastPathComponent)
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.text)
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                if duplicateBaseNameKeys.contains(canonicalKey(for: url)) {
                                    Text(url.deletingLastPathComponent().path)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.orange)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                            }
                            Spacer(minLength: 4)
                        }
                        .padding(.vertical, 1)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(palette.elevatedSurface)
                    .frame(minHeight: 116, maxHeight: 168)
                }

                Rectangle().fill(palette.divider).frame(height: 1)

                HStack(spacing: 6) {
                    Button {
                        addInputsViaOpenPanel()
                    } label: {
                        Image(systemName: "plus")
                            .frame(width: 22, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Add files")

                    Button {
                        removeSelectedInputs()
                    } label: {
                        Image(systemName: "minus")
                            .frame(width: 22, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(selectedInputURLs.isEmpty)
                    .accessibilityLabel("Remove selected files")

                    Spacer()

                    if !inputURLs.isEmpty {
                        Text(finalFileNamePreview)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(palette.subtleFill)
            }
            .clipShape(RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                    .strokeBorder(isListDropTargeted ? palette.accent : palette.border, lineWidth: isListDropTargeted ? 2 : 1)
            )
            .onDrop(of: [.fileURL], isTargeted: $isListDropTargeted) { providers in
                handleListDrop(providers)
            }

            // 5. Save to row
            HStack(alignment: .center, spacing: 12) {
                Text(L10n.text("new_sheet.save_to"))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, alignment: .trailing)

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(confirmedDestinationURL != nil ? palette.accent : palette.secondaryText)
                        Text(displayedDestinationName)
                            .font(.system(size: 13))
                            .foregroundStyle(confirmedDestinationURL != nil ? palette.text : palette.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.sm, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: QuickSuiteRadii.sm, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )

                    Button(L10n.text("new_sheet.choose")) {
                        chooseDestinationDirectory()
                    }
                    .buttonStyle(QuickZipSecondaryPillButtonStyle())
                }
            }

            // 6. Password encryption (ZIP) & Split volume size
            HStack(alignment: .center, spacing: 12) {
                Text("密码加密")
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, alignment: .trailing)

                HStack(spacing: 10) {
                    Toggle("启用密码（ZIP）", isOn: $enablePassword)
                        .toggleStyle(.checkbox)
                        .disabled(format != .zip)

                    if format == .zip && enablePassword {
                        SecureField("输入加密密码", text: $passwordText)
                            .textFieldStyle(.roundedBorder)

                        Picker("", selection: $encryptionKind) {
                            Text("AES-256").tag(ArchiveWriteEncryption.aes256)
                            Text("ZipCrypto").tag(ArchiveWriteEncryption.zipCrypto)
                        }
                        .labelsHidden()
                        .frame(width: 104)
                    }
                    Spacer(minLength: 0)
                }
            }

            HStack(alignment: .center, spacing: 12) {
                Text("分卷大小")
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, alignment: .trailing)

                HStack(spacing: 8) {
                    Picker("", selection: $splitPreset) {
                        ForEach(SplitSizePreset.allCases, id: \.self) { preset in
                            Text(preset.displayTitle).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)

                    if splitPreset == .custom {
                        TextField("MB", value: $customSplitMB, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 72)
                            .monospacedDigit()
                        Text("MB")
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
            }

            // 7. Ignore macOS metadata checkbox
            Toggle(L10n.text("new_sheet.ignore_macos_meta"), isOn: $ignoreMacOSMetadata)
                .toggleStyle(.checkbox)

            // 7. Inline validation reason & Footer actions
            HStack(alignment: .center, spacing: 12) {
                if let reason = validationReason {
                    Label(reason, systemImage: "info.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                        .accessibilityLabel(reason)
                }

                Spacer(minLength: 8)

                Button(L10n.text("common.cancel")) {
                    dismiss()
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle())
                .keyboardShortcut(.cancelAction)

                Button(L10n.text("new_sheet.compress")) {
                    submitCreate()
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(validationReason != nil)
            }
            .padding(.top, 2)
        }
        .padding(22)
        .frame(width: 580)
        .background(palette.canvas)
        .onAppear {
            initializeFromInputs()
            isNameFieldFocused = true
        }
    }

    // MARK: - Computed Validation & Helpers

    private var finalFileNamePreview: String {
        let name = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveBase = name.isEmpty ? L10n.text("new_sheet.default_multi_name") : name
        return format.fullFileName(baseName: effectiveBase)
    }

    private var displayedDestinationName: String {
        if let confirmed = confirmedDestinationURL {
            return confirmed.lastPathComponent
        }
        if let suggested = suggestedUnconfirmedDirectory {
            return suggested.lastPathComponent
        }
        return L10n.text("new_sheet.not_selected")
    }

    private var duplicateBaseNameKeys: Set<String> {
        var counts: [String: Int] = [:]
        for url in inputURLs {
            counts[canonicalKey(for: url), default: 0] += 1
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    private var validationReason: String? {
        if coordinator.isEngineBusy {
            return L10n.text("new_sheet.validation.engine_busy")
        }
        if inputURLs.isEmpty {
            return L10n.text("new_sheet.validation.empty_files")
        }
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." || trimmed.contains("/") || trimmed.contains(":") {
            return L10n.text("new_sheet.validation.invalid_name")
        }
        if !duplicateBaseNameKeys.isEmpty {
            return L10n.text("new_sheet.validation.duplicate_names")
        }
        if format == .zip && enablePassword && passwordText.isEmpty {
            return "已启用密码保护，请输入加密密码"
        }
        if confirmedDestinationURL == nil {
            if suggestedUnconfirmedDirectory != nil {
                return L10n.text("new_sheet.needs_confirm")
            }
            return L10n.text("new_sheet.validation.no_destination")
        }
        return nil
    }

    private func canonicalKey(for url: URL) -> String {
        SafePathValidator.canonicalCollisionKey(for: [url.lastPathComponent])
    }

    private func initializeFromInputs() {
        let settings = QuickZipSettingsStore.shared
        format = settings.defaultFormat
        compressionLevel = settings.defaultCompressionLevel
        ignoreMacOSMetadata = settings.preferences.defaultIgnoreMacOSMetadata
        enablePassword = settings.preferences.defaultEnablePassword
        encryptionKind = settings.defaultEncryption
        splitPreset = settings.preferences.defaultSplitPreset
        customSplitMB = settings.preferences.customSplitSizeMB
        if enablePassword && settings.hasSavedKeychainPassword,
           let saved = KeychainPasswordStore.loadPassword() {
            passwordText = saved
        }

        inputURLs = deduplicatedURLs(initialInputs)
        updateSuggestedNameIfNeeded()

        // Suggest common source parent folder, and check if we already hold a confirmed security-scoped bookmark
        let commonParent = computeCommonParentDirectory(for: inputURLs)
        let bookmarked = SecurityScopedBookmarkStore.shared.resolveLastDestination()

        if let commonParent, let bookmarked, commonParent.standardizedFileURL == bookmarked.standardizedFileURL {
            confirmedDestinationURL = bookmarked
        } else if let bookmarked, commonParent == nil {
            confirmedDestinationURL = bookmarked
        } else if let commonParent {
            // Check if writable directly (e.g., inside container or already accessible); otherwise prompt confirmation via Choose…
            if canWriteDirectly(to: commonParent) {
                confirmedDestinationURL = commonParent
            } else {
                suggestedUnconfirmedDirectory = commonParent
                confirmedDestinationURL = nil
            }
        } else {
            confirmedDestinationURL = bookmarked
        }
    }

    private func updateSuggestedNameIfNeeded() {
        guard !userEditedName else { return }
        if inputURLs.count == 1, let single = inputURLs.first {
            let name = single.lastPathComponent
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: single.path, isDirectory: &isDir), isDir.boolValue {
                baseName = name
            } else {
                let stem = single.deletingPathExtension().lastPathComponent
                baseName = stem.isEmpty ? name : stem
            }
        } else if inputURLs.count > 1 {
            baseName = L10n.text("new_sheet.default_multi_name")
        } else {
            baseName = ""
        }
    }

    private func normalizeIfPastedArchiveExtension(_ input: String) -> String {
        // Normalize only when user pastes a known archive suffix matching full extension (avoids interfering mid-typing)
        let known = [".tar.gz", ".tar.xz", ".tar.bz2", ".zip", ".7z", ".tgz"]
        let lower = input.lowercased()
        for ext in known where lower.hasSuffix(ext) && input.count > ext.count {
            return String(input.dropLast(ext.count))
        }
        return input
    }

    private func addInputsViaOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            let merged = deduplicatedURLs(inputURLs + panel.urls)
            inputURLs = merged
            updateSuggestedNameIfNeeded()
            if confirmedDestinationURL == nil && suggestedUnconfirmedDirectory == nil {
                suggestedUnconfirmedDirectory = computeCommonParentDirectory(for: merged)
            }
        }
    }

    private func removeSelectedInputs() {
        inputURLs.removeAll { selectedInputURLs.contains($0) }
        selectedInputURLs.removeAll()
        updateSuggestedNameIfNeeded()
    }

    private func chooseDestinationDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("new_sheet.choose")
        if let hint = confirmedDestinationURL ?? suggestedUnconfirmedDirectory {
            panel.directoryURL = hint
        }
        if panel.runModal() == .OK, let dir = panel.url {
            confirmedDestinationURL = dir
            suggestedUnconfirmedDirectory = nil
            SecurityScopedBookmarkStore.shared.saveConfirmedDestination(dir)
        }
    }

    private func submitCreate() {
        guard validationReason == nil, let destination = confirmedDestinationURL else { return }
        let pwd = (format == .zip && enablePassword && !passwordText.isEmpty) ? passwordText : nil
        let enc: ArchiveWriteEncryption = pwd != nil ? encryptionKind : .none
        let splitBytes = splitPreset.byteLimit(customMB: customSplitMB)
        let started = coordinator.startCreate(
            ownerWindowID: windowID,
            inputURLs: inputURLs,
            destinationDirectory: destination,
            baseName: baseName,
            format: format,
            level: compressionLevel,
            ignoreMacOSMetadata: ignoreMacOSMetadata,
            password: pwd,
            encryption: enc,
            splitVolumeSizeBytes: splitBytes
        )
        if started {
            dismiss()
        }
    }

    private func deduplicatedURLs(_ urls: [URL]) -> [URL] {
        var seen: Set<URL> = []
        var result: [URL] = []
        for u in urls {
            let s = u.standardizedFileURL
            if seen.insert(s).inserted {
                result.append(s)
            }
        }
        return result
    }

    private func computeCommonParentDirectory(for urls: [URL]) -> URL? {
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL })
        return parents.count == 1 ? parents.first : nil
    }

    private func canWriteDirectly(to dir: URL) -> Bool {
        FileManager.default.isWritableFile(atPath: dir.path)
    }

    private func handleListDrop(_ providers: [NSItemProvider]) -> Bool {
        let valid = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !valid.isEmpty else { return false }
        Task {
            var added: [URL] = []
            for p in valid {
                if let url = await loadURL(from: p) {
                    added.append(url)
                }
            }
            if !added.isEmpty {
                await MainActor.run {
                    inputURLs = deduplicatedURLs(inputURLs + added)
                    updateSuggestedNameIfNeeded()
                }
            }
        }
        return true
    }

    private func loadURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
