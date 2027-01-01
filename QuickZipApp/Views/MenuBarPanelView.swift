import AppKit
import ArchiveCore
import SwiftUI

struct MenuBarPanelView: View {
    @Bindable var settings: QuickZipSettingsStore
    @Bindable var coordinator: GlobalArchiveTaskCoordinator
    @Bindable var updateManager: QuickZipUpdateManager
    let onOpenMainWindow: (MainNavSection) -> Void
    let onOpenArchiveViaPanel: () -> Void
    let onQuickCompressFilesViaPanel: () -> Void

    @State private var themeStore = QuickSuiteThemeStore.shared
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var effectiveColorScheme: ColorScheme {
        themeStore.resolvedColorScheme(systemScheme: systemColorScheme)
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.3.0"
    }

    var body: some View {
        let palette = themeStore.palette(for: effectiveColorScheme)
        panelBody(palette: palette)
            .environment(\.quickSuitePalette, palette)
            .tint(palette.accent)
            .preferredColorScheme(themeStore.preferredColorScheme())
    }

    private func panelBody(palette: QuickSuitePalette) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 24, height: 24)
                    .background(palette.selectionBg, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.sm, style: .continuous))
                Text("快捷压缩 · QuickZip")
                    .font(QuickSuiteTypography.title)
                    .foregroundStyle(palette.text)
                Spacer()
                Text("v\(appVersion)")
                    .font(QuickSuiteTypography.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
            }

            // Update available banner (actionable anomaly/update notice)
            if case let .available(manifest, _) = updateManager.phase {
                Button {
                    onOpenMainWindow(.settings)
                } label: {
                    Label("发现新版本 v\(manifest.version)，点击应用内更新", systemImage: "arrow.down.circle.fill")
                        .font(QuickSuiteTypography.caption.monospacedDigit())
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: 30))
            }

            // Active background task progress card
            if let active = coordinator.activeTask {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: active.kind == .extract ? "arrow.down.to.line" : "archivebox")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.accent)
                        Text(active.kind == .extract ? "正在后台解压…" : "正在后台压缩…")
                            .font(QuickSuiteTypography.bodyMedium)
                            .foregroundStyle(palette.text)
                        Spacer()
                        if let frac = active.fractionCompleted {
                            Text("\(Int((frac * 100).rounded()))%")
                                .font(QuickSuiteTypography.caption.monospacedDigit())
                                .foregroundStyle(palette.secondaryText)
                        }
                    }

                    if let frac = active.fractionCompleted {
                        ProgressView(value: frac)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }

                    HStack {
                        Text(QuickZipByteFormat.string(active.processedBytes))
                            .font(QuickSuiteTypography.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryText)
                        Spacer()
                        if active.phase != .finalizing {
                            Button("取消任务") {
                                coordinator.cancelActiveTask()
                            }
                            .buttonStyle(.borderless)
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.danger.fg)
                        }
                    }
                }
                .padding(10)
                .background(palette.selectionBg, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                        .strokeBorder(palette.accent.opacity(0.20), lineWidth: 1)
                )
            }

            // Quick actions with hover highlight & tactile press feedback
            VStack(alignment: .leading, spacing: 4) {
                menuActionRow(title: "打开主窗口", systemImage: "macwindow", palette: palette) {
                    onOpenMainWindow(.browser)
                }
                menuActionRow(title: "新建压缩包…", systemImage: "doc.badge.plus", palette: palette) {
                    onQuickCompressFilesViaPanel()
                }
                .disabled(coordinator.isEngineBusy)

                menuActionRow(title: "打开并浏览压缩包…", systemImage: "folder", palette: palette) {
                    onOpenArchiveViaPanel()
                }
            }

            // Recent activities with hover highlight & tactile press feedback
            if !settings.recentActivities.isEmpty {
                Rectangle().fill(palette.divider).frame(height: 1)
                HStack {
                    Text("最近处理")
                        .font(QuickSuiteTypography.caption)
                        .foregroundStyle(palette.secondaryText)
                    Spacer()
                    Button("清空") {
                        settings.clearRecentHistory()
                    }
                    .buttonStyle(.plain)
                    .font(QuickSuiteTypography.caption)
                    .foregroundStyle(palette.secondaryText)
                }

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(settings.recentActivities.prefix(4)) { item in
                        Button {
                            let url = URL(fileURLWithPath: item.outputPath)
                            if FileManager.default.fileExists(atPath: url.path) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.kind == "create" ? "archivebox" : "folder.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(item.kind == "create" ? palette.accent : palette.secondaryText)
                                    .frame(width: 14)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(QuickSuiteTypography.body)
                                        .foregroundStyle(palette.text)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(recentSubtitle(item))
                                        .font(QuickSuiteTypography.caption.monospacedDigit())
                                        .foregroundStyle(palette.secondaryText)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "arrow.up.forward.square")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.tertiaryText)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5.5)
                        }
                        .buttonStyle(QuickPopoverRowButtonStyle(bordered: false))
                    }
                }
            }

            Rectangle().fill(palette.divider).frame(height: 1)

            // Status & footer controls
            HStack(spacing: 6) {
                Circle()
                    .fill(settings.isEffectiveIntegrationActive ? palette.success.fg : palette.warning.fg)
                    .frame(width: 7, height: 7)
                Text(settings.effectiveIntegrationBadgeText)
                    .font(QuickSuiteTypography.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                Spacer()
                Button("联动") {
                    onOpenMainWindow(.integration)
                }
                .buttonStyle(.borderless)
                .font(QuickSuiteTypography.caption)
            }

            HStack(spacing: 8) {
                Button("设置…") {
                    onOpenMainWindow(.settings)
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: 28))

                Button("检查更新") {
                    onOpenMainWindow(.settings)
                    Task {
                        await updateManager.checkForUpdates(silent: false)
                    }
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: 28))
                .disabled(updateManager.phase.isBusy)

                Spacer()

                Button("退出") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(QuickSuiteTypography.body)
                .foregroundStyle(palette.secondaryText)
            }
        }
        .padding(14)
        .frame(width: 318)
        .background {
            if reduceTransparency {
                palette.elevated
            } else {
                Rectangle()
                    .fill(.regularMaterial)
                    .overlay(
                        palette.elevated.opacity(palette.isDark ? 0.45 : 0.42)
                    )
                    .overlay(
                        LinearGradient(
                            colors: [
                                palette.ambientPrimary.opacity(palette.isDark ? 0.10 : 0.06),
                                .clear,
                                palette.ambientSecondary.opacity(palette.isDark ? 0.08 : 0.04),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        }
    }

    private func menuActionRow(title: String, systemImage: String, palette: QuickSuitePalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .frame(width: 18)
                Text(title)
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.text)
                Spacer()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
        }
        .buttonStyle(QuickPopoverRowButtonStyle(bordered: true))
    }

    private func recentSubtitle(_ item: RecentArchiveActivity) -> String {
        if item.kind == "create" {
            let outStr = QuickZipByteFormat.string(item.outputBytes)
            var parts = ["已压缩 · \(outStr)"]
            if item.splitPartCount > 1 { parts.append("\(item.splitPartCount) 分卷") }
            if item.isEncrypted { parts.append("已加密") }
            return parts.joined(separator: " · ")
        }
        return "已解压 · \(QuickZipByteFormat.string(item.outputBytes))"
    }
}
