import AppKit
import ArchiveCore
import SwiftUI

struct ArchiveBrowserView: View {
    @Bindable var model: ArchiveWindowModel
    let isEngineBusy: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let inspection = model.inspection, let archiveURL = model.archiveURL {
                archiveHeader(url: archiveURL, inspection: inspection)
                Divider()

                if inspection.isSingleFileStream {
                    singleFileStreamView(url: archiveURL, inspection: inspection)
                } else if let error = model.loadErrorMessage, model.allEntries.isEmpty {
                    unsupportedOrErrorView(message: error)
                } else {
                    archiveTable
                }
            } else if model.isLoadingArchive {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func archiveHeader(url: URL, inspection: ArchiveInspection) -> some View {
        HStack(spacing: 12) {
            ArchiveFormatBadgeIcon(format: inspection.format)

            VStack(alignment: .leading, spacing: 3) {
                Text(url.lastPathComponent)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 10) {
                    Text(model.headerSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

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
                            .background(Color.accentColor.opacity(0.10), in: Capsule())
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .accessibilityLabel(L10n.text("encoding.label"))
                    }
                }
            }

            Spacer(minLength: 8)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color(nsColor: .textBackgroundColor))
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
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if row.isEncrypted {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(height: 24)
            }
            .width(min: 220, ideal: 360)

            TableColumn(L10n.text("table.column.size"), value: \.sortableSize) { row in
                Text(formattedSize(for: row))
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(row.kind == .directory ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 80, ideal: 104, max: 140)

            TableColumn(L10n.text("table.column.modified"), value: \.sortableDate) { row in
                Text(formattedDate(row.modificationDate))
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 140, ideal: 185, max: 240)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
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
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.secondary)

            Text(outputName)
                .font(.system(size: 16, weight: .semibold))

            Text(L10n.format("single_stream.subtitle", outputName))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            Button(L10n.text("toolbar.extract")) {
                model.presentExtractSheet(preferSelected: false)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isEngineBusy)
            .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func unsupportedOrErrorView(message: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "lock.doc")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func formattedSize(for row: ArchiveTableRow) -> String {
        if row.kind == .directory { return "--" }
        guard let sz = row.size else { return "--" }
        return ByteCountFormatter.string(fromByteCount: sz, countStyle: .file)
    }

    private func formattedDate(_ date: Date?) -> String {
        guard let date else { return "--" }
        return Self.dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df
    }()
}
