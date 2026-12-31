import AppKit
import SwiftUI

/// Refined empty workspace on the Archive Browser tab:
/// generous Bento drop zone, crisp primary/secondary pill actions, and quick recent history.
struct EmptyDropView: View {
    let isDropTargeted: Bool
    let isEngineBusy: Bool
    let loadErrorMessage: String?
    let recentActivities: [RecentArchiveActivity]
    let onOpen: () -> Void
    let onNewArchive: () -> Void
    let onOpenArchiveURL: (URL) -> Void
    let onClearRecent: () -> Void

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                // Header
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("归档工作台")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(palette.text)
                        Text("拖入压缩包直接浏览与按需解压，或拖入任意文件立即开始压缩")
                            .font(.callout)
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                }
                .padding(.top, 18)

                // Hero drop Bento card
                VStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .fill(palette.accent.opacity(isDropTargeted ? 0.18 : 0.10))
                            .frame(width: 64, height: 64)
                        Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "archivebox.fill")
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(palette.accent)
                    }

                    VStack(spacing: 5) {
                        Text(isDropTargeted ? "松开以打开压缩包或进入快捷压缩" : "将压缩包或文件拖放到此处")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.text)
                        Text("支持 ZIP / 7z / RAR / TAR / GZ / XZ / BZ2 及 .001 分卷归档")
                            .font(.callout)
                            .foregroundStyle(palette.secondaryText)
                    }

                    if let error = loadErrorMessage, !error.isEmpty {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                    }

                    HStack(spacing: 12) {
                        Button {
                            onOpen()
                        } label: {
                            Label("打开压缩包…", systemImage: "folder")
                        }
                        .buttonStyle(QuickZipSecondaryPillButtonStyle())

                        Button {
                            onNewArchive()
                        } label: {
                            Label("新建压缩包", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(QuickZipPrimaryPillButtonStyle())
                        .disabled(isEngineBusy)
                    }
                    .padding(.top, 4)

                    HStack(spacing: 8) {
                        QuickZipStatusPill(text: "AES-256 加密", tone: .neutral)
                        QuickZipStatusPill(text: "自定义分卷", tone: .neutral)
                        QuickZipStatusPill(text: "智能防套娃", tone: .neutral)
                        QuickZipStatusPill(text: "纯离线 · 零遥测", tone: .green)
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 36)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: QuickSuiteRadii.panel, style: .continuous)
                        .fill(isDropTargeted ? palette.accent.opacity(0.06) : Color.clear)
                        .overlay(
                            RoundedRectangle(cornerRadius: QuickSuiteRadii.panel, style: .continuous)
                                .strokeBorder(
                                    isDropTargeted ? palette.accent.opacity(0.70) : Color.clear,
                                    style: StrokeStyle(lineWidth: 2, dash: [6, 5])
                                )
                        )
                }
                .quickZipCard()
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: isDropTargeted)

                // Recent Activity Bento card
                if !recentActivities.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Label("最近处理记录", systemImage: "clock.arrow.circlepath")
                                .font(.headline)
                                .foregroundStyle(palette.text)
                            Spacer()
                            Button("清空记录") {
                                onClearRecent()
                            }
                            .buttonStyle(.borderless)
                            .font(.callout)
                            .foregroundStyle(palette.secondaryText)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        Rectangle().fill(palette.divider).frame(height: 1)

                        VStack(spacing: 0) {
                            ForEach(Array(recentActivities.prefix(6).enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 {
                                    Rectangle().fill(palette.divider).frame(height: 1).padding(.leading, 48)
                                }
                                recentRow(item)
                            }
                        }
                    }
                    .quickZipCard()
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    private func recentRow(_ item: RecentArchiveActivity) -> some View {
        let fileURL = URL(fileURLWithPath: item.outputPath)
        let exists = FileManager.default.fileExists(atPath: fileURL.path)

        return HStack(spacing: 12) {
            Image(systemName: item.kind == "create" ? "archivebox.fill" : "folder.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(item.kind == "create" ? palette.accent : palette.secondaryText)
                .frame(width: 28, height: 28)
                .background(
                    (item.kind == "create" ? palette.accent : palette.secondaryText).opacity(0.11),
                    in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if item.isEncrypted {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                    }
                    if item.splitPartCount > 1 {
                        QuickZipStatusPill(text: "\(item.splitPartCount) 分卷", tone: .accent)
                    }
                }
                Text(itemSummary(item))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }

            Spacer()

            if exists && item.kind == "create" {
                Button("浏览") {
                    onOpenArchiveURL(fileURL)
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle())
                .controlSize(.small)
            }

            Button("在 Finder 中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            }
            .buttonStyle(QuickZipSecondaryPillButtonStyle())
            .controlSize(.small)
            .disabled(!exists)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func itemSummary(_ item: RecentArchiveActivity) -> String {
        let timeStr = item.timestamp.formatted(date: .omitted, time: .shortened)
        if item.kind == "create" {
            let inStr = QuickZipByteFormat.string(item.inputBytes)
            let outStr = QuickZipByteFormat.string(item.outputBytes)
            if item.inputBytes > 0 && item.outputBytes < item.inputBytes {
                let pct = Int(((Double(item.inputBytes) - Double(item.outputBytes)) / Double(item.inputBytes)) * 100.0)
                return "\(timeStr) · 压缩完成 · \(inStr) → \(outStr)（节省 \(pct)%）"
            }
            return "\(timeStr) · 压缩完成 · \(outStr)"
        }
        return "\(timeStr) · 解压完成 · 输出 \(QuickZipByteFormat.string(item.outputBytes))"
    }
}
