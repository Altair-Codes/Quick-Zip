import AppKit
import ArchiveCore
import SwiftUI

struct ArchiveBrowserView: View {
    @Bindable var model: ArchiveWindowModel
    let isEngineBusy: Bool

    @Environment(\.quickSuitePalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 0) {
            if let inspection = model.inspection, let archiveURL = model.archiveURL {
                archiveHeader(url: archiveURL, inspection: inspection)
                Rectangle().fill(palette.divider).frame(height: 1)

                if inspection.isSingleFileStream {
                    singleFileStreamView(url: archiveURL, inspection: inspection)
                } else if let error = model.loadErrorMessage, model.allEntries.isEmpty {
                    unsupportedOrErrorView(message: error)
                } else {
                    archiveTable
                }
            } else if model.isLoadingArchive {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在读取归档目录…")
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(reduceTransparency ? palette.canvas : palette.elevated.opacity(palette.isDark ? 0.42 : 0.52))
        .onChange(of: model.selectedEntryIDs) { _, _ in
            model.refreshQuickLookForSelectionIfVisible()
        }
    }

    private func archiveHeader(url: URL, inspection: ArchiveInspection) -> some View {
        HStack(spacing: 12) {
            ArchiveFormatBadgeIcon(format: inspection.format)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(url.lastPathComponent)
                        .font(QuickSuiteTypography.title)
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if inspection.hasEncryptedEntries {
                        QuickZipStatusPill(text: "已加密", tone: .orange)
                    }
                }

                HStack(spacing: 10) {
                    Text(headerDetailSubtitle(inspection: inspection))
                        .font(QuickSuiteTypography.caption.monospacedDigit())
                        .foregroundStyle(palette.secondaryText)

                    if model.shouldShowInlineEncodingControl {
                        Menu {
                            ForEach(FilenameEncoding.allCases, id: \.self) { enc in
                                Button {
                                    model.switchEncoding(enc)
                                } label: {
                                    if model.selectedEncoding == enc {
                                        Label(L10n.encodingDisplayName(enc), systemImage: "checkmark")
                                    } else {
                                        Text(L10n.encodingDisplayName(enc))
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "character.book.closed")
                                    .font(.system(size: 10))
                                Text("\(L10n.text("encoding.label"))：\(L10n.encodingDisplayName(model.selectedEncoding))")
                                    .font(QuickSuiteTypography.caption)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(palette.selectionBg, in: Capsule())
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .accessibilityLabel(L10n.text("encoding.label"))
                    }
                }
            }

            Spacer(minLength: 8)

            // Search bar appears ONLY when an archive is browsable (never in empty state)
            if inspection.canBrowseEntries {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                    TextField("搜索归档内文件…", text: $model.searchQuery)
                        .textFieldStyle(.plain)
                        .font(QuickSuiteTypography.body)
                        .foregroundStyle(palette.text)
                    if !model.searchQuery.isEmpty {
                        Button {
                            model.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(width: 196, height: QuickSuiteGeometry.formControlHeight)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                        .strokeBorder(palette.controlBorder, lineWidth: 1)
                )
            }

            if inspection.canBrowseEntries {
                Button {
                    model.quickLookPreview(toggleIfSame: true)
                } label: {
                    Image(systemName: "eye")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
                .disabled(!canPreviewCurrentSelection)
                .help("快速预览所选文件（空格）")
                .accessibilityLabel("快速预览")
            }

            Button {
                model.presentExtractSheet(preferSelected: !model.selectedEntryIDs.isEmpty)
            } label: {
                Label(
                    model.selectedEntryIDs.isEmpty ? "解压…" : "解压所选 (\(model.selectedEntryIDs.count))",
                    systemImage: "arrow.down.to.line"
                )
                .monospacedDigit()
            }
            .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
            .disabled(!model.canExtract || isEngineBusy)

            Button {
                model.closeArchiveSession()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(QuickZipSecondaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
            .help("关闭当前压缩包")
            .accessibilityLabel("关闭当前压缩包")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
    }

    private var canPreviewCurrentSelection: Bool {
        guard model.canExtract,
              model.selectedEntryIDs.count == 1,
              let id = model.selectedEntryIDs.first,
              let row = model.visibleRows.first(where: { $0.id == id }) else {
            return false
        }
        return row.kind == .file
    }

    private func headerDetailSubtitle(inspection: ArchiveInspection) -> String {
        if inspection.isSplitArchive {
            return "\(model.headerSubtitle) · \(inspection.splitPartCount) 分卷"
        }
        return model.headerSubtitle
    }

    private var archiveTable: some View {
        ArchiveBrowserTableView(
            rows: model.visibleRows,
            isSearching: model.isSearching,
            selectedEntryIDs: $model.selectedEntryIDs,
            canExtract: model.canExtract,
            isEngineBusy: isEngineBusy,
            palette: palette,
            onNavigateFolder: { row in
                model.navigateIntoFolder(row: row)
            },
            onQuickLookRow: { row, toggle in
                model.quickLookPreview(row: row, toggleIfSame: toggle)
            },
            onExtractSelected: { ids in
                model.selectedEntryIDs = ids
                model.presentExtractSheet(preferSelected: true)
            },
            onExtractAll: {
                model.presentExtractSheet(preferSelected: false)
            },
            onSortOrderChanged: { newOrder in
                model.sortOrder = newOrder
            },
            onMakeDragOutPromises: { draggedRowID in
                model.makeDragOutPromiseProviders(for: draggedRowID)
            }
        )
    }

    private func singleFileStreamView(url: URL, inspection: ArchiveInspection) -> some View {
        let outputName = inspection.suggestedSingleFileName ?? url.lastPathComponent
        return VStack(spacing: 14) {
            Spacer()
            Image(systemName: "doc.zipper")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(palette.accent)

            Text(outputName)
                .font(QuickSuiteTypography.title)
                .foregroundStyle(palette.text)

            Text(L10n.format("single_stream.subtitle", outputName))
                .font(QuickSuiteTypography.body)
                .foregroundStyle(palette.secondaryText)

            Button(L10n.text("toolbar.extract")) {
                model.presentExtractSheet(preferSelected: false)
            }
            .buttonStyle(QuickZipPrimaryPillButtonStyle(fixedHeight: QuickSuiteGeometry.formControlHeight))
            .disabled(isEngineBusy)
            .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unsupportedOrErrorView(message: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "lock.doc")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(palette.secondaryText)
            Text(message)
                .font(QuickSuiteTypography.body)
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
