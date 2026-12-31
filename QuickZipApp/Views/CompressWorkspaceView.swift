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
/// supports per-item & total size inspection, ZIP AES-256 / ZipCrypto password protection,
/// multi-volume split archive sizing with live volume count estimate, and drag-and-drop.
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

    @State private var isDropTargeted: Bool = false
    @State private var initializedFromDefaults: Bool = false

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var formatSegmentItems: [QuickSpringSegmentItem<WritableArchiveFormat>] {
        [
            QuickSpringSegmentItem(value: .zip, title: "ZIP（通用 / 支持加密）"),
            QuickSpringSegmentItem(value: .sevenZip, title: "7z（高压缩比）"),
            QuickSpringSegmentItem(value: .tarGz, title: "TAR.GZ（Unix 归档）"),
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

    private var validationReason: String? {
        if busyState.isBusy {
            return "当前已有归档任务正在运行，请稍候"
        }
        if entries.isEmpty {
            return "请先拖入或添加至少一个待压缩文件或文件夹"
        }
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." || trimmed.contains("/") || trimmed.contains(":") {
            return "请输入有效的压缩包名称"
        }
        if !duplicateNameKeys.isEmpty {
            return "待压缩列表中存在重名项，请先移除冲突文件"
        }
        if format == .zip && enablePassword {
            if passwordText.isEmpty {
                return "已启用密码保护，请输入加密密码"
            }
            if !confirmPasswordText.isEmpty && passwordText != confirmPasswordText {
                return "两次输入的密码不一致"
            }
        }
        if destinationURL == nil {
            return "请选择保存位置"
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Page Header
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("快捷压缩")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.text)
                    Text("支持 ZIP AES-256 加密、自定义分卷大小与原始体积实时估算")
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()

                if !entries.isEmpty {
                    QuickZipStatusPill(
                        text: "共 \(entries.count) 项 · \(QuickZipByteFormat.string(totalInputBytes))",
                        tone: .accent
                    )
                }

                Button {
                    addInputsViaPanel()
                } label: {
                    Label("添加文件…", systemImage: "plus")
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle())

                Button {
                    submitCompress()
                } label: {
                    Label("开始压缩", systemImage: "archivebox.fill")
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle())
                .disabled(validationReason != nil)
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    filesListCard
                    formatAndOutputCard
                    securityAndSplitCard
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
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
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("待压缩文件", systemImage: "doc.on.doc")
                    .font(.headline)
                Spacer()
                if !selectedURLs.isEmpty {
                    Button("移除所选") {
                        removeSelected()
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                    .font(.callout)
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
                    .font(.callout)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(isDropTargeted ? palette.accent : palette.secondaryText)
                    Text(isDropTargeted ? "松开即可加入压缩列表" : "将文件或文件夹拖放到此处，或点击右上角「添加文件…」")
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 118)
                .background(isDropTargeted ? palette.accent.opacity(0.06) : Color.clear)
            } else {
                List(entries, selection: $selectedURLs) { entry in
                    HStack(spacing: 10) {
                        Image(nsImage: SystemIconCache.shared.icon(forFileURL: entry.url))
                            .resizable()
                            .frame(width: 20, height: 20)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.url.lastPathComponent)
                                .font(.system(size: 13))
                                .foregroundStyle(palette.text)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if duplicateNameKeys.contains(SafePathValidator.canonicalCollisionKey(for: [entry.url.lastPathComponent])) {
                                Text("重名冲突：\(entry.url.deletingLastPathComponent().path)")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                        }
                        Spacer()
                        Text(QuickZipByteFormat.string(entry.sizeBytes))
                            .font(.callout.monospacedDigit())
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
        .clipShape(RoundedRectangle(cornerRadius: QuickSuiteRadii.panel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: QuickSuiteRadii.panel, style: .continuous)
                .strokeBorder(palette.accent.opacity(isDropTargeted ? 0.65 : 0), lineWidth: 2)
        )
        .quickZipCard()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isDropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private var formatAndOutputCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("输出与格式", systemImage: "slider.horizontal.3")
                    .font(.headline)
                    .foregroundStyle(palette.text)
                Spacer()
                Text(finalFileNamePreview)
                    .font(.caption.monospaced())
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text("压缩包名称")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 86, alignment: .trailing)

                    HStack(spacing: 8) {
                        TextField("输入名称（不含扩展名）", text: $baseName)
                            .textFieldStyle(.roundedBorder)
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
                            .font(.callout.monospaced().weight(.medium))
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                    }
                }

                GridRow {
                    Text("归档格式")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 86, alignment: .trailing)

                    QuickSpringSegmentedControl(
                        items: formatSegmentItems,
                        selection: $format,
                        expandFullWidth: true
                    )
                }

                GridRow {
                    Text("压缩级别")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 86, alignment: .trailing)

                    VStack(alignment: .leading, spacing: 4) {
                        QuickSpringSegmentedControl(
                            items: levelSegmentItems,
                            selection: $compressionLevel,
                            expandFullWidth: true
                        )

                        Text(L10n.compressionLevelHelp(compressionLevel))
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }

                GridRow {
                    Text("保存到")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 86, alignment: .trailing)

                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "folder.fill")
                                .foregroundStyle(destinationURL != nil ? palette.accent : palette.secondaryText)
                            Text(destinationURL?.path ?? "未选择保存目录…")
                                .font(.callout)
                                .foregroundStyle(destinationURL != nil ? palette.text : palette.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))

                        Button("选择…") {
                            chooseDestination()
                        }
                        .buttonStyle(QuickZipSecondaryPillButtonStyle())
                    }
                }
            }

            Toggle("忽略 macOS 系统元数据文件（.DS_Store、__MACOSX）", isOn: $ignoreMacOSMetadata)
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.leading, 102)
        }
        .padding(16)
        .quickZipCard()
    }

    private var securityAndSplitCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("密码保护与分卷大小", systemImage: "lock.shield")
                .font(.headline)
                .foregroundStyle(palette.text)

            // Password section
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Toggle("压缩文件使用密码加密（ZIP）", isOn: $enablePassword)
                        .toggleStyle(.switch)
                        .disabled(format != .zip)

                    Spacer()

                    if format != .zip {
                        QuickZipStatusPill(text: "仅 ZIP 格式支持加密创建", tone: .neutral)
                    } else if enablePassword {
                        QuickZipStatusPill(text: encryptionKind == .aes256 ? "WinZip AES-256" : "传统 ZipCrypto", tone: .green)
                    }
                }

                if format == .zip && enablePassword {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                        GridRow {
                            Text("加密算法")
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 86, alignment: .trailing)

                            QuickSpringSegmentedControl(
                                items: encryptionSegmentItems,
                                selection: $encryptionKind,
                                expandFullWidth: true
                            )
                        }

                        GridRow {
                            Text("加密密码")
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 86, alignment: .trailing)

                            HStack(spacing: 8) {
                                Group {
                                    if revealPassword {
                                        TextField("输入加密密码", text: $passwordText)
                                    } else {
                                        SecureField("输入加密密码", text: $passwordText)
                                    }
                                }
                                .textFieldStyle(.roundedBorder)

                                Button {
                                    revealPassword.toggle()
                                } label: {
                                    Image(systemName: revealPassword ? "eye.slash" : "eye")
                                }
                                .buttonStyle(.borderless)
                                .help(revealPassword ? "隐藏密码" : "显示密码")

                                if settings.hasSavedKeychainPassword {
                                    Button("填入默认密码") {
                                        if let saved = KeychainPasswordStore.loadPassword() {
                                            passwordText = saved
                                            confirmPasswordText = saved
                                        }
                                    }
                                    .buttonStyle(QuickZipSecondaryPillButtonStyle())
                                    .controlSize(.small)
                                }
                            }
                        }

                        GridRow {
                            Text("确认密码")
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 86, alignment: .trailing)

                            Group {
                                if revealPassword {
                                    TextField("再次输入以防输错（可选）", text: $confirmPasswordText)
                                } else {
                                    SecureField("再次输入以防输错（可选）", text: $confirmPasswordText)
                                }
                            }
                            .textFieldStyle(.roundedBorder)
                        }
                    }
                }
            }

            Rectangle().fill(palette.divider).frame(height: 1)

            // Split volume size section
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("分卷大小")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 86, alignment: .trailing)

                    HStack(spacing: 10) {
                        Picker("", selection: $splitPreset) {
                            ForEach(SplitSizePreset.allCases, id: \.self) { preset in
                                Text(preset.displayTitle).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)

                        if splitPreset == .custom {
                            HStack(spacing: 6) {
                                TextField("MB", value: $customSplitMB, format: .number)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 84)
                                    .monospacedDigit()
                                Text("MB")
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }

                        Spacer()

                        if let est = estimatedSplitVolumes {
                            QuickZipStatusPill(
                                text: est > 1 ? "约 \(est) 个分卷（.001 起）" : "未超出单卷上限，将输出单文件",
                                tone: est > 1 ? .accent : .neutral
                            )
                        }
                    }
                }
            }

            if let reason = validationReason {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(palette.secondaryText)
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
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

        // Suggest destination immediately from first source parent
        if destinationURL == nil, let first = newURLs.first {
            destinationURL = first.deletingLastPathComponent()
        }

        // Insert quickly with 0 size then compute exact sizes asynchronously off main thread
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
        guard validationReason == nil, let dest = destinationURL else { return }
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
