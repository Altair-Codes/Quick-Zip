import AppKit
import ArchiveCore
import SwiftUI

struct ExtractSheet: View {
    let windowID: UUID
    let archiveURL: URL
    let inspection: ArchiveInspection
    let selectedEntryIDs: Set<UInt64>
    let preferSelected: Bool
    let encoding: FilenameEncoding
    @Bindable var coordinator: GlobalArchiveTaskCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.quickSuitePalette) private var palette

    private enum ExtractScope: Hashable {
        case all
        case selected
    }

    @State private var scope: ExtractScope = .all
    @State private var outputMode: ExtractOutputMode = .smartIntoDestination
    @State private var confirmedDestinationURL: URL?
    @State private var suggestedUnconfirmedDirectory: URL?

    private let labelWidth: CGFloat = 78

    private var scopeItems: [QuickSpringSegmentItem<ExtractScope>] {
        [
            QuickSpringSegmentItem(value: .all, title: L10n.text("extract_sheet.scope.all")),
            QuickSpringSegmentItem(value: .selected, title: L10n.format("extract_sheet.scope.selected", Int64(selectedEntryIDs.count))),
        ]
    }

    private var outputModeItems: [QuickSpringSegmentItem<ExtractOutputMode>] {
        [
            QuickSpringSegmentItem(value: .smartIntoDestination, title: "智能防套娃"),
            QuickSpringSegmentItem(value: .intoSubfolder, title: "同名文件夹"),
            QuickSpringSegmentItem(value: .directIntoDestination, title: "直接解压"),
        ]
    }

    private var canChooseSelected: Bool {
        inspection.canExtractSelected && !selectedEntryIDs.isEmpty
    }

    private var previewOutputName: String {
        if inspection.isSingleFileStream {
            return inspection.suggestedSingleFileName ?? (archiveURL.lastPathComponent + ".out")
        }
        return ArchiveEngine.suggestExtractDirectoryName(for: archiveURL)
    }

    private var validationReason: String? {
        if coordinator.isEngineBusy {
            return L10n.text("new_sheet.validation.engine_busy")
        }
        if confirmedDestinationURL == nil {
            if suggestedUnconfirmedDirectory != nil {
                return L10n.text("new_sheet.needs_confirm")
            }
            return L10n.text("new_sheet.validation.no_destination")
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("extract_sheet.title"))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.text)

            HStack(spacing: 10) {
                ArchiveFormatBadgeIcon(format: inspection.format)
                VStack(alignment: .leading, spacing: 2) {
                    Text(archiveURL.lastPathComponent)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(L10n.format("extract_sheet.output_preview", previewOutputName))
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                }
            }

            if canChooseSelected {
                HStack(alignment: .center, spacing: 12) {
                    Text(L10n.text("extract_sheet.scope"))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: labelWidth, alignment: .trailing)

                    QuickSpringSegmentedControl(
                        items: scopeItems,
                        selection: $scope,
                        expandFullWidth: true
                    )
                }
            }

            if !inspection.isSingleFileStream {
                HStack(alignment: .center, spacing: 12) {
                    Text("解压方式")
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: labelWidth, alignment: .trailing)

                    QuickSpringSegmentedControl(
                        items: outputModeItems,
                        selection: $outputMode,
                        expandFullWidth: true
                    )
                }
            }

            HStack(alignment: .center, spacing: 12) {
                Text(L10n.text("new_sheet.save_to"))
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: labelWidth, alignment: .trailing)

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(confirmedDestinationURL != nil ? palette.accent : palette.secondaryText)
                        Text(displayedDestinationName)
                            .font(.system(size: 13))
                            .foregroundStyle(confirmedDestinationURL != nil ? palette.text : palette.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.subtleFill, in: RoundedRectangle(cornerRadius: QuickSuiteRadii.sm, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: QuickSuiteRadii.sm, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 1)
                    )

                    Button(L10n.text("new_sheet.choose")) {
                        chooseDestination()
                    }
                    .buttonStyle(QuickZipSecondaryPillButtonStyle())
                }
            }

            HStack(alignment: .center, spacing: 12) {
                if let reason = validationReason {
                    Label(reason, systemImage: "info.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                Button(L10n.text("common.cancel")) {
                    dismiss()
                }
                .buttonStyle(QuickZipSecondaryPillButtonStyle())
                .keyboardShortcut(.cancelAction)

                Button(L10n.text("extract_sheet.extract_button")) {
                    submitExtract()
                }
                .buttonStyle(QuickZipPrimaryPillButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(validationReason != nil)
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(width: 520)
        .background(palette.canvas)
        .onAppear {
            scope = (preferSelected && canChooseSelected) ? .selected : .all
            outputMode = QuickZipSettingsStore.shared.preferences.smartAntiNesting ? .smartIntoDestination : .intoSubfolder
            let parentDir = archiveURL.deletingLastPathComponent().standardizedFileURL
            let bookmarked = SecurityScopedBookmarkStore.shared.resolveLastDestination()
            if let bookmarked, bookmarked.standardizedFileURL == parentDir {
                confirmedDestinationURL = bookmarked
            } else if FileManager.default.isWritableFile(atPath: parentDir.path) {
                confirmedDestinationURL = parentDir
            } else {
                suggestedUnconfirmedDirectory = parentDir
                confirmedDestinationURL = nil
            }
        }
    }

    private var displayedDestinationName: String {
        if let confirmed = confirmedDestinationURL {
            return confirmed.lastPathComponent
        }
        if let suggested = suggestedUnconfirmedDirectory {
            return suggested.lastPathComponent
        }
        return L10n.text("new_sheet.not_selected")
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text("new_sheet.choose")
        if let hint = confirmedDestinationURL ?? suggestedUnconfirmedDirectory {
            panel.directoryURL = hint
        }
        if panel.runModal() == .OK, let dir = panel.url {
            confirmedDestinationURL = dir
            suggestedUnconfirmedDirectory = nil
            SecurityScopedBookmarkStore.shared.saveConfirmedDestination(dir)
        }
    }

    private func submitExtract() {
        guard validationReason == nil, let destination = confirmedDestinationURL else { return }
        let ids: Set<UInt64>? = (scope == .selected && canChooseSelected) ? selectedEntryIDs : nil
        let started = coordinator.startExtract(
            ownerWindowID: windowID,
            archiveURL: archiveURL,
            destinationDirectory: destination,
            selectedEntryIDs: ids,
            encoding: encoding,
            password: nil,
            outputMode: outputMode
        )
        if started {
            dismiss()
        }
    }
}
