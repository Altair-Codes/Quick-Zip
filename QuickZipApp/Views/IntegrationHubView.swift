import AppKit
import SwiftUI

/// Right-click Finder Extension & QuickExtensions bidirectional linkage hub.
struct IntegrationHubView: View {
    @Bindable var settings: QuickZipSettingsStore
    @Environment(\.quickSuitePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("右键与联动")
                        .font(QuickSuiteTypography.pageTitle)
                        .foregroundStyle(palette.text)
                    Text("管理 Finder 鼠标右键压缩/解压扩展，并与「快捷扩展 · QuickExtensions」深度协同")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Button {
                    settings.refreshIntegrationStatus()
                    settings.showBanner("已刷新扩展与联动状态。", isError: false)
                } label: {
                    Label("刷新状态", systemImage: "arrow.clockwise")
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    quickExtensionsLinkageCard
                    finderExtensionControlCard
                    rightClickActionsCard
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .onAppear {
            settings.refreshIntegrationStatus()
        }
    }

    private var quickExtensionsLinkageCard: some View {
        let qe = settings.quickExtensionsStatus
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("快捷扩展（QuickExtensions）双向联动", systemImage: "link.circle.fill")
                    .font(QuickSuiteTypography.title)
                    .foregroundStyle(palette.text)
                Spacer()
                if qe.isInstalled && qe.isLinkageEnabledInQuickExtensions {
                    Text("已安装 · 联动已开启")
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.success.fg)
                } else if qe.isInstalled {
                    QuickZipStatusPill(text: "已安装 · 待启用联动", tone: .accent)
                } else {
                    Text("未检测到快捷扩展")
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
            }

            if qe.isInstalled {
                Text(qe.isLinkageEnabledInQuickExtensions
                     ? "已检测到本机安装了「快捷扩展」并已启用快捷压缩动作组。右键菜单将通过 quickzip:// 协议静默唤起快捷压缩后台执行；在「智能防重」模式下，快捷压缩自带 Finder 扩展会自动让位，避免 Finder 出现两份重复菜单。"
                     : "已检测到本机安装了「快捷扩展」（\(qe.appPath ?? "")）。你可以在快捷扩展的「右键动作」页启用「快捷压缩 / 解压」，实现统一右键管理与后台静默执行。")
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)

                HStack(spacing: 10) {
                    Button("打开快捷扩展…") {
                        settings.openQuickExtensionsApp()
                    }
                    .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))

                    Text("协议接口：quickzip://action")
                        .font(QuickSuiteTypography.mono)
                        .foregroundStyle(palette.tertiaryText)
                }
            } else {
                Text("快捷压缩已内建完整的 quickzip:// 联动协议。即使未安装「快捷扩展」，你也可以直接启用下方的「快捷压缩自带 Finder 扩展」获得同样的鼠标右键压缩与解压能力。")
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)

                HStack(spacing: 10) {
                    Button("了解 / 获取快捷扩展…") {
                        settings.openQuickExtensionsApp()
                    }
                    .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                }
            }
        }
        .padding(16)
        .quickZipCard()
    }

    private var finderExtensionControlCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("快捷压缩自带 Finder 右键扩展", systemImage: "cursorarrow.click.2")
                    .font(QuickSuiteTypography.title)
                    .foregroundStyle(palette.text)
                Spacer()
                if settings.finderExtensionEnabled == true {
                    Text("系统扩展已开启")
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.success.fg)
                } else {
                    QuickZipStatusPill(text: "需在系统设置中勾选开启", tone: .orange)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Text("工作模式")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

                    Picker("", selection: Binding(
                        get: { settings.preferences.finderMode },
                        set: { settings.preferences.finderMode = $0; settings.persistPreferences() }
                    )) {
                        ForEach(FinderIntegrationMode.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(height: QuickSuiteGeometry.formControlHeight)
                }

                GridRow {
                    Text("作用范围")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: QuickSuiteGeometry.formLabelWidth, alignment: .trailing)

                    Picker("", selection: Binding(
                        get: { settings.preferences.finderScopeMode },
                        set: { settings.preferences.finderScopeMode = $0; settings.persistPreferences() }
                    )) {
                        ForEach(FinderScopeMode.allCases, id: \.self) { scope in
                            Text(scope.displayTitle).tag(scope)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 240, height: QuickSuiteGeometry.formControlHeight, alignment: .leading)
                }
            }

            Toggle("将全部压缩/解压动作合并收纳至「快捷压缩」子菜单中", isOn: Binding(
                get: { settings.preferences.groupContextMenuInSubmenu },
                set: { settings.preferences.groupContextMenuInSubmenu = $0; settings.persistPreferences() }
            ))
            .font(QuickSuiteTypography.body)
            .toggleStyle(.switch)

            HStack(spacing: 10) {
                Button("打开系统扩展设置…") {
                    settings.openFinderExtensionSettings()
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))

                Text("在「登录项与扩展 → Finder 扩展」中勾选「快捷压缩右键扩展」即可生效")
                    .font(QuickSuiteTypography.caption)
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .padding(16)
        .quickZipCard()
    }

    private var rightClickActionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("右键菜单动作配置", systemImage: "list.bullet.rectangle")
                    .font(QuickSuiteTypography.title)
                    .foregroundStyle(palette.text)
                Spacer()
                Button("前往配置默认密码与分卷大小…") {
                    settings.selectedSection = .settings
                }
                .buttonStyle(.borderless)
                .font(QuickSuiteTypography.body)
            }

            VStack(spacing: 0) {
                actionToggleRow(
                    title: "压缩到此文件夹",
                    subtitle: "按默认格式与分卷/密码策略直接在当前目录静默生成压缩包",
                    icon: "archivebox",
                    isOn: Binding(
                        get: { settings.preferences.menuActions.compressHere },
                        set: { settings.preferences.menuActions.compressHere = $0; settings.persistPreferences() }
                    )
                )
                Rectangle().fill(palette.divider).frame(height: 1).padding(.leading, 40)
                actionToggleRow(
                    title: "压缩到其他文件夹…",
                    subtitle: "选择目标文件夹后立即执行后台压缩",
                    icon: "folder.badge.gearshape",
                    isOn: Binding(
                        get: { settings.preferences.menuActions.compressToFolder },
                        set: { settings.preferences.menuActions.compressToFolder = $0; settings.persistPreferences() }
                    )
                )
                Rectangle().fill(palette.divider).frame(height: 1).padding(.leading, 40)
                actionToggleRow(
                    title: "自定义压缩（密码 / 分卷）…",
                    subtitle: "打开快捷压缩工作台并预填所选文件，自由配置加密与分卷大小",
                    icon: "slider.horizontal.3",
                    isOn: Binding(
                        get: { settings.preferences.menuActions.compressCustom },
                        set: { settings.preferences.menuActions.compressCustom = $0; settings.persistPreferences() }
                    )
                )
                Rectangle().fill(palette.divider).frame(height: 1).padding(.leading, 40)
                actionToggleRow(
                    title: "解压到当前文件夹",
                    subtitle: "智能防套娃直接解压到当前目录，遇加密包自动弹密码框",
                    icon: "arrow.down.to.line",
                    isOn: Binding(
                        get: { settings.preferences.menuActions.extractHere },
                        set: { settings.preferences.menuActions.extractHere = $0; settings.persistPreferences() }
                    )
                )
                Rectangle().fill(palette.divider).frame(height: 1).padding(.leading, 40)
                actionToggleRow(
                    title: "解压到同名文件夹",
                    subtitle: "为压缩包创建同名子文件夹并在其中安全解压，不污染当前目录",
                    icon: "folder.badge.plus",
                    isOn: Binding(
                        get: { settings.preferences.menuActions.extractToSubfolder },
                        set: { settings.preferences.menuActions.extractToSubfolder = $0; settings.persistPreferences() }
                    )
                )
                Rectangle().fill(palette.divider).frame(height: 1).padding(.leading, 40)
                actionToggleRow(
                    title: "解压到其他文件夹…",
                    subtitle: "选择任意目标目录后执行解压",
                    icon: "folder",
                    isOn: Binding(
                        get: { settings.preferences.menuActions.extractToFolder },
                        set: { settings.preferences.menuActions.extractToFolder = $0; settings.persistPreferences() }
                    )
                )
                Rectangle().fill(palette.divider).frame(height: 1).padding(.leading, 40)
                actionToggleRow(
                    title: "在快捷压缩中浏览",
                    subtitle: "打开主窗口预览包内文件树、搜索并按需选择性解压",
                    icon: "eye",
                    isOn: Binding(
                        get: { settings.preferences.menuActions.browseArchive },
                        set: { settings.preferences.menuActions.browseArchive = $0; settings.persistPreferences() }
                    )
                )
            }
        }
        .padding(16)
        .quickZipCard()
    }

    private func actionToggleRow(title: String, subtitle: String, icon: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.accent)
                .frame(width: 24, height: 24)
                .background(palette.selectionBg, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.sm, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(QuickSuiteTypography.bodyMedium)
                    .foregroundStyle(palette.text)
                Text(subtitle)
                    .font(QuickSuiteTypography.caption)
                    .foregroundStyle(palette.secondaryText)
            }

            Spacer()

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.vertical, 8)
    }
}
