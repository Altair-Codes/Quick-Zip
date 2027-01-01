import AppKit
import ArchiveCore
import SwiftUI

struct SettingsView: View {
    @Bindable var settings: QuickZipSettingsStore
    @Bindable var updateManager: QuickZipUpdateManager
    @Bindable var themeStore: QuickSuiteThemeStore
    let effectiveColorScheme: ColorScheme

    private enum SettingsAnchor: String, CaseIterable, Identifiable {
        case appearance
        case background
        case compression
        case extraction
        case update
        case about

        var id: String { rawValue }

        var title: String {
            switch self {
            case .appearance: return "外观主题"
            case .background: return "后台显示"
            case .compression: return "压缩密码"
            case .extraction: return "解压安全"
            case .update: return "应用更新"
            case .about: return "关于许可"
            }
        }

        var systemImage: String {
            switch self {
            case .appearance: return "paintpalette"
            case .background: return "menubar.rectangle"
            case .compression: return "lock.doc"
            case .extraction: return "shield.lefthalf.filled"
            case .update: return "arrow.down.circle"
            case .about: return "info.circle"
            }
        }
    }

    @State private var activeAnchor: SettingsAnchor = .appearance
    @State private var hoveredAnchor: SettingsAnchor? = nil
    @State private var hoveredPreset: QuickSuiteThemePreset? = nil
    @State private var newKeychainPassword: String = ""
    @State private var showKeychainPasswordEditor: Bool = false
    @State private var showLicenses: Bool = false
    @Namespace private var anchorNamespace

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.0"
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
        ScrollViewReader { scrollProxy in
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("设置")
                            .font(QuickSuiteTypography.pageTitle)
                            .foregroundStyle(palette.text)
                        Text("主题色板、后台静默运行、默认压缩与密码策略及安全预算")
                            .font(QuickSuiteTypography.body)
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                    if updateManager.phase.hasAvailableUpdate {
                        Button {
                            scrollToAnchor(.update, proxy: scrollProxy)
                        } label: {
                            QuickZipStatusPill(text: "发现新版本可更新", tone: .accent)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("v\(appVersion)")
                            .font(QuickSuiteTypography.mono.monospacedDigit())
                            .foregroundStyle(palette.tertiaryText)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 10)

                // Quick anchor jump bar pinned above scrollable settings cards
                quickAnchorBar(proxy: scrollProxy)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        appearanceThemeCard
                            .id(SettingsAnchor.appearance)
                        backgroundAndDisplayCard
                            .id(SettingsAnchor.background)
                        compressionDefaultsCard
                            .id(SettingsAnchor.compression)
                        extractionAndSafetyCard
                            .id(SettingsAnchor.extraction)
                        appUpdateCard
                            .id(SettingsAnchor.update)
                        aboutAndLicensesCard
                            .id(SettingsAnchor.about)
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    // MARK: - Quick Anchor Navigation Strip

    private func quickAnchorBar(proxy: ScrollViewProxy) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(SettingsAnchor.allCases) { anchor in
                    let isActive = activeAnchor == anchor
                    let isHovered = hoveredAnchor == anchor
                    Button {
                        scrollToAnchor(anchor, proxy: proxy)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: anchor.systemImage)
                                .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                            Text(anchor.title)
                                .font(.system(size: QuickSuiteTypography.captionSize + 1, weight: isActive ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isActive ? palette.selectionFg : palette.secondaryText)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background {
                            if isActive {
                                RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                                    .fill(palette.selectionBg)
                                    .matchedGeometryEffect(id: "settingsAnchorBg", in: anchorNamespace)
                            } else if isHovered {
                                RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                                    .fill(palette.hoverFill)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        withAnimation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion)) {
                            if hovering {
                                hoveredAnchor = anchor
                            } else if hoveredAnchor == anchor {
                                hoveredAnchor = nil
                            }
                        }
                    }
                    .accessibilityAddTraits(isActive ? .isSelected : [])
                }
            }
            .padding(3)
            .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item + 3, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: QuickSuiteRadii.item + 3, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 1)
            )
        }
    }

    private func scrollToAnchor(_ anchor: SettingsAnchor, proxy: ScrollViewProxy) {
        withAnimation(QuickSuiteSprings.gentle.animation(reduceMotion: reduceMotion)) {
            activeAnchor = anchor
            proxy.scrollTo(anchor, anchor: .top)
        }
    }

    // MARK: - 0. Dual-Mode Appearance & Real Mini UI Palette Thumbnails

    private var appearanceThemeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Label("外观与主题色板", systemImage: "paintpalette")
                    .font(QuickSuiteTypography.title)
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
                .font(QuickSuiteTypography.caption)
                .foregroundStyle(palette.secondaryText)
        }
        .padding(16)
        .quickZipCard()
    }

    private func themePresetCard(_ preset: QuickSuiteThemePreset) -> some View {
        let isSelected = themeStore.preset == preset
        let isHovered = hoveredPreset == preset
        let light = preset.palette(isDark: false)
        let dark = preset.palette(isDark: true)
        let cardShape = RoundedRectangle(cornerRadius: QuickSuiteRadii.panel - 1, style: .continuous)
        let thumbShape = RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)

        return Button {
            guard themeStore.preset != preset else { return }
            withAnimation(QuickSuiteSprings.gentle.animation(reduceMotion: reduceMotion)) {
                themeStore.preset = preset
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                // Real split Light / Dark mini workbench UI thumbnail
                HStack(spacing: 0) {
                    miniWorkbenchHalf(light, isDarkHalf: false)
                    Rectangle()
                        .fill(palette.border)
                        .frame(width: 1)
                    miniWorkbenchHalf(dark, isDarkHalf: true)
                }
                .frame(height: 82)
                .saturation(isSelected ? 1.0 : (isHovered ? 0.92 : 0.72))
                .opacity(isSelected ? 1.0 : (isHovered ? 0.92 : 0.76))
                .clipShape(thumbShape)
                .overlay(
                    thumbShape.strokeBorder(
                        isSelected ? palette.accent.opacity(0.65) : palette.border,
                        lineWidth: 1
                    )
                )

                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(preset.displayName)
                                .font(.system(size: QuickSuiteTypography.bodySize, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? palette.text : palette.text.opacity(isHovered ? 0.92 : 0.78))
                            if preset == .classic {
                                Text("· 默认")
                                    .font(QuickSuiteTypography.caption)
                                    .foregroundStyle(palette.tertiaryText)
                            }
                        }
                        Text(preset.subtitle)
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(isSelected ? palette.secondaryText : palette.tertiaryText)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
            }
            .padding(10)
            .background(
                cardShape.fill(
                    isSelected
                        ? palette.selectionBg
                        : (isHovered ? palette.hoverFill : palette.subtleFill)
                )
            )
            .overlay(
                cardShape.strokeBorder(
                    isSelected ? palette.accent : (isHovered ? palette.controlBorder : palette.border.opacity(0.75)),
                    lineWidth: isSelected ? 2 : 1
                )
            )
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    ZStack {
                        Circle()
                            .fill(palette.elevated)
                            .frame(width: 24, height: 24)
                            .shadow(color: Color.black.opacity(effectiveColorScheme == .dark ? 0.42 : 0.16), radius: 4, x: 0, y: 1.5)
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(palette.accent)
                    }
                    .padding(.top, 5)
                    .padding(.trailing, 5)
                    .transition(reduceMotion ? .identity : .scale(scale: 0.65).combined(with: .opacity))
                }
            }
            .opacity(isSelected ? 1.0 : (isHovered ? 0.94 : 0.80))
            .contentShape(cardShape)
            .animation(QuickSuiteSprings.bouncy.animation(reduceMotion: reduceMotion), value: isSelected)
            .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredPreset = preset
            } else if hoveredPreset == preset {
                hoveredPreset = nil
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Faithful miniature representation of the QuickZip workbench (topbar, traffic lights,
    /// floating sidebar with 12% accent + 3pt left bar selection, and elevated content card).
    private func miniWorkbenchHalf(_ p: QuickSuitePalette, isDarkHalf: Bool) -> some View {
        ZStack {
            p.canvas

            // Mini dual-hue ambient wash matching actual window backdrop
            RadialGradient(
                colors: [p.ambientPrimary.opacity(isDarkHalf ? 0.28 : 0.20), .clear],
                center: .topLeading,
                startRadius: 2,
                endRadius: 68
            )
            RadialGradient(
                colors: [p.ambientSecondary.opacity(isDarkHalf ? 0.22 : 0.16), .clear],
                center: .bottomTrailing,
                startRadius: 2,
                endRadius: 62
            )

            VStack(spacing: 4) {
                // Mini topbar (coaxial traffic lights + glass title/action capsules)
                HStack(spacing: 3) {
                    if !isDarkHalf {
                        HStack(spacing: 2.5) {
                            Circle().fill(Color(hex: 0xFF5F57)).frame(width: 3.5, height: 3.5)
                            Circle().fill(Color(hex: 0xFEBC2E)).frame(width: 3.5, height: 3.5)
                            Circle().fill(Color(hex: 0x28C840)).frame(width: 3.5, height: 3.5)
                        }
                    } else {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(p.text.opacity(0.20))
                            .frame(width: 14, height: 3)
                    }

                    Spacer(minLength: 2)

                    Capsule()
                        .fill(p.elevated.opacity(isDarkHalf ? 0.78 : 0.85))
                        .overlay(Capsule().strokeBorder(p.border, lineWidth: 0.5))
                        .frame(width: 28, height: 7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                .fill(p.text.opacity(0.55))
                                .frame(width: 14, height: 2)
                        )

                    Spacer(minLength: 2)

                    if isDarkHalf {
                        Capsule()
                            .fill(p.elevated.opacity(0.75))
                            .overlay(Capsule().strokeBorder(p.border, lineWidth: 0.5))
                            .frame(width: 18, height: 7)
                            .overlay(
                                Circle()
                                    .fill(p.accent)
                                    .frame(width: 3.5, height: 3.5),
                                alignment: .trailing
                            )
                            .padding(.trailing, 1)
                    } else {
                        Color.clear.frame(width: 10, height: 7)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 5)

                // Mini sidebar + content card
                HStack(spacing: 4) {
                    // Mini floating sidebar with 12% accent bg + left accent bar
                    VStack(alignment: .leading, spacing: 3.5) {
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(p.selectionBg)
                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                .fill(p.selectionIndicator)
                                .frame(width: 2, height: 6)
                                .padding(.leading, 1)
                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                .fill(p.selectionFg)
                                .frame(width: 18, height: 2.2)
                                .padding(.leading, 5)
                        }
                        .frame(height: 9)

                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(p.text.opacity(0.30))
                            .frame(width: 15, height: 2.2)
                            .padding(.leading, 5)

                        RoundedRectangle(cornerRadius: 1, style: .continuous)
                            .fill(p.text.opacity(0.22))
                            .frame(width: 19, height: 2.2)
                            .padding(.leading, 5)

                        Spacer(minLength: 0)
                    }
                    .padding(3.5)
                    .frame(width: 36)
                    .frame(maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(p.sidebar.opacity(0.88))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .strokeBorder(p.border, lineWidth: 0.5)
                            )
                    )

                    // Mini content shell with elevated card + accent pill CTA
                    VStack(alignment: .leading, spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(p.text.opacity(0.72))
                            .frame(width: 28, height: 3)

                        VStack(alignment: .leading, spacing: 3) {
                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                .fill(p.text.opacity(0.28))
                                .frame(height: 2.5)
                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                .fill(p.text.opacity(0.18))
                                .frame(width: 34, height: 2.5)
                            HStack(spacing: 3) {
                                Capsule()
                                    .fill(p.accent)
                                    .frame(width: 18, height: 5.5)
                                Capsule()
                                    .fill(p.surface)
                                    .frame(width: 14, height: 5.5)
                            }
                            .padding(.top, 2)
                        }
                        .padding(5)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(p.elevated)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(p.border, lineWidth: 0.5)
                                )
                        )
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(p.surface.opacity(isDarkHalf ? 0.52 : 0.48))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .strokeBorder(p.border, lineWidth: 0.5)
                            )
                    )
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 1. Background & Display (Zero Normal-State Pills)

    private var backgroundAndDisplayCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("后台静默与外观显示", systemImage: "menubar.rectangle")
                .font(QuickSuiteTypography.title)
                .foregroundStyle(palette.text)

            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 12) {
                GridRow {
                    Toggle("在程序坞（Dock）显示图标", isOn: Binding(
                        get: { settings.preferences.showInDock },
                        set: { settings.setShowInDock($0) }
                    ))
                    .font(QuickSuiteTypography.body)
                    .toggleStyle(.switch)

                    Picker("界面语言", selection: Binding(
                        get: { settings.preferences.language },
                        set: { settings.preferences.language = $0; settings.persistPreferences() }
                    )) {
                        ForEach(AppLanguageMode.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
                    .font(QuickSuiteTypography.body)
                    .frame(width: 220)
                }

                GridRow {
                    Toggle("在顶部菜单栏显示图标", isOn: Binding(
                        get: { settings.preferences.showMenuBarIcon },
                        set: { settings.setShowMenuBarIcon($0) }
                    ))
                    .font(QuickSuiteTypography.body)
                    .toggleStyle(.switch)

                    Toggle("开机自动后台静默启动", isOn: Binding(
                        get: { settings.preferences.launchAtLogin },
                        set: { settings.setLaunchAtLogin($0) }
                    ))
                    .font(QuickSuiteTypography.body)
                    .toggleStyle(.switch)
                }
            }

            if !settings.preferences.showInDock && !settings.preferences.showMenuBarIcon {
                Label(
                    "程序坞与菜单栏图标均已隐藏：后续可从 Spotlight、应用程序文件夹或 Finder 右键重新打开主窗口。",
                    systemImage: "exclamationmark.circle"
                )
                .font(QuickSuiteTypography.caption)
                .foregroundStyle(palette.warning.fg)
            }
        }
        .padding(16)
        .quickZipCard()
    }

    // MARK: - 2. Compression, Password & Split Volume Defaults (Zero Normal-State Pills)

    private var compressionDefaultsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("压缩默认项、密码与分卷大小", systemImage: "lock.doc")
                .font(QuickSuiteTypography.title)
                .foregroundStyle(palette.text)

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("默认格式")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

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
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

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
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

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
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

                    Picker("", selection: Binding(
                        get: { settings.preferences.quickCompressPasswordMode },
                        set: { settings.preferences.quickCompressPasswordMode = $0; settings.persistPreferences() }
                    )) {
                        ForEach(QuickCompressPasswordMode.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320, minHeight: QuickSuiteGeometry.formControlHeight)
                }

                GridRow {
                    Text("默认分卷大小")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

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
                        .frame(width: 170, height: QuickSuiteGeometry.formControlHeight)

                        if settings.preferences.defaultSplitPreset == .custom {
                            QuickZipNumberField(
                                placeholder: "MB",
                                value: Binding(
                                    get: { settings.preferences.customSplitSizeMB },
                                    set: { settings.preferences.customSplitSizeMB = max(1, min($0, 65_536)); settings.persistPreferences() }
                                )
                            )
                            .frame(width: 84)
                            Text("MB")
                                .font(QuickSuiteTypography.body)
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
                            .font(QuickSuiteTypography.bodyMedium)
                            .foregroundStyle(palette.text)
                        Text(settings.hasSavedKeychainPassword
                             ? "已安全保存在 macOS 钥匙串中（绝不明文写入配置文件）。"
                             : "可预设一个常用加密密码供右键一键加密压缩或工作台快速填入。")
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()

                    if settings.hasSavedKeychainPassword {
                        Button("清除密码", role: .destructive) {
                            settings.clearDefaultKeychainPassword()
                            newKeychainPassword = ""
                            showKeychainPasswordEditor = false
                        }
                        .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                    }

                    Button(showKeychainPasswordEditor ? "收起" : (settings.hasSavedKeychainPassword ? "修改密码…" : "设置默认密码…")) {
                        showKeychainPasswordEditor.toggle()
                    }
                    .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                }

                if showKeychainPasswordEditor {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            QuickZipInputField(
                                placeholder: "输入要保存到钥匙串的默认压缩密码",
                                text: $newKeychainPassword,
                                isSecure: true,
                                autoFocus: true,
                                onSubmit: {
                                    guard !newKeychainPassword.isEmpty else { return }
                                    settings.saveDefaultKeychainPassword(newKeychainPassword)
                                    newKeychainPassword = ""
                                    showKeychainPasswordEditor = false
                                }
                            )
                            Button("保存到钥匙串") {
                                settings.saveDefaultKeychainPassword(newKeychainPassword)
                                newKeychainPassword = ""
                                showKeychainPasswordEditor = false
                            }
                            .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                            .disabled(newKeychainPassword.isEmpty)
                        }

                        QuickZipPasswordStrengthBar(password: newKeychainPassword)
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
            .font(QuickSuiteTypography.body)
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
                .font(QuickSuiteTypography.title)
                .foregroundStyle(palette.text)

            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10) {
                GridRow {
                    Toggle("智能解压防套娃（单根文件夹不套双层）", isOn: Binding(
                        get: { settings.preferences.smartAntiNesting },
                        set: { settings.preferences.smartAntiNesting = $0; settings.persistPreferences() }
                    ))
                    .font(QuickSuiteTypography.body)
                    .toggleStyle(.switch)

                    Toggle("完成后在 Finder 中选中结果", isOn: Binding(
                        get: { settings.preferences.revealInFinderAfterComplete },
                        set: { settings.preferences.revealInFinderAfterComplete = $0; settings.persistPreferences() }
                    ))
                    .font(QuickSuiteTypography.body)
                    .toggleStyle(.switch)
                }

                GridRow {
                    Toggle("任务完成时播放轻量提示音", isOn: Binding(
                        get: { settings.preferences.playCompletionSound },
                        set: { settings.preferences.playCompletionSound = $0; settings.persistPreferences() }
                    ))
                    .font(QuickSuiteTypography.body)
                    .toggleStyle(.switch)

                    Toggle("全部解压成功后将原压缩包移至废纸篓", isOn: Binding(
                        get: { settings.preferences.moveArchiveToTrashAfterExtract },
                        set: { settings.preferences.moveArchiveToTrashAfterExtract = $0; settings.persistPreferences() }
                    ))
                    .font(QuickSuiteTypography.body)
                    .toggleStyle(.switch)
                }
            }

            Rectangle().fill(palette.divider).frame(height: 1)

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("解码内存上限")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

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
                        .frame(width: 210, height: QuickSuiteGeometry.formControlHeight)

                        Text("在分配超大 LZMA/PPMd 字典前拦截异常高内存压缩包")
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }

                GridRow {
                    Text("单次展开上限")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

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
                        .frame(width: 210, height: QuickSuiteGeometry.formControlHeight)

                        Text("防范压缩炸弹写满磁盘，配合原子防覆盖提交保障文件安全")
                            .font(QuickSuiteTypography.caption)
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
                    .font(QuickSuiteTypography.title)
                    .foregroundStyle(palette.text)
                Spacer()
                Text("v\(updateManager.currentVersion) (Build \(updateManager.currentBuild) · \(updateManager.currentArch))")
                    .font(QuickSuiteTypography.mono.monospacedDigit())
                    .foregroundStyle(palette.tertiaryText)
            }

            Text("更新源：https://github.com/\(QuickZipUpdateConstants.repositoryOwner)/\(QuickZipUpdateConstants.repositoryName)/releases（压缩/解压核心全程离线，仅检查更新时请求 GitHub）")
                .font(QuickSuiteTypography.caption)
                .foregroundStyle(palette.secondaryText)

            switch updateManager.phase {
            case .idle:
                if let checked = updateManager.lastCheckedAt {
                    Text("上次检查：\(checked.formatted(date: .abbreviated, time: .shortened))")
                        .font(QuickSuiteTypography.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)
                }
            case .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在拉取最新 update-manifest.json …")
                        .font(QuickSuiteTypography.body)
                }
            case let .upToDate(ver):
                Label("当前已安装最新版本（v\(ver)）。", systemImage: "checkmark.seal.fill")
                    .font(QuickSuiteTypography.body.monospacedDigit())
                    .foregroundStyle(palette.success.fg)
            case let .available(manifest, asset):
                VStack(alignment: .leading, spacing: 8) {
                    Text("发现新版本 v\(manifest.version) (Build \(manifest.build)) · \(QuickZipByteFormat.string(asset.sizeBytes))")
                        .font(QuickSuiteTypography.bodyMedium.monospacedDigit())
                        .foregroundStyle(palette.accent)
                    if !manifest.releaseNotes.isEmpty {
                        Text(manifest.releaseNotes)
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(4)
                    }
                    HStack(spacing: 10) {
                        Button("立即下载更新并重启") {
                            Task { await updateManager.downloadAndInstallUpdate() }
                        }
                        .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                        Button("前往 Releases 页面") {
                            updateManager.openReleasesPage()
                        }
                        .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                    }
                }
            case let .downloading(progress):
                ProgressView(value: progress) {
                    Text("正在下载更新包：\(Int((progress * 100).rounded()))%")
                        .font(QuickSuiteTypography.body)
                        .monospacedDigit()
                }
            case .verifying:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在校验 SHA-256 与代码签名…")
                        .font(QuickSuiteTypography.body)
                }
            case .installing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在原子替换应用并重启…")
                        .font(QuickSuiteTypography.body)
                }
            case let .failed(msg):
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.danger.fg)
            }

            HStack {
                Toggle("启动时自动静默检查更新", isOn: $updateManager.autoCheckOnLaunch)
                    .font(QuickSuiteTypography.body)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                Button("检查更新") {
                    Task { await updateManager.checkForUpdates(silent: false) }
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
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
                        .font(QuickSuiteTypography.title.monospacedDigit())
                        .foregroundStyle(palette.text)
                    Text("\(engineVersions.libarchive) · liblzma \(engineVersions.liblzma) · 零 Homebrew 依赖 · 纯离线")
                        .font(QuickSuiteTypography.mono)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
            }

            DisclosureGroup("第三方开源许可", isExpanded: $showLicenses) {
                ScrollView {
                    Text(licenseText)
                        .font(.system(size: QuickSuiteTypography.captionSize, design: .monospaced))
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
            .font(QuickSuiteTypography.body)
        }
        .padding(16)
        .quickZipCard()
    }
}
