import AppKit
import ArchiveCore
import SwiftUI
import UniformTypeIdentifiers

struct CompressInputEntry: Identifiable, Hashable {
    let url: URL
    let sizeBytes: UInt64
    let isDirectory: Bool

    var id: URL { url }
}

/// Full-featured, uncluttered compression workspace inside the main window:
/// - Unified 96 pt form label column and 32 pt controls (inputs, path bar, segmented capsules)
/// - Per-field validation error border + 1× horizontal shake
/// - Restrained password strength indicator bar
/// - Explicit "按未压缩体积估算" split volume estimation.
struct CompressWorkspaceView: View {
    let windowID: UUID
    @Bindable var settings: QuickZipSettingsStore
    @Bindable var busyState: EngineBusyState
    let coordinator: GlobalArchiveTaskCoordinator

    @State private var entries: [CompressInputEntry] = []
    @State private var selectedURLs: Set<URL> = []
    @State private var baseName: String = ""
    @State private var userEditedName: Bool = false
    @State private var format: WritableArchiveFormat = .zip
    @State private var compressionLevel: CompressionLevel = .standard
    @State private var ignoreMacOSMetadata: Bool = true
    @State private var destinationURL: URL?

    // Encryption controls
    @State private var enablePassword: Bool = false
    @State private var encryptionKind: ArchiveWriteEncryption = .aes256
    @State private var passwordText: String = ""
    @State private var confirmPasswordText: String = ""
    @State private var revealPassword: Bool = false

    // Split volume size controls
    @State private var splitPreset: SplitSizePreset = .none
    @State private var customSplitMB: Int = 100

    // Per-field validation & shake triggers
    @State private var hasAttemptedSubmit: Bool = false
    @State private var filesShake: Int = 0
    @State private var baseNameShake: Int = 0
    @State private var destinationShake: Int = 0
    @State private var passwordShake: Int = 0
    @State private var confirmPasswordShake: Int = 0

    @State private var isDropTargeted: Bool = false
    @State private var initializedFromDefaults: Bool = false

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var formatSegmentItems: [QuickSpringSegmentItem<WritableArchiveFormat>] {
        [
            QuickSpringSegmentItem(value: .zip, title: "ZIP（支持加密）"),
            QuickSpringSegmentItem(value: .sevenZip, title: "7z（高压缩比）"),
            QuickSpringSegmentItem(value: .tarGz, title: "TAR.GZ（归档）"),
        ]
    }

    private var levelSegmentItems: [QuickSpringSegmentItem<CompressionLevel>] {
        [
            QuickSpringSegmentItem(value: .fast, title: "快速"),
            QuickSpringSegmentItem(value: .standard, title: "标准"),
            QuickSpringSegmentItem(value: .high, title: "高压缩"),
        ]
    }

    private var encryptionSegmentItems: [QuickSpringSegmentItem<ArchiveWriteEncryption>] {
        [
            QuickSpringSegmentItem(value: .aes256, title: "AES-256（强加密推荐）"),
            QuickSpringSegmentItem(value: .zipCrypto, title: "ZipCrypto（兼容老旧系统）"),
        ]
    }

    private var totalInputBytes: UInt64 {
        entries.reduce(0) { $0 + $1.sizeBytes }
    }

    private var effectiveSplitBytes: UInt64? {
        splitPreset.byteLimit(customMB: customSplitMB)
    }

    private var estimatedSplitVolumes: Int? {
        guard let limit = effectiveSplitBytes, limit > 0, totalInputBytes > 0 else { return nil }
        return max(1, Int((totalInputBytes + limit - 1) / limit))
    }

    private var duplicateNameKeys: Set<String> {
        var counts: [String: Int] = [:]
        for e in entries {
            counts[SafePathValidator.canonicalCollisionKey(for: [e.url.lastPathComponent]), default: 0] += 1
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    private var finalFileNamePreview: String {
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? "归档" : trimmed
        let base = format.fullFileName(baseName: effective)
        if let limit = effectiveSplitBytes, limit > 0, totalInputBytes > limit {
            return "\(base).001"
        }
        return base
    }

    // MARK: - Per-Field Validation State

    private var filesFieldError: String? {
        if !duplicateNameKeys.isEmpty {
            return "待压缩列表中存在重名项，请先移除冲突文件"
        }
        if hasAttemptedSubmit && entries.isEmpty {
            return "请先拖入或添加至少一个待压缩文件或文件夹"
        }
        return nil
    }

    private var baseNameFieldError: String? {
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && (trimmed == "." || trimmed == ".." || trimmed.contains("/") || trimmed.contains(":")) {
            return "压缩包名称不能包含 /、: 或保留路径符号"
        }
        if hasAttemptedSubmit && trimmed.isEmpty {
            return "请输入有效的压缩包名称"
        }
        return nil
    }

    private var destinationFieldError: String? {
        if hasAttemptedSubmit && destinationURL == nil {
            return "请选择保存位置"
        }
        return nil
    }

    private var passwordFieldError: String? {
        guard format == .zip && enablePassword else { return nil }
        if hasAttemptedSubmit && passwordText.isEmpty {
            return "已启用密码保护，请输入加密密码"
        }
        return nil
    }

    private var confirmPasswordFieldError: String? {
        guard format == .zip && enablePassword else { return nil }
        if !confirmPasswordText.isEmpty && passwordText != confirmPasswordText {
            return "两次输入的密码不一致"
        }
        return nil
    }

    private var hasAnyBlockingValidationError: Bool {
        if busyState.isBusy { return true }
        if entries.isEmpty || !duplicateNameKeys.isEmpty { return true }
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." || trimmed.contains("/") || trimmed.contains(":") {
            return true
        }
        if format == .zip && enablePassword {
            if passwordText.isEmpty { return true }
            if !confirmPasswordText.isEmpty && passwordText != confirmPasswordText { return true }
        }
        if destinationURL == nil { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Page Header
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("快捷压缩")
                        .font(QuickSuiteTypography.pageTitle)
                        .foregroundStyle(palette.text)
                    Text("支持 ZIP AES-256 加密、自定义分卷大小与原始体积实时估算")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()

                if !entries.isEmpty {
                    Text("共 \(entries.count) 项 · \(QuickZipByteFormat.string(totalInputBytes))")
                        .font(QuickSuiteTypography.mono.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                }

                Button {
                    addInputsViaPanel()
                } label: {
                    Label("添加文件…", systemImage: "plus")
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))

                Button {
                    submitCompress()
                } label: {
                    Label("开始压缩", systemImage: "archivebox.fill")
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                .disabled(busyState.isBusy)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    filesListCard
                    formatAndOutputCard
                    securityAndSplitCard
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .onAppear {
            applyDefaultsIfNeeded()
            consumePendingInputs()
        }
        .onChange(of: settings.pendingCompressInputs) { _, _ in
            consumePendingInputs()
        }
    }

    // MARK: - Cards

    private var filesListCard: some View {
        let hasError = filesFieldError != nil
        let cardShape = RoundedRectangle(cornerRadius: QuickSuiteRadii.panel, style: .continuous)

        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("待压缩文件", systemImage: "doc.on.doc")
                    .font(QuickSuiteTypography.title)
                    .foregroundStyle(palette.text)
                Spacer()
                if let err = filesFieldError {
                    Text(err)
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.danger.fg)
                        .padding(.trailing, 6)
                }
                if !selectedURLs.isEmpty {
                    Button("移除所选") {
                        removeSelected()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(palette.danger.fg)
                    .font(QuickSuiteTypography.body)
                }
                if !entries.isEmpty {
                    Button("清空列表") {
                        entries.removeAll()
                        selectedURLs.removeAll()
                        userEditedName = false
                        baseName = ""
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(palette.secondaryText)
                    .font(QuickSuiteTypography.body)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Rectangle().fill(palette.divider).frame(height: 1)

            if entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(hasError ? palette.danger.fg : (isDropTargeted ? palette.accent : palette.secondaryText))
                    Text(isDropTargeted ? "松开即可加入压缩列表" : "将文件或文件夹拖放到此处，或点击右上角「添加文件…」")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(hasError ? palette.danger.fg : palette.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 112)
                .background(isDropTargeted ? palette.accent.opacity(0.06) : Color.clear)
            } else {
                List(entries, selection: $selectedURLs) { entry in
                    HStack(spacing: 10) {
                        Image(nsImage: SystemIconCache.shared.icon(forFileURL: entry.url))
                            .resizable()
                            .frame(width: 20, height: 20)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.url.lastPathComponent)
                                .font(QuickSuiteTypography.body)
                                .foregroundStyle(palette.text)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if duplicateNameKeys.contains(SafePathValidator.canonicalCollisionKey(for: [entry.url.lastPathComponent])) {
                                Text("重名冲突：\(entry.url.deletingLastPathComponent().path)")
                                    .font(QuickSuiteTypography.caption)
                                    .foregroundStyle(palette.warning.fg)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                        }
                        Spacer()
                        Text(QuickZipByteFormat.string(entry.sizeBytes))
                            .font(QuickSuiteTypography.body.monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                    }
                    .padding(.vertical, 2)
                    .tag(entry.url)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 110, maxHeight: 185)
            }
        }
        .clipShape(cardShape)
        .quickZipCard()
        .overlay(
            cardShape.strokeBorder(
                hasError ? palette.danger.fg : palette.accent.opacity(isDropTargeted ? 0.72 : 0),
                lineWidth: (hasError || isDropTargeted) ? 1.75 : 0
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
        .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private var formatAndOutputCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("输出与格式", systemImage: "slider.horizontal.3")
                    .font(QuickSuiteTypography.title)
                    .foregroundStyle(palette.text)
                Spacer()
                Text(finalFileNamePreview)
                    .font(QuickSuiteTypography.mono)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow(alignment: .top) {
                    Text("压缩包名称")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            QuickZipInputField(
                                placeholder: "输入名称（不含扩展名）",
                                text: $baseName,
                                isError: baseNameFieldError != nil,
                                shakeTrigger: baseNameShake,
                                onSubmit: { submitCompress() }
                            )
                            .onChange(of: baseName) { _, newVal in
                                let stripped = WritableArchiveFormat.stripKnownArchiveExtension(from: newVal)
                                if stripped != newVal && newVal.lowercased().hasSuffix(format.fileExtension) {
                                    baseName = stripped
                                }
                                if !newVal.isEmpty {
                                    userEditedName = true
                                }
                            }

                            Text(format.fileExtension)
                                .font(QuickSuiteTypography.mono.weight(.medium))
                                .foregroundStyle(palette.secondaryText)
                                .padding(.horizontal, 11)
                                .frame(height: QuickSuiteGeometry.formControlHeight)
                                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                                        .strokeBorder(palette.controlBorder, lineWidth: 1)
                                )
                        }

                        if let err = baseNameFieldError {
                            Text(err)
                                .font(QuickSuiteTypography.caption)
                                .foregroundStyle(palette.danger.fg)
                        }
                    }
                }

                GridRow {
                    Text("归档格式")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

                    QuickSpringSegmentedControl(
                        items: formatSegmentItems,
                        selection: $format,
                        expandFullWidth: true
                    )
                }

                GridRow(alignment: .top) {
                    Text("压缩级别")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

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

                GridRow(alignment: .top) {
                    Text("保存到")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                    VStack(alignment: .leading, spacing: 4) {
                        QuickZipPathPickerBar(
                            displayPath: destinationURL?.path ?? "未选择保存目录…",
                            isSelected: destinationURL != nil,
                            isError: destinationFieldError != nil,
                            shakeTrigger: destinationShake,
                            buttonTitle: "选择…",
                            onChoose: { chooseDestination() }
                        )

                        if let err = destinationFieldError {
                            Text(err)
                                .font(QuickSuiteTypography.caption)
                                .foregroundStyle(palette.danger.fg)
                        }
                    }
                }
            }

            Toggle("忽略 macOS 系统元数据文件（.DS_Store、__MACOSX）", isOn: $ignoreMacOSMetadata)
                .font(QuickSuiteTypography.body)
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.leading, QuickSuiteGeometry.formLabelWidth + 14)
        }
        .padding(16)
        .quickZipCard()
    }

    private var securityAndSplitCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("密码保护与分卷大小", systemImage: "lock.shield")
                .font(QuickSuiteTypography.title)
                .foregroundStyle(palette.text)

            // Password section
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle("压缩文件使用密码加密（ZIP）", isOn: $enablePassword)
                        .font(QuickSuiteTypography.body)
                        .toggleStyle(.switch)
                        .disabled(format != .zip)

                    Spacer()

                    if format != .zip {
                        Text("仅 ZIP 格式支持加密创建")
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.tertiaryText)
                    } else if enablePassword {
                        Text(encryptionKind == .aes256 ? "WinZip AES-256" : "传统 ZipCrypto")
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.success.fg)
                    }
                }

                if format == .zip && enablePassword {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                        GridRow {
                            Text("加密算法")
                                .font(QuickSuiteTypography.body)
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

                            QuickSpringSegmentedControl(
                                items: encryptionSegmentItems,
                                selection: $encryptionKind,
                                expandFullWidth: true
                            )
                        }

                        GridRow(alignment: .top) {
                            Text("加密密码")
                                .font(QuickSuiteTypography.body)
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: QuickSuiteGeometry.formLabelWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    QuickZipInputField(
                                        placeholder: "输入加密密码",
                                        text: $passwordText,
                                        isSecure: !revealPassword,
                                        isError: passwordFieldError != nil,
                                        shakeTrigger: passwordShake,
                                        onSubmit: { submitCompress() }
                                    )

                                    Button {
                                        revealPassword.toggle()
                                    } label: {
                                        Image(systemName: revealPassword ? "eye.slash" : "eye")
                                            .font(.system(size: 13, weight: .medium))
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

                                    if settings.hasSavedKeychainPassword {
                                        Button("填入默认密码") {
                                            if let saved = KeychainPasswordStore.loadPassword() {
                                                passwordText = saved
                                                confirmPasswordText = saved
                                            }
                                        }
                                        .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                                    }
                                }

                                QuickZipPasswordStrengthBar(password: passwordText)

                                if let err = passwordFieldError {
                                    Text(err)
                                        .font(QuickSuiteTypography.caption)
                                        .foregroundStyle(palette.danger.fg)
                                }
                            }
                        }

                        GridRow(alignment: .top) {
                            Text("确认密码")
                                .font(QuickSuiteTypography.body)
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: QuickSuiteGeometry.formLabelWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                            VStack(alignment: .leading, spacing: 4) {
                                QuickZipInputField(
                                    placeholder: "再次输入以防输错（可选）",
                                    text: $confirmPasswordText,
                                    isSecure: !revealPassword,
                                    isError: confirmPasswordFieldError != nil,
                                    shakeTrigger: confirmPasswordShake,
                                    onSubmit: { submitCompress() }
                                )

                                if let err = confirmPasswordFieldError {
                                    Text(err)
                                        .font(QuickSuiteTypography.caption)
                                        .foregroundStyle(palette.danger.fg)
                                }
                            }
                        }
                    }
                }
            }

            Rectangle().fill(palette.divider).frame(height: 1)

            // Split volume size section with explicit uncompressed estimate note
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow(alignment: .top) {
                    Text("分卷大小")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, height: QuickSuiteGeometry.formControlHeight, alignment: .trailing)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 10) {
                            Picker("", selection: $splitPreset) {
                                ForEach(SplitSizePreset.allCases, id: \.self) { preset in
                                    Text(preset.displayTitle).tag(preset)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 170, height: QuickSuiteGeometry.formControlHeight)

                            if splitPreset == .custom {
                                HStack(spacing: 6) {
                                    QuickZipNumberField(placeholder: "MB", value: $customSplitMB)
                                        .frame(width: 88)
                                    Text("MB")
                                        .font(QuickSuiteTypography.body)
                                        .foregroundStyle(palette.secondaryText)
                                }
                            }

                            Spacer(minLength: 0)
                        }

                        if splitPreset != .none {
                            HStack(spacing: 6) {
                                Image(systemName: "square.stack.3d.up")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(palette.accent)
                                if let est = estimatedSplitVolumes {
                                    Text(
                                        est > 1
                                            ? "约 \(est) 个分卷（.001 起）· 按未压缩体积估算"
                                            : "未超出单卷上限，将输出单文件 · 按未压缩体积估算"
                                    )
                                    .font(QuickSuiteTypography.caption.monospacedDigit())
                                    .foregroundStyle(palette.secondaryText)
                                } else {
                                    Text("添加待压缩文件后实时估算分卷数（按未压缩体积估算）")
                                        .font(QuickSuiteTypography.caption)
                                        .foregroundStyle(palette.secondaryText)
                                }
                            }
                        }
                    }
                }
            }

            if busyState.isBusy {
                HStack(spacing: 6) {
                    Image(systemName: "hourglass")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.warning.fg)
                    Text("当前已有归档任务正在运行，请稍候")
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.warning.fg)
                }
                .padding(.top, 2)
            }
        }
        .padding(16)
        .quickZipCard()
    }

    // MARK: - Actions

    private func applyDefaultsIfNeeded() {
        guard !initializedFromDefaults else { return }
        initializedFromDefaults = true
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
            confirmPasswordText = saved
        }
    }

    private func consumePendingInputs() {
        guard !settings.pendingCompressInputs.isEmpty else { return }
        let incoming = settings.pendingCompressInputs
        settings.pendingCompressInputs = []
        appendInputs(incoming)
    }

    private func appendInputs(_ urls: [URL]) {
        var existingSet = Set(entries.map(\.url))
        var newURLs: [URL] = []
        for u in urls {
            let std = u.standardizedFileURL
            if existingSet.insert(std).inserted {
                newURLs.append(std)
            }
        }
        guard !newURLs.isEmpty else { return }

        if destinationURL == nil, let first = newURLs.first {
            destinationURL = first.deletingLastPathComponent()
        }

        for u in newURLs {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir)
            entries.append(CompressInputEntry(url: u, sizeBytes: 0, isDirectory: isDir.boolValue))
        }
        updateSuggestedNameIfNeeded()

        Task.detached(priority: .utility) {
            var computed: [URL: UInt64] = [:]
            for u in newURLs {
                computed[u] = QuickZipByteFormat.fileOrDirectorySize(at: u)
            }
            let snapshot = computed
            await MainActor.run {
                entries = entries.map { item in
                    if let sz = snapshot[item.url] {
                        return CompressInputEntry(url: item.url, sizeBytes: sz, isDirectory: item.isDirectory)
                    }
                    return item
                }
            }
        }
    }

    private func updateSuggestedNameIfNeeded() {
        guard !userEditedName else { return }
        if entries.count == 1, let single = entries.first {
            if single.isDirectory {
                baseName = single.url.lastPathComponent
            } else {
                let stem = single.url.deletingPathExtension().lastPathComponent
                baseName = stem.isEmpty ? single.url.lastPathComponent : stem
            }
        } else if entries.count > 1 {
            baseName = entries.first?.url.deletingLastPathComponent().lastPathComponent ?? "归档"
        }
    }

    private func addInputsViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            appendInputs(panel.urls)
        }
    }

    private func removeSelected() {
        entries.removeAll { selectedURLs.contains($0.url) }
        selectedURLs.removeAll()
        if entries.isEmpty {
            userEditedName = false
            baseName = ""
        } else {
            updateSuggestedNameIfNeeded()
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择此文件夹"
        if let hint = destinationURL {
            panel.directoryURL = hint
        }
        if panel.runModal() == .OK, let dir = panel.url {
            destinationURL = dir
        }
    }

    private func submitCompress() {
        guard !busyState.isBusy else { return }
        hasAttemptedSubmit = true

        if hasAnyBlockingValidationError {
            if entries.isEmpty || !duplicateNameKeys.isEmpty {
                filesShake += 1
            }
            if baseNameFieldError != nil {
                baseNameShake += 1
            }
            if destinationFieldError != nil {
                destinationShake += 1
            }
            if passwordFieldError != nil {
                passwordShake += 1
            }
            if confirmPasswordFieldError != nil {
                confirmPasswordShake += 1
            }
            return
        }

        guard let dest = destinationURL else { return }
        let usePassword = (format == .zip && enablePassword && !passwordText.isEmpty) ? passwordText : nil
        let useEnc: ArchiveWriteEncryption = usePassword != nil ? encryptionKind : .none

        let started = coordinator.startCreate(
            ownerWindowID: windowID,
            inputURLs: entries.map(\.url),
            destinationDirectory: dest,
            baseName: baseName,
            format: format,
            level: compressionLevel,
            ignoreMacOSMetadata: ignoreMacOSMetadata,
            password: usePassword,
            encryption: useEnc,
            splitVolumeSizeBytes: effectiveSplitBytes,
            isBackgroundSilent: false
        )
        if started {
            hasAttemptedSubmit = false
            settings.showBanner("已开始压缩「\(finalFileNamePreview)」…", isError: false)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let valid = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !valid.isEmpty else { return false }
        Task {
            var dropped: [URL] = []
            for p in valid {
                if let url = await loadFileURL(from: p) {
                    dropped.append(url)
                }
            }
            if !dropped.isEmpty {
                await MainActor.run {
                    appendInputs(dropped)
                }
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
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
