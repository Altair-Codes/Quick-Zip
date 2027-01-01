import AppKit
import SwiftUI

/// Restrained, focused empty workspace on the Archive Browser tab:
/// - Permanent delicate dashed drop zone with 3% accent wash, flowing dashes & elastic icon bounce on hover
/// - Zero marketing feature pills
/// - Full-row clickable recent history with hover-revealed secondary actions & Finder context menu.
struct EmptyDropView: View {
    let isDropTargeted: Bool
    let isEngineBusy: Bool
    let loadErrorMessage: String?
    let recentActivities: [RecentArchiveActivity]
    let onOpen: () -> Void
    let onNewArchive: () -> Void
    let onOpenArchiveURL: (URL) -> Void
    let onClearRecent: () -> Void

    @State private var hoveredActivityID: UUID? = nil

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                // Header
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("归档工作台")
                            .font(QuickSuiteTypography.pageTitle)
                            .foregroundStyle(palette.text)
                        Text("拖入压缩包直接浏览与按需解压，或拖入任意文件立即开始压缩")
                            .font(QuickSuiteTypography.body)
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                }
                .padding(.top, 18)

                // Hero drop Bento card with permanent dashed border & 3% accent tint
                heroDropCard

                // Recent Activity Bento card
                if !recentActivities.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Label("最近处理记录", systemImage: "clock.arrow.circlepath")
                                .font(QuickSuiteTypography.title)
                                .foregroundStyle(palette.text)
                            Spacer()
                            Text("\(min(recentActivities.count, 6)) 项")
                                .font(QuickSuiteTypography.caption.monospacedDigit())
                                .foregroundStyle(palette.tertiaryText)
                                .padding(.trailing, 8)
                            Button("清空记录") {
                                onClearRecent()
                            }
                            .buttonStyle(.borderless)
                            .font(QuickSuiteTypography.body)
                            .foregroundStyle(palette.secondaryText)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        Rectangle().fill(palette.divider).frame(height: 1)

                        VStack(spacing: 2) {
                            ForEach(Array(recentActivities.prefix(6).enumerated()), id: \.element.id) { idx, item in
                                if idx > 0 {
                                    Rectangle()
                                        .fill(palette.divider)
                                        .frame(height: 1)
                                        .padding(.leading, 52)
                                        .padding(.trailing, 12)
                                }
                                recentRow(item)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .quickZipCard()
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Hero Drop Card

    private var heroDropCard: some View {
        let innerShape = RoundedRectangle(cornerRadius: QuickSuiteRadii.item + 2, style: .continuous)

        return VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(palette.accent.opacity(isDropTargeted ? 0.18 : 0.10))
                    .frame(width: 64, height: 64)
                    .scaleEffect(isDropTargeted && !reduceMotion ? 1.08 : 1.0)

                Image(systemName: isDropTargeted ? "tray.and.arrow.down.fill" : "archivebox.fill")
                    .font(.system(size: 27, weight: .medium))
                    .foregroundStyle(palette.accent)
                    .symbolEffect(.bounce, value: reduceMotion ? false : isDropTargeted)
                    .scaleEffect(isDropTargeted && !reduceMotion ? 1.10 : 1.0)
                    .offset(y: isDropTargeted && !reduceMotion ? -2.5 : 0)
            }
            .animation(QuickSuiteSprings.bouncy.animation(reduceMotion: reduceMotion), value: isDropTargeted)

            VStack(spacing: 5) {
                Text(isDropTargeted ? "松开以打开压缩包或进入快捷压缩" : "将压缩包或文件拖放到此处")
                    .font(QuickSuiteTypography.title)
                    .foregroundStyle(palette.text)
                Text("支持 ZIP / 7z / RAR / TAR / GZ / XZ / BZ2 及 .001 分卷归档")
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.secondaryText)
            }

            if let error = loadErrorMessage, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(QuickSuiteTypography.body)
                    .foregroundStyle(palette.danger.fg)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.danger.bg, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                            .strokeBorder(palette.danger.border, lineWidth: 1)
                    )
            }

            HStack(spacing: 12) {
                Button {
                    onOpen()
                } label: {
                    Label("打开压缩包…", systemImage: "folder")
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))

                Button {
                    onNewArchive()
                } label: {
                    Label("新建压缩包", systemImage: "doc.badge.plus")
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                .disabled(isEngineBusy)
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 34)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .background {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isDropTargeted || reduceMotion)) { context in
                let dashPhase: CGFloat = (isDropTargeted && !reduceMotion)
                    ? -CGFloat(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10.0) * 26.0)
                    : 0
                innerShape
                    .fill(palette.accent.opacity(isDropTargeted ? 0.08 : 0.03))
                    .overlay(
                        innerShape.strokeBorder(
                            palette.accent.opacity(isDropTargeted ? 0.85 : 0.34),
                            style: StrokeStyle(
                                lineWidth: isDropTargeted ? 2.0 : 1.35,
                                lineCap: .round,
                                dash: [6, 5],
                                dashPhase: dashPhase
                            )
                        )
                    )
            }
            .padding(10)
        }
        .quickZipCard()
        .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: isDropTargeted)
    }

    // MARK: - Recent History Row (Full-Row Click + Hover Reveal + Context Menu)

    private func recentRow(_ item: RecentArchiveActivity) -> some View {
        let fileURL = URL(fileURLWithPath: item.outputPath)
        let exists = FileManager.default.fileExists(atPath: fileURL.path)
        let isHovered = hoveredActivityID == item.id
        let isArchiveItem = item.kind == "create"
        let rowShape = RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)

        return HStack(spacing: 12) {
            Image(systemName: isArchiveItem ? "archivebox.fill" : "folder.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isArchiveItem ? palette.accent : palette.secondaryText)
                .frame(width: 28, height: 28)
                .background(
                    (isArchiveItem ? palette.accent : palette.secondaryText).opacity(0.11),
                    in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(QuickSuiteTypography.bodyMedium)
                        .foregroundStyle(exists ? palette.text : palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if item.isEncrypted {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                            .help("已加密归档")
                    }
                    if !exists {
                        Text("文件已移动或删除")
                            .font(QuickSuiteTypography.caption)
                            .foregroundStyle(palette.tertiaryText)
                    }
                }
                Text(itemSummary(item))
                    .font(QuickSuiteTypography.caption.monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            // Hover-revealed lightweight actions (hidden at rest to avoid visual noise)
            HStack(spacing: 6) {
                if exists {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 26, height: 26)
                            .background(palette.subtleFill, in: Circle())
                            .overlay(Circle().strokeBorder(palette.border, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .help("在 Finder 中显示")
                    .accessibilityLabel("在 Finder 中显示")

                    Image(systemName: isArchiveItem ? "chevron.right" : "arrow.up.forward.square")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.tertiaryText)
                }
            }
            .opacity(isHovered ? 1.0 : 0.0)
            .allowsHitTesting(isHovered)
            .animation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion), value: isHovered)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(isHovered ? palette.hoverFill : Color.clear, in: rowShape)
        .padding(.horizontal, 6)
        .contentShape(rowShape)
        .onTapGesture {
            guard exists else { return }
            if isArchiveItem {
                onOpenArchiveURL(fileURL)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            }
        }
        .onHover { hovering in
            withAnimation(QuickSuiteSprings.snappy.animation(reduceMotion: reduceMotion)) {
                if hovering {
                    hoveredActivityID = item.id
                } else if hoveredActivityID == item.id {
                    hoveredActivityID = nil
                }
            }
        }
        .contextMenu {
            if isArchiveItem {
                Button {
                    onOpenArchiveURL(fileURL)
                } label: {
                    Label("打开并浏览归档", systemImage: "doc.zipper")
                }
                .disabled(!exists)
            }

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            } label: {
                Label("在 Finder 中显示", systemImage: "folder")
            }
            .disabled(!exists)

            Divider()

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.outputPath, forType: .string)
            } label: {
                Label("复制路径", systemImage: "doc.on.doc")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(exists ? .isButton : [])
    }

    private func itemSummary(_ item: RecentArchiveActivity) -> String {
        let timeStr = item.timestamp.formatted(date: .omitted, time: .shortened)
        if item.kind == "create" {
            let inStr = QuickZipByteFormat.string(item.inputBytes)
            let outStr = QuickZipByteFormat.string(item.outputBytes)
            var segments = ["\(timeStr) · 压缩完成"]
            if item.inputBytes > 0 && item.outputBytes < item.inputBytes {
                let pct = Int(((Double(item.inputBytes) - Double(item.outputBytes)) / Double(item.inputBytes)) * 100.0)
                segments.append("\(inStr) → \(outStr)（节省 \(pct)%）")
            } else {
                segments.append(outStr)
            }
            if item.splitPartCount > 1 {
                segments.append("\(item.splitPartCount) 分卷")
            }
            return segments.joined(separator: " · ")
        }
        return "\(timeStr) · 解压完成 · 输出 \(QuickZipByteFormat.string(item.outputBytes))"
    }
}
