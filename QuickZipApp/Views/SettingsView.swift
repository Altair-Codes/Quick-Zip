import AppKit
import ArchiveCore
import SwiftUI

struct SettingsView: View {
    @Bindable var settings: QuickZipSettingsStore
    @Bindable var updateManager: QuickZipUpdateManager
    @Bindable var themeStore: QuickSuiteThemeStore
    let effectiveColorScheme: ColorScheme

    @State private var newKeychainPassword: String = ""
    @State private var showKeychainPasswordEditor: Bool = false
    @State private var showLicenses: Bool = false

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0"
    }

    private var engineVersions: EngineVersions {
        ArchiveEngine.versions()
    }

    private var licenseText: String {
        if let url = Bundle.main.url(forResource: "THIRD_PARTY_LICENSES", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return "libarchive \(engineVersions.libarchive) (BSD-2-Clause)\nXZ Utils / liblzma \(engineVersions.liblzma) (0BSD / Public Domain)"
    }

    private var appearanceModeItems: [QuickSpringSegmentItem<QuickSuiteAppearanceMode>] {
        QuickSuiteAppearanceMode.allCases.map {
            QuickSpringSegmentItem(value: $0, title: $0.displayTitle, systemImage: $0.systemImage)
        }
    }

    private var formatSegmentItems: [QuickSpringSegmentItem<WritableArchiveFormat>] {
        [
            QuickSpringSegmentItem(value: .zip, title: "ZIP"),
            QuickSpringSegmentItem(value: .sevenZip, title: "7z"),
            QuickSpringSegmentItem(value: .tarGz, title: "TAR.GZ"),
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
            QuickSpringSegmentItem(value: .aes256, title: "AES-256（推荐）"),
            QuickSpringSegmentItem(value: .zipCrypto, title: "ZipCrypto（兼容）"),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("设置")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.text)
                    Text("主题色板、后台静默运行、默认压缩与密码策略及安全预算")
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                QuickZipStatusPill(
                    text: updateManager.phase.hasAvailableUpdate ? "有新版本可更新" : "v\(appVersion) · 离线内核",
                    tone: updateManager.phase.hasAvailableUpdate ? .accent : .neutral
                )
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    appearanceThemeCard
                    backgroundAndDisplayCard
                    compressionDefaultsCard
                    extractionAndSafetyCard
                    appUpdateCard
                    aboutAndLicensesCard
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - 0. Dual-Mode Appearance & Natural Palettes

    private var appearanceThemeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Label("外观与主题色板", systemImage: "paintpalette")
                    .font(.headline)
                    .foregroundStyle(palette.text)
                Spacer()
                QuickSpringSegmentedControl(
                    items: appearanceModeItems,
                    selection: Binding(
                        get: { themeStore.appearanceMode },
                        set: { themeStore.appearanceMode = $0 }
                    )
                )
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12),
                ],
                spacing: 12
            ) {
                ForEach(QuickSuiteThemePreset.allCases) { preset in
                    themePresetCard(preset)
                }
            }

            Text("提示：也可单击顶栏右上角太阳/月亮按钮秒切白日或夜晚，右键恢复跟随系统。")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
        }
        .padding(16)
        .quickZipCard()
    }

    private func themePresetCard(_ preset: QuickSuiteThemePreset) -> some View {
        let isSelected = themeStore.preset == preset
        let light = preset.palette(isDark: false)
        let dark = preset.palette(isDark: true)

        return Button {
            guard themeStore.preset != preset else { return }
            withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.14)) {
                themeStore.preset = preset
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                // Split dual preview: left half Light, right half Dark
                HStack(spacing: 0) {
                    dualPaletteSwatchHalf(light, label: "日", alignment: .leading)
                    dualPaletteSwatchHalf(dark, label: "夜", alignment: .trailing)
                }
                .frame(height: 54)
                .clipShape(RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                )

                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(preset.displayName)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.text)
                            if preset == .classic {
                                Text("默认")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(palette.secondaryText)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(palette.subtleFill, in: Capsule())
                            }
                        }
                        Text(preset.subtitle)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.accent)
                            .transition(reduceMotion ? .identity : .scale.combined(with: .opacity))
                    } else {
                        Circle()
                            .strokeBorder(palette.border, lineWidth: 1.25)
                            .frame(width: 16, height: 16)
                    }
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: QuickSuiteRadii.panel - 1, style: .continuous)
                    .fill(isSelected ? palette.accent.opacity(effectiveColorScheme == .dark ? 0.12 : 0.06) : palette.subtleFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: QuickSuiteRadii.panel - 1, style: .continuous)
                    .strokeBorder(isSelected ? palette.accent : palette.border, lineWidth: isSelected ? 1.8 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: QuickSuiteRadii.panel - 1, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func dualPaletteSwatchHalf(_ p: QuickSuitePalette, label: String, alignment: Alignment) -> some View {
        ZStack(alignment: alignment) {
            p.canvas
            VStack(alignment: alignment == .leading ? .leading : .trailing, spacing: 5) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(p.accent)
                        .frame(width: 8, height: 8)
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(p.text.opacity(0.82))
                        .frame(width: 34, height: 4.5)
                }
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(p.surface)
                    .frame(height: 16)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(p.text.opacity(0.28))
                            .frame(height: 3.5)
                            .padding(.horizontal, 6),
                        alignment: .leading
                    )
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 1. Background & Display

    private var backgroundAndDisplayCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("后台静默与外观显示", systemImage: "menubar.rectangle")
                    .font(.headline)
                    .foregroundStyle(palette.text)
                Spacer()
                QuickZipStatusPill(
                    text: settings.preferences.showInDock ? "标准前台模式" : "后台静默模式",
                    tone: settings.preferences.showInDock ? .neutral : .green
                )
            }

            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 12) {
                GridRow {
                    Toggle("在程序坞（Dock）显示图标", isOn: Binding(
                        get: { settings.preferences.showInDock },
                        set: { settings.setShowInDock($0) }
                    ))
                    .toggleStyle(.switch)

                    Picker("界面语言", selection: Binding(
                        get: { settings.preferences.language },
                        set: { settings.preferences.language = $0; settings.persistPreferences() }
                    )) {
                        ForEach(AppLanguageMode.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
                    .frame(width: 220)
                }

                GridRow {
                    Toggle("在顶部菜单栏显示图标", isOn: Binding(
                        get: { settings.preferences.showMenuBarIcon },
                        set: { settings.setShowMenuBarIcon($0) }
                    ))
                    .toggleStyle(.switch)

                    Toggle("开机自动后台静默启动", isOn: Binding(
                        get: { settings.preferences.launchAtLogin },
                        set: { settings.setLaunchAtLogin($0) }
                    ))
                    .toggleStyle(.switch)
                }
            }

            if !settings.preferences.showInDock && !settings.preferences.showMenuBarIcon {
                Label(
                    "程序坞与菜单栏图标均已隐藏：后续可从 Spotlight、应用程序文件夹或 Finder 右键重新打开主窗口。",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            }
        }
        .padding(16)
        .quickZipCard()
    }

    // MARK: - 2. Compression, Password & Split Volume Defaults

    private var compressionDefaultsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("压缩默认项、密码与分卷大小", systemImage: "lock.doc")
                    .font(.headline)
                    .foregroundStyle(palette.text)
                Spacer()
                QuickZipStatusPill(
                    text: "\(settings.defaultFormat.fileExtension.uppercased()) · \(settings.preferences.defaultSplitPreset.displayTitle)",
                    tone: .accent
                )
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text("默认格式")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 112, alignment: .trailing)

                    QuickSpringSegmentedControl(
                        items: formatSegmentItems,
                        selection: Binding(
                            get: { settings.defaultFormat },
                            set: { settings.preferences.defaultFormatRaw = $0.rawValue; settings.persistPreferences() }
                        ),
                        expandFullWidth: true
                    )
                    .frame(maxWidth: 320)
                }

                GridRow {
                    Text("默认压缩级别")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 112, alignment: .trailing)

                    QuickSpringSegmentedControl(
                        items: levelSegmentItems,
                        selection: Binding(
                            get: { settings.defaultCompressionLevel },
                            set: { settings.preferences.defaultLevelRaw = $0.rawValue; settings.persistPreferences() }
                        ),
                        expandFullWidth: true
                    )
                    .frame(maxWidth: 320)
                }

                GridRow {
                    Text("默认加密算法")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 112, alignment: .trailing)

                    QuickSpringSegmentedControl(
                        items: encryptionSegmentItems,
                        selection: Binding(
                            get: { settings.defaultEncryption },
                            set: { settings.preferences.defaultEncryptionRaw = $0.rawValue; settings.persistPreferences() }
                        ),
                        expandFullWidth: true
                    )
                    .frame(maxWidth: 320)
                }

                GridRow {
                    Text("右键压缩密码")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 112, alignment: .trailing)

                    Picker("", selection: Binding(
                        get: { settings.preferences.quickCompressPasswordMode },
                        set: { settings.preferences.quickCompressPasswordMode = $0; settings.persistPreferences() }
                    )) {
                        ForEach(QuickCompressPasswordMode.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }

                GridRow {
                    Text("默认分卷大小")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 112, alignment: .trailing)

                    HStack(spacing: 10) {
                        Picker("", selection: Binding(
                            get: { settings.preferences.defaultSplitPreset },
                            set: { settings.preferences.defaultSplitPreset = $0; settings.persistPreferences() }
                        )) {
                            ForEach(SplitSizePreset.allCases, id: \.self) { preset in
                                Text(preset.displayTitle).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)

                        if settings.preferences.defaultSplitPreset == .custom {
                            TextField("MB", value: Binding(
                                get: { settings.preferences.customSplitSizeMB },
                                set: { settings.preferences.customSplitSizeMB = max(1, min($0, 65_536)); settings.persistPreferences() }
                            ), format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 82)
                            .monospacedDigit()
                            Text("MB")
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                }
            }

            Rectangle().fill(palette.divider).frame(height: 1)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("钥匙串默认压缩密码")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(palette.text)
                        Text(settings.hasSavedKeychainPassword
                             ? "已安全保存在 macOS 钥匙串中（绝不明文写入配置文件）。"
                             : "可预设一个常用加密密码供右键一键加密压缩或工作台快速填入。")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()

                    if settings.hasSavedKeychainPassword {
                        Button("清除密码", role: .destructive) {
                            settings.clearDefaultKeychainPassword()
                            newKeychainPassword = ""
                            showKeychainPasswordEditor = false
                        }
                        .buttonStyle(QuickZipSecondaryPillButtonStyle())
                    }

                    Button(showKeychainPasswordEditor ? "收起" : (settings.hasSavedKeychainPassword ? "修改密码…" : "设置默认密码…")) {
                        showKeychainPasswordEditor.toggle()
                    }
                    .buttonStyle(QuickZipSecondaryPillButtonStyle())
                }

                if showKeychainPasswordEditor {
                    HStack(spacing: 10) {
                        SecureField("输入要保存到钥匙串的默认压缩密码", text: $newKeychainPassword)
                            .textFieldStyle(.roundedBorder)
                        Button("保存到钥匙串") {
                            settings.saveDefaultKeychainPassword(newKeychainPassword)
                            newKeychainPassword = ""
                            showKeychainPasswordEditor = false
                        }
                        .buttonStyle(QuickZipPrimaryPillButtonStyle())
                        .disabled(newKeychainPassword.isEmpty)
                    }
                }
            }

            Rectangle().fill(palette.divider).frame(height: 1)

            HStack(spacing: 24) {
                Toggle("新建压缩包默认勾选使用密码", isOn: Binding(
                    get: { settings.preferences.defaultEnablePassword },
                    set: { settings.preferences.defaultEnablePassword = $0; settings.persistPreferences() }
                ))
                Toggle("默认忽略 .DS_Store 与 __MACOSX", isOn: Binding(
                    get: { settings.preferences.defaultIgnoreMacOSMetadata },
                    set: { settings.preferences.defaultIgnoreMacOSMetadata = $0; settings.persistPreferences() }
                ))
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(16)
        .quickZipCard()
    }

    // MARK: - 3. Extraction & Resource Safety

    private var extractionAndSafetyCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("解压行为与大文件安全预算", systemImage: "shield.lefthalf.filled")
                .font(.headline)
                .foregroundStyle(palette.text)

            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10) {
                GridRow {
                    Toggle("智能解压防套娃（单根文件夹不套双层）", isOn: Binding(
                        get: { settings.preferences.smartAntiNesting },
                        set: { settings.preferences.smartAntiNesting = $0; settings.persistPreferences() }
                    ))
                    .toggleStyle(.switch)

                    Toggle("完成后在 Finder 中选中结果", isOn: Binding(
                        get: { settings.preferences.revealInFinderAfterComplete },
                        set: { settings.preferences.revealInFinderAfterComplete = $0; settings.persistPreferences() }
                    ))
                    .toggleStyle(.switch)
                }

                GridRow {
                    Toggle("任务完成时播放轻量提示音", isOn: Binding(
                        get: { settings.preferences.playCompletionSound },
                        set: { settings.preferences.playCompletionSound = $0; settings.persistPreferences() }
                    ))
                    .toggleStyle(.switch)

                    Toggle("全部解压成功后将原压缩包移至废纸篓", isOn: Binding(
                        get: { settings.preferences.moveArchiveToTrashAfterExtract },
                        set: { settings.preferences.moveArchiveToTrashAfterExtract = $0; settings.persistPreferences() }
                    ))
                    .toggleStyle(.switch)
                }
            }

            Rectangle().fill(palette.divider).frame(height: 1)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("解码内存上限")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 112, alignment: .trailing)

                    HStack(spacing: 12) {
                        Picker("", selection: Binding(
                            get: { settings.preferences.decoderMemoryLimitMiB },
                            set: { settings.preferences.decoderMemoryLimitMiB = $0; settings.persistPreferences() }
                        )) {
                            Text("128 MiB（最省内存）").tag(128)
                            Text("256 MiB（均衡推荐）").tag(256)
                            Text("512 MiB（大字典 7z）").tag(512)
                            Text("1024 MiB（高内存）").tag(1024)
                        }
                        .labelsHidden()
                        .frame(width: 210)

                        Text("在分配超大 LZMA/PPMd 字典前拦截异常高内存压缩包")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }

                GridRow {
                    Text("单次展开上限")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 112, alignment: .trailing)

                    HStack(spacing: 12) {
                        Picker("", selection: Binding(
                            get: { settings.preferences.maxExpandedSizeGiB },
                            set: { settings.preferences.maxExpandedSizeGiB = $0; settings.persistPreferences() }
                        )) {
                            Text("16 GiB").tag(16)
                            Text("32 GiB（推荐）").tag(32)
                            Text("64 GiB").tag(64)
                            Text("128 GiB").tag(128)
                        }
                        .labelsHidden()
                        .frame(width: 210)

                        Text("防范压缩炸弹写满磁盘，配合原子防覆盖提交保障文件安全")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
        }
        .padding(16)
        .quickZipCard()
    }

    // MARK: - 4. In-App Hot Update (GitHub Releases)

    private var appUpdateCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("应用内更新（GitHub Releases）", systemImage: "arrow.down.circle")
                    .font(.headline)
                    .foregroundStyle(palette.text)
                Spacer()
                QuickZipStatusPill(
                    text: "v\(updateManager.currentVersion) (Build \(updateManager.currentBuild) · \(updateManager.currentArch))",
                    tone: .neutral
                )
            }

            Text("更新源：https://github.com/\(QuickZipUpdateConstants.repositoryOwner)/\(QuickZipUpdateConstants.repositoryName)/releases（压缩/解压核心全程离线，仅检查更新时请求 GitHub）")
                .font(.caption)
                .foregroundStyle(palette.secondaryText)

            switch updateManager.phase {
            case .idle:
                if let checked = updateManager.lastCheckedAt {
                    Text("上次检查：\(checked.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                }
            case .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在拉取最新 update-manifest.json …")
                        .font(.callout)
                }
            case let .upToDate(ver):
                Label("当前已安装最新版本（v\(ver)）。", systemImage: "checkmark.seal.fill")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.green)
            case let .available(manifest, asset):
                VStack(alignment: .leading, spacing: 8) {
                    Text("发现新版本 v\(manifest.version) (Build \(manifest.build)) · \(QuickZipByteFormat.string(asset.sizeBytes))")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.accent)
                    if !manifest.releaseNotes.isEmpty {
                        Text(manifest.releaseNotes)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(4)
                    }
                    HStack(spacing: 10) {
                        Button("立即下载更新并重启") {
                            Task { await updateManager.downloadAndInstallUpdate() }
                        }
                        .buttonStyle(QuickZipPrimaryPillButtonStyle())
                        Button("前往 Releases 页面") {
                            updateManager.openReleasesPage()
                        }
                        .buttonStyle(QuickZipSecondaryPillButtonStyle())
                    }
                }
            case let .downloading(progress):
                ProgressView(value: progress) {
                    Text("正在下载更新包：\(Int((progress * 100).rounded()))%")
                        .font(.callout)
                        .monospacedDigit()
                }
            case .verifying:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在校验 SHA-256 与代码签名…")
                        .font(.callout)
                }
            case .installing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在原子替换应用并重启…")
                        .font(.callout)
                }
            case let .failed(msg):
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                Toggle("启动时自动静默检查更新", isOn: $updateManager.autoCheckOnLaunch)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                Button("检查更新") {
                    Task { await updateManager.checkForUpdates(silent: false) }
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle())
                .disabled(updateManager.phase.isBusy)
            }
        }
        .padding(16)
        .quickZipCard()
    }

    // MARK: - 5. About & Open-Source Licenses

    private var aboutAndLicensesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("快捷压缩 · QuickZip v\(appVersion)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(palette.text)
                    Text("\(engineVersions.libarchive) · liblzma \(engineVersions.liblzma) · 零 Homebrew 依赖 · 纯离线")
                        .font(.caption.monospaced())
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
            }

            DisclosureGroup("第三方开源许可", isExpanded: $showLicenses) {
                ScrollView {
                    Text(licenseText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(palette.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(height: 150)
                .background(palette.canvas, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                )
            }
        }
        .padding(16)
        .quickZipCard()
    }
}
