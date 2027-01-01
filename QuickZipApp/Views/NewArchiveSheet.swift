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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
    @State private var totalInputBytes: UInt64 = 0
    @State private var selectedInputURLs: Set<URL> = []
    @State private var confirmedDestinationURL: URL?
    @State private var suggestedUnconfirmedDirectory: URL?
    @State private var ignoreMacOSMetadata: Bool = true
    @State private var enablePassword: Bool = false
    @State private var encryptionKind: ArchiveWriteEncryption = .aes256
    @State private var passwordText: String = ""
    @State private var revealPassword: Bool = false
    @State private var splitPreset: SplitSizePreset = .none
    @State private var customSplitMB: Int = 100
    @State private var isListDropTargeted: Bool = false

    // Per-field validation & shake triggers
    @State private var hasAttemptedSubmit: Bool = false
    @State private var baseNameShake: Int = 0
    @State private var filesShake: Int = 0
    @State private var destinationShake: Int = 0
    @State private var passwordShake: Int = 0

    private let labelColumnWidth: CGFloat = QuickSuiteGeometry.formLabelWidth

    private var effectiveSplitBytes: UInt64? {
        splitPreset.byteLimit(customMB: customSplitMB)
    }

    private var estimatedSplitVolumes: Int? {
        guard let limit = effectiveSplitBytes, limit > 0, totalInputBytes > 0 else { return nil }
        return max(1, Int((totalInputBytes + limit - 1) / limit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(L10n.text("new_sheet.title"))
                .font(QuickSuiteTypography.title)
                .foregroundStyle(palette.text)

            // 1. Name + dynamic extension badge (96pt label, 32pt control)
            HStack(alignment: .top, spacing: 12) {
                Text(L10n.text("new_sheet.name"))
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        QuickZipInputField(
                            placeholder: L10n.text("new_sheet.default_multi_name"),
                            text: $baseName,
                            isError: baseNameError != nil,
                            shakeTrigger: baseNameShake,
                            autoFocus: true,
                            onSubmit: { submitCreate() }
                        )
                        .onChange(of: baseName) { _, newVal in
                            if !newVal.isEmpty {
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
                            .font(QuickSuiteTypography.mono.weight(.medium))
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, 10)
                            .frame(height: QuickSuiteGeometry.formControlHeight)
                            .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                                    .strokeBorder(palette.controlBorder, lineWidth: 1)
                            )
                            .fixedSize()
                    }

                    if let err = baseNameError {
                        Text(err)
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.danger.fg)
                    }
                }
            }

            // 2. Format segmented control (ZIP | 7z | TAR.GZ)
            HStack(alignment: .center, spacing: 12) {
                Text(L10n.text("new_sheet.format"))
                    .font(QuickSuiteTypography.body)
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
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                VStack(alignment: .leading, spacing: 4) {
                    QuickSpringSegmentedControl(
                        items: levelSegmentItems,
                        selection: $compressionLevel,
                        expandFullWidth: true
                    )

                    Text(L10n.compressionLevelHelp(compressionLevel))
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }

            // 4. Scrollable Files to Compress box with + / -
            VStack(alignment: .leading, spacing: 4) {
                let listShape = RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(L10n.text("new_sheet.files_header"))
                            .font(QuickSuiteTypography.caption.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                        Spacer()
                        if !inputURLs.isEmpty {
                            Text("\(inputURLs.count) 项 · \(QuickZipByteFormat.string(totalInputBytes))")
                                .font(QuickSuiteTypography.caption.monospacedDigit())
                                .foregroundStyle(palette.tertiaryText)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.subtleFill)

                    Rectangle().fill(palette.divider).frame(height: 1)

                    if inputURLs.isEmpty {
                        VStack(spacing: 6) {
                            Text(L10n.text("new_sheet.files_empty"))
                                .font(QuickSuiteTypography.body)
                                .foregroundStyle(filesError != nil ? palette.danger.fg : palette.secondaryText)
                        }
                        .frame(maxWidth: .infinity, minHeight: 108)
                        .background(palette.elevated.opacity(0.65))
                    } else {
                        List(inputURLs, id: \.self, selection: $selectedInputURLs) { url in
                            HStack(spacing: 8) {
                                Image(nsImage: SystemIconCache.shared.icon(forFileURL: url))
                                    .resizable()
                                    .frame(width: 18, height: 18)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(url.lastPathComponent)
                                        .font(QuickSuiteTypography.body)
                                        .foregroundStyle(palette.text)
                                        .lineLimit(1)
                                        .truncationMode(.middle)

                                    if duplicateBaseNameKeys.contains(canonicalKey(for: url)) {
                                        Text(url.deletingLastPathComponent().path)
                                            .font(QuickSuiteTypography.caption)
                                            .foregroundStyle(palette.warning.fg)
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
                        .background(palette.elevated.opacity(0.65))
                        .frame(minHeight: 108, maxHeight: 156)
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
                                .font(QuickSuiteTypography.mono)
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(palette.subtleFill)
                }
                .clipShape(listShape)
                .overlay(
                    listShape.strokeBorder(
                        filesError != nil ? palette.danger.fg : (isListDropTargeted ? palette.accent : palette.controlBorder),
                        lineWidth: (filesError != nil || isListDropTargeted) ? 1.5 : 1
                    )
                )
                .modifier(
                    QuickZipHorizontalShakeEffect(
                        amplitude: 4,
                        shakes: 1,
                        animatableData: reduceMotion ? 0 : CGFloat(filesShake)
                    )
                )
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: filesShake)
                .onDrop(of: [.fileURL], isTargeted: $isListDropTargeted) { providers in
                    handleListDrop(providers)
                }

                if let err = filesError {
                    Text(err)
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.danger.fg)
                }
            }

            // 5. Save to row (96pt label, 32pt path picker bar)
            HStack(alignment: .top, spacing: 12) {
                Text(L10n.text("new_sheet.save_to"))
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                VStack(alignment: .leading, spacing: 4) {
                    QuickZipPathPickerBar(
                        displayPath: displayedDestinationName,
                        isSelected: confirmedDestinationURL != nil,
                        isError: destinationError != nil,
                        shakeTrigger: destinationShake,
                        buttonTitle: L10n.text("new_sheet.choose"),
                        onChoose: { chooseDestinationDirectory() }
                    )

                    if let err = destinationError {
                        Text(err)
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.danger.fg)
                    }
                }
            }

            // 6. Password encryption (ZIP) + strength indicator
            HStack(alignment: .top, spacing: 12) {
                Text("密码加密")
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Toggle("启用密码（ZIP）", isOn: $enablePassword)
                            .font(QuickSuiteTypography.body)
                            .toggleStyle(.checkbox)
                            .disabled(format != .zip)
                            .frame(height: QuickSuiteGeometry.formControlHeight)

                        if format == .zip && enablePassword {
                            QuickZipInputField(
                                placeholder: "输入加密密码",
                                text: $passwordText,
                                isSecure: !revealPassword,
                                isError: passwordError != nil,
                                shakeTrigger: passwordShake,
                                onSubmit: { submitCreate() }
                            )

                            Button {
                                revealPassword.toggle()
                            } label: {
                                Image(systemName: revealPassword ? "eye.slash" : "eye")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(palette.secondaryText)
                                    .frame(width: QuickSuiteGeometry.formControlHeight, height: QuickSuiteGeometry.formControlHeight)
                                    .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                                            .strokeBorder(palette.controlBorder, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(revealPassword ? "隐藏密码" : "显示密码")

                            Picker("", selection: $encryptionKind) {
                                Text("AES-256").tag(ArchiveWriteEncryption.aes256)
                                Text("ZipCrypto").tag(ArchiveWriteEncryption.zipCrypto)
                            }
                            .labelsHidden()
                            .frame(width: 102, height: QuickSuiteGeometry.formControlHeight)
                        }
                        Spacer(minLength: 0)
                    }

                    if format == .zip && enablePassword {
                        QuickZipPasswordStrengthBar(password: passwordText)
                    }

                    if let err = passwordError {
                        Text(err)
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.danger.fg)
                    }
                }
            }

            // 7. Split volume size + explicit uncompressed estimate note
            HStack(alignment: .top, spacing: 12) {
                Text("分卷大小")
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelColumnWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Picker("", selection: $splitPreset) {
                            ForEach(SplitSizePreset.allCases, id: \.self) { preset in
                                Text(preset.displayTitle).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150, height: QuickSuiteGeometry.formControlHeight)

                        if splitPreset == .custom {
                            QuickZipNumberField(placeholder: "MB", value: $customSplitMB)
                                .frame(width: 78)
                            Text("MB")
                                .font(QuickSuiteTypography.body)
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer(minLength: 0)
                    }

                    if splitPreset != .none {
                        if let est = estimatedSplitVolumes {
                            Text(
                                est > 1
                                    ? "约 \(est) 个分卷（.001 起）· 按未压缩体积估算"
                                    : "未超出单卷上限，将输出单文件 · 按未压缩体积估算"
                            )
                            .font(QuickSuiteTypography.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                        } else {
                            Text("按未压缩体积估算")
                                .font(QuickSuiteTypography.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                }
            }

            // 8. Ignore macOS metadata checkbox
            Toggle(L10n.text("new_sheet.ignore_macos_meta"), isOn: $ignoreMacOSMetadata)
                .font(QuickSuiteTypography.body)
                .toggleStyle(.checkbox)
                .padding(.leading, labelColumnWidth + 12)

            // 9. Footer actions
            HStack(alignment: .center, spacing: 12) {
                if coordinator.isEngineBusy {
                    Label(L10n.text("new_sheet.validation.engine_busy"), systemImage: "hourglass")
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.warning.fg)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                Button(L10n.text("common.cancel")) {
                    dismiss()
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                .keyboardShortcut(.cancelAction)

                Button(L10n.text("new_sheet.compress")) {
                    submitCreate()
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                .keyboardShortcut(.defaultAction)
                .disabled(coordinator.isEngineBusy)
            }
            .padding(.top, 2)
        }
        .padding(22)
        .frame(width: 600)
        .quickZipSheetGlass()
        .onAppear {
            initializeFromInputs()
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

    private var baseNameError: String? {
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && (trimmed == "." || trimmed == ".." || trimmed.contains("/") || trimmed.contains(":")) {
            return L10n.text("new_sheet.validation.invalid_name")
        }
        if hasAttemptedSubmit && trimmed.isEmpty {
            return L10n.text("new_sheet.validation.invalid_name")
        }
        return nil
    }

    private var filesError: String? {
        if !duplicateBaseNameKeys.isEmpty {
            return L10n.text("new_sheet.validation.duplicate_names")
        }
        if hasAttemptedSubmit && inputURLs.isEmpty {
            return L10n.text("new_sheet.validation.empty_files")
        }
        return nil
    }

    private var destinationError: String? {
        guard hasAttemptedSubmit && confirmedDestinationURL == nil else { return nil }
        if suggestedUnconfirmedDirectory != nil {
            return L10n.text("new_sheet.needs_confirm")
        }
        return L10n.text("new_sheet.validation.no_destination")
    }

    private var passwordError: String? {
        guard format == .zip && enablePassword else { return nil }
        if hasAttemptedSubmit && passwordText.isEmpty {
            return "已启用密码保护，请输入加密密码"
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
        recomputeInputSizes()
        updateSuggestedNameIfNeeded()

        let commonParent = computeCommonParentDirectory(for: inputURLs)
        let bookmarked = SecurityScopedBookmarkStore.shared.resolveLastDestination()

        if let commonParent, let bookmarked, commonParent.standardizedFileURL == bookmarked.standardizedFileURL {
            confirmedDestinationURL = bookmarked
        } else if let bookmarked, commonParent == nil {
            confirmedDestinationURL = bookmarked
        } else if let commonParent {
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

    private func recomputeInputSizes() {
        let urls = inputURLs
        guard !urls.isEmpty else {
            totalInputBytes = 0
            return
        }
        Task.detached(priority: .utility) {
            let sum = urls.reduce(UInt64(0)) { $0 + QuickZipByteFormat.fileOrDirectorySize(at: $1) }
            await MainActor.run {
                totalInputBytes = sum
            }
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
            recomputeInputSizes()
            updateSuggestedNameIfNeeded()
            if confirmedDestinationURL == nil && suggestedUnconfirmedDirectory == nil {
                suggestedUnconfirmedDirectory = computeCommonParentDirectory(for: merged)
            }
        }
    }

    private func removeSelectedInputs() {
        inputURLs.removeAll { selectedInputURLs.contains($0) }
        selectedInputURLs.removeAll()
        recomputeInputSizes()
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
        guard !coordinator.isEngineBusy else { return }
        hasAttemptedSubmit = true

        var failed = false
        if baseNameError != nil {
            baseNameShake += 1
            failed = true
        }
        if filesError != nil {
            filesShake += 1
            failed = true
        }
        if destinationError != nil {
            destinationShake += 1
            failed = true
        }
        if passwordError != nil {
            passwordShake += 1
            failed = true
        }
        guard !failed, let destination = confirmedDestinationURL else { return }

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
                    recomputeInputSizes()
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
