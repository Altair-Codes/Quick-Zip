import AppKit
import ArchiveCore
import SwiftUI

struct ArchiveBrowserView: View {
    @Bindable var model: ArchiveWindowModel
    let isEngineBusy: Bool

    @Environment(\.quickSuitePalette) private var palette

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
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.canvas)
            }
        }
        .background(palette.canvas)
    }

    private func archiveHeader(url: URL, inspection: ArchiveInspection) -> some View {
        HStack(spacing: 12) {
            ArchiveFormatBadgeIcon(format: inspection.format)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(url.lastPathComponent)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if inspection.isSplitArchive {
                        QuickZipStatusPill(text: "\(inspection.splitPartCount) 分卷", tone: .accent)
                    }
                    if inspection.hasEncryptedEntries {
                        QuickZipStatusPill(text: "已加密", tone: .orange)
                    }
                }

                HStack(spacing: 10) {
                    Text(model.headerSubtitle)
                        .font(.system(size: 12).monospacedDigit())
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
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(palette.accent.opacity(0.11), in: Capsule())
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
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    TextField("搜索归档内文件…", text: $model.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(palette.text)
                    if !model.searchQuery.isEmpty {
                        Button {
                            model.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(width: 196)
                .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: QuickSuiteRadii.item, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                )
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
            .buttonStyle(QuickZipPrimaryPillButtonStyle())
            .disabled(!model.canExtract || isEngineBusy)

            Button {
                model.closeArchiveSession()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(QuickZipSecondaryPillButtonStyle())
            .help("关闭当前压缩包")
            .accessibilityLabel("关闭当前压缩包")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(palette.canvas)
    }

    private var archiveTable: some View {
        Table(model.visibleRows, selection: $model.selectedEntryIDs, sortOrder: $model.sortOrder) {
            TableColumn(L10n.text("table.column.name"), value: \.displayName) { row in
                HStack(spacing: 8) {
                    Image(nsImage: SystemIconCache.shared.icon(for: row))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 18, height: 18)

                    Text(model.isSearching ? row.relativePath : row.displayName)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if row.isEncrypted {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                .frame(height: 24)
            }
            .width(min: 220, ideal: 360)

            TableColumn(L10n.text("table.column.size"), value: \.sortableSize) { row in
                Text(row.sizeText)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(row.kind == .directory ? palette.secondaryText : palette.text)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 80, ideal: 104, max: 140)

            TableColumn(L10n.text("table.column.modified"), value: \.sortableDate) { row in
                Text(row.modifiedText)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
            .width(min: 140, ideal: 185, max: 240)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .background(palette.canvas)
        .environment(\.defaultMinListRowHeight, 30)
        .contextMenu(forSelectionType: UInt64.self) { selected in
            if !selected.isEmpty {
                Button(L10n.text("toolbar.extract_selected")) {
                    model.selectedEntryIDs = selected
                    model.presentExtractSheet(preferSelected: true)
                }
                .disabled(!model.canExtract || isEngineBusy)
            }
            Button(L10n.text("toolbar.extract_all")) {
                model.presentExtractSheet(preferSelected: false)
            }
            .disabled(!model.canExtract || isEngineBusy)
        } primaryAction: { selected in
            if selected.count == 1,
               let id = selected.first,
               let row = model.visibleRows.first(where: { $0.id == id }),
               row.kind == .directory {
                model.navigateIntoFolder(row: row)
            }
        }
    }

    private func singleFileStreamView(url: URL, inspection: ArchiveInspection) -> some View {
        let outputName = inspection.suggestedSingleFileName ?? url.lastPathComponent
        return VStack(spacing: 14) {
            Spacer()
            Image(systemName: "doc.zipper")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(palette.accent)

            Text(outputName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(palette.text)

            Text(L10n.format("single_stream.subtitle", outputName))
                .font(.callout)
                .foregroundStyle(palette.secondaryText)

            Button(L10n.text("toolbar.extract")) {
                model.presentExtractSheet(preferSelected: false)
            }
            .buttonStyle(QuickZipPrimaryPillButtonStyle())
            .disabled(isEngineBusy)
            .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.canvas)
    }

    private func unsupportedOrErrorView(message: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "lock.doc")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(palette.secondaryText)
            Text(message)
                .font(.callout)
                .foregroundStyle(palette.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.canvas)
    }
}
