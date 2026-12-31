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

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.1"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("快捷压缩 · QuickZip")
                    .font(.headline)
                Spacer()
                Text("v\(appVersion)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            // Update available banner
            if case let .available(manifest, _) = updateManager.phase {
                Button {
                    onOpenMainWindow(.settings)
                } label: {
                    Label("发现新版本 v\(manifest.version)，点击应用内更新", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle())
            }

            // Active background task progress card
            if let active = coordinator.activeTask {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: active.kind == .extract ? "arrow.down.to.line" : "archivebox")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Text(active.kind == .extract ? "正在后台解压…" : "正在后台压缩…")
                            .font(.callout.weight(.medium))
                        Spacer()
                        if let frac = active.fractionCompleted {
                            Text("\(Int((frac * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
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
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if active.phase != .finalizing {
                            Button("取消任务") {
                                coordinator.cancelActiveTask()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .foregroundStyle(.red)
                        }
                    }
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Quick actions
            VStack(alignment: .leading, spacing: 4) {
                menuActionRow(title: "打开主窗口", systemImage: "macwindow") {
                    onOpenMainWindow(.browser)
                }
                menuActionRow(title: "新建压缩包…", systemImage: "doc.badge.plus") {
                    onQuickCompressFilesViaPanel()
                }
                .disabled(coordinator.isEngineBusy)

                menuActionRow(title: "打开并浏览压缩包…", systemImage: "folder") {
                    onOpenArchiveViaPanel()
                }
            }

            // Recent activities
            if !settings.recentActivities.isEmpty {
                Divider()
                HStack {
                    Text("最近处理")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("清空") {
                        settings.clearRecentHistory()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(settings.recentActivities.prefix(4)) { item in
                        Button {
                            let url = URL(fileURLWithPath: item.outputPath)
                            if FileManager.default.fileExists(atPath: url.path) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.kind == "create" ? "archivebox" : "folder.fill")
                                    .font(.caption)
                                    .foregroundStyle(item.kind == "create" ? Color.accentColor : Color.secondary)
                                    .frame(width: 14)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title)
                                        .font(.callout)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(recentSubtitle(item))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "arrow.up.forward.square")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            // Status & footer controls
            HStack(spacing: 6) {
                Circle()
                    .fill(settings.isEffectiveIntegrationActive ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(settings.effectiveIntegrationBadgeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("联动") {
                    onOpenMainWindow(.integration)
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }

            HStack(spacing: 8) {
                Button("设置…") {
                    onOpenMainWindow(.settings)
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle())
                .controlSize(.small)

                Button("检查更新") {
                    onOpenMainWindow(.settings)
                    Task {
                        await updateManager.checkForUpdates(silent: false)
                    }
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle())
                .controlSize(.small)
                .disabled(updateManager.phase.isBusy)

                Spacer()

                Button("退出") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 316)
    }

    private func menuActionRow(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                Text(title)
                    .font(.callout)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
